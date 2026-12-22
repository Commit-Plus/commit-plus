// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

struct AgentRestoreNotice: Identifiable, Equatable {
    let id = UUID()
    let agentName: String
    let sessionLabel: String
    let checkpointTitle: String
    let restoredCount: Int
}

/// Coordinates agent MCP mutation requests from the local Unix domain socket to the
/// matching repository window handler.
@MainActor
final class AgentRequestCoordinator {
    static let shared = AgentRequestCoordinator()

    typealias Handler = @MainActor (AgentRequest) async -> AgentResponse

    private struct Registration {
        let token: UUID
        let handler: Handler
    }

    private var registrations: [String: [Registration]] = [:]
    private var waiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var activeMutationKeys: Set<String> = []
    private var mutationWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]
    private var pendingOpens: Set<String> = []
    private var repositoryOpener: (@MainActor (URL) -> Void)?
    private let claimOpening: @MainActor (URL) -> Bool
    private let releaseOpening: @MainActor (URL) -> Void
    private let userDefaults: UserDefaults
    private let registrationTimeout: Duration

    init(
        userDefaults: UserDefaults = .standard,
        registrationTimeout: Duration = .seconds(10),
        claimOpening: @escaping @MainActor (URL) -> Bool = { RepositoryWindowContext.claimOpeningIfNeeded(for: $0) },
        releaseOpening: @escaping @MainActor (URL) -> Void = { RepositoryWindowContext.releaseOpeningReservation(for: $0) }
    ) {
        self.userDefaults = userDefaults
        self.registrationTimeout = registrationTimeout
        self.claimOpening = claimOpening
        self.releaseOpening = releaseOpening
    }

    static func canonicalKey(for url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func installRepositoryOpener(_ opener: @escaping @MainActor (URL) -> Void) {
        repositoryOpener = opener
    }

    @discardableResult
    func register(repositoryURL: URL, handler: @escaping Handler) -> UUID {
        let key = Self.canonicalKey(for: repositoryURL)
        let token = UUID()
        registrations[key, default: []].append(Registration(token: token, handler: handler))
        pendingOpens.remove(key)
        releaseOpening(repositoryURL)
        if let pending = waiters.removeValue(forKey: key) {
            for continuation in pending {
                continuation.resume()
            }
        }
        return token
    }

    func unregister(repositoryURL: URL, token: UUID) {
        let key = Self.canonicalKey(for: repositoryURL)
        registrations[key]?.removeAll { $0.token == token }
        if registrations[key]?.isEmpty == true {
            registrations.removeValue(forKey: key)
        }
    }

    func handle(_ request: AgentRequest) async -> AgentResponse {
        let repositoryURL = URL(fileURLWithPath: request.repositoryPath, isDirectory: true)
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let key = Self.canonicalKey(for: repositoryURL)

        // Checkpoints-changed notifications never open a window, stay unserialized, and work even when mutations are off.
        if request.tool == .checkpointsChanged {
            if let handler = registrations[key]?.last?.handler {
                return await handler(request)
            }
            if let controller = RepositoryCheckpointControllerRegistry.shared.existingController(for: repositoryURL) {
                await controller.refreshCheckpoints()
            }
            return .success(text: "Checkpoints refreshed.")
        }

        guard AgentSettings.isMCPServerEnabled(in: userDefaults) else {
            return .failure(
                "The Commit+ MCP server is turned off. Enable \"MCP server\" in Commit+ Settings → MCP to allow \(request.tool.rawValue)."
            )
        }

        guard AgentSettings.isAgentChangesAllowed(in: userDefaults) else {
            return .failure(
                "Repository changes by MCP clients are turned off. Enable \"Allow clients to change repositories\" in Commit+ Settings → MCP to allow \(request.tool.rawValue)."
            )
        }

        // Run mutating requests for the same repository strictly one at a time in arrival order.
        await acquireMutationTurn(forKey: key)
        defer { releaseMutationTurn(forKey: key) }

        var handler = registrations[key]?.last?.handler
        if handler == nil {
            var didClaimOpening = false
            if let opener = repositoryOpener {
                if !pendingOpens.contains(key), claimOpening(repositoryURL) {
                    pendingOpens.insert(key)
                    didClaimOpening = true
                    opener(repositoryURL)
                }
                await waitForRegistration(forKey: key)
                handler = registrations[key]?.last?.handler
                if handler == nil {
                    pendingOpens.remove(key)
                    if didClaimOpening {
                        releaseOpening(repositoryURL)
                    }
                }
            }
        }

        guard let handler else {
            return .failure("Could not open the repository window in Commit+ for \(repositoryURL.lastPathComponent).")
        }

        // Attribute every Git command executed during this request to the agent session.
        return await RepositoryActionAudit.$agentActor.withValue(request.session.label) {
            await handler(request)
        }
    }

    private func acquireMutationTurn(forKey key: String) async {
        if !activeMutationKeys.contains(key) {
            activeMutationKeys.insert(key)
            return
        }
        await withCheckedContinuation { continuation in
            mutationWaiters[key, default: []].append(continuation)
        }
    }

    private func releaseMutationTurn(forKey key: String) {
        if var queue = mutationWaiters[key], !queue.isEmpty {
            let next = queue.removeFirst()
            if queue.isEmpty {
                mutationWaiters.removeValue(forKey: key)
            } else {
                mutationWaiters[key] = queue
            }
            next.resume()
        } else {
            activeMutationKeys.remove(key)
        }
    }

    private func waitForRegistration(forKey key: String) async {
        if registrations[key]?.isEmpty == false { return }
        let timeout = registrationTimeout
        await withTaskGroup(of: Void.self) { group in
            group.addTask { @MainActor in
                await withCheckedContinuation { continuation in
                    if self.registrations[key]?.isEmpty == false {
                        continuation.resume()
                    } else {
                        self.waiters[key, default: []].append(continuation)
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
            }
            await group.next()
            group.cancelAll()
            // Resume any lingering waiters for this key if we timed out.
            if let remaining = self.waiters.removeValue(forKey: key) {
                for continuation in remaining {
                    continuation.resume()
                }
            }
        }
    }
}

/// Executes agent mutation requests in the context of a single repository window.
@MainActor
final class AgentWindowMutationHandler {
    typealias ProtectedBranchChecker = @MainActor () async -> ProtectedBranchCommitController.NonInteractiveCheckResult

    let repositoryURL: URL
    private let gitService: GitStatusService
    private let undoManager: GitUndoManager
    private let undoExecutor: GitUndoExecutor
    private let syncState: SyncState
    private let checkpointControllerProvider: @MainActor () -> RepositoryCheckpointController
    private let checkProtectedBranch: ProtectedBranchChecker
    private let isBusy: @MainActor () -> Bool
    private let onRestoredCheckpoint: (@MainActor (AgentRestoreNotice) -> Void)?

    init(
        repositoryURL: URL,
        gitService: GitStatusService = .shared,
        undoManager: GitUndoManager,
        undoExecutor: GitUndoExecutor = GitUndoExecutor(),
        syncState: SyncState,
        checkpointControllerProvider: @escaping @MainActor () -> RepositoryCheckpointController,
        checkProtectedBranch: @escaping ProtectedBranchChecker,
        isBusy: @escaping @MainActor () -> Bool = { false },
        onRestoredCheckpoint: (@MainActor (AgentRestoreNotice) -> Void)? = nil
    ) {
        self.repositoryURL = repositoryURL.resolvingSymlinksInPath().standardizedFileURL
        self.gitService = gitService
        self.undoManager = undoManager
        self.undoExecutor = undoExecutor
        self.syncState = syncState
        self.checkpointControllerProvider = checkpointControllerProvider
        self.checkProtectedBranch = checkProtectedBranch
        self.isBusy = isBusy
        self.onRestoredCheckpoint = onRestoredCheckpoint
    }

    func handle(_ request: AgentRequest) async -> AgentResponse {
        switch request.tool {
        case .commit:
            return await handleCommit(request)
        case .restoreCheckpoint:
            return await handleRestoreCheckpoint(request)
        case .undoLast:
            return await handleUndoLast(request)
        case .checkpointsChanged:
            let controller = checkpointControllerProvider()
            await controller.refreshCheckpoints()
            return .success(text: "Checkpoints refreshed.")
        }
    }

    // MARK: - commit

    private func handleCommit(_ request: AgentRequest) async -> AgentResponse {
        guard !isBusy() else {
            return .failure("Wait for the current Git operation in Commit+ to finish before committing.")
        }

        let trimmedMessage = (request.message ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedMessage.isEmpty else {
            return .failure("Commit message must not be empty.")
        }

        let contextProvider = RepositoryAIMutationContextProvider(gitService: gitService)
        do {
            if await gitService.isBisectInProgress(in: repositoryURL) {
                return .failure("Cannot commit while a bisect is in progress. Finish or reset the bisect first.")
            }

            var context = try await contextProvider.context(in: repositoryURL)
            if let inProgress = context.inProgressOperation {
                return .failure("Cannot commit while \(inProgress) is in progress. Finish or abort it first.")
            }
            guard let branch = context.repositoryState.branch, context.repositoryState.head != "<unborn>" else {
                return .failure("Cannot commit on a detached or unborn HEAD.")
            }
            guard context.author != nil else {
                return .failure("Configure Git user.name and user.email before committing.")
            }
            guard !context.status.staged.contains(where: { $0.status == .conflict }),
                  !context.status.unstaged.contains(where: { $0.status == .conflict }) else {
                return .failure("Resolve all merge conflicts before committing.")
            }

            // Protected-branch check runs before staging or committing anything.
            if case .protected(let protectedBranch, let remoteBranch) = await checkProtectedBranch() {
                return .failure(
                    "Branch '\(protectedBranch)' is protected on \(remoteBranch). Create a new branch before committing."
                )
            }

            let commitAll = request.commitAll == true
            // `commit all` stages everything first; remember the index so a failed commit leaves it as it was.
            var savedIndexTree: String?
            if commitAll {
                let hasUnstagedOrUntracked = !context.status.unstaged.isEmpty || !context.status.untracked.isEmpty
                if hasUnstagedOrUntracked {
                    _ = try RepositoryAIMutationPolicy.validateCommitAllPreparation(context: context)
                    savedIndexTree = try await gitService.runGit(arguments: ["write-tree"], in: repositoryURL)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    _ = try await gitService.runGit(arguments: ["add", "-A"], in: repositoryURL)
                    context = try await contextProvider.context(in: repositoryURL)
                }
            }

            let oldHead = await gitService.tipHash(for: "HEAD", in: repositoryURL)
            do {
                _ = try RepositoryAIMutationPolicy.validate(.createCommit(message: trimmedMessage), context: context)
                try await gitService.commit(message: trimmedMessage, in: repositoryURL)
            } catch {
                if let savedIndexTree, !savedIndexTree.isEmpty {
                    _ = try? await gitService.runGit(arguments: ["read-tree", savedIndexTree], in: repositoryURL)
                    await refreshAfterMutation()
                }
                throw error
            }
            let newHead = await gitService.tipHash(for: "HEAD", in: repositoryURL)

            if let oldHead, let newHead {
                let actor = GitUndoActor(sessionID: request.session.id, displayName: request.session.displayName)
                undoManager.register(GitUndoEntryFactory.commit(
                    repositoryURL: repositoryURL,
                    oldHead: oldHead,
                    newHead: newHead,
                    message: trimmedMessage,
                    noVerify: false,
                    signOff: false,
                    actor: actor
                ))
            }

            await refreshAfterMutation()

            let hash = newHead ?? ""
            let shortHash = String(hash.prefix(7))
            let firstLine = trimmedMessage.split(whereSeparator: \.isNewline).first.map(String.init) ?? trimmedMessage
            return .success(
                text: "Created commit \(shortHash) on \(branch): \(firstLine)",
                structured: [
                    "commit_hash": .string(hash),
                    "short_hash": .string(shortHash),
                    "branch": .string(branch),
                    "message": .string(trimmedMessage)
                ]
            )
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - restore_checkpoint

    private func handleRestoreCheckpoint(_ request: AgentRequest) async -> AgentResponse {
        guard !isBusy() else {
            return .failure("Wait for the current Git operation in Commit+ to finish before restoring a checkpoint.")
        }
        guard let checkpointID = request.checkpointID, !checkpointID.isEmpty else {
            return .failure("Missing checkpoint_id.")
        }

        do {
            let checkpoints = try await gitService.listCheckpoints(in: repositoryURL)
            guard let target = checkpoints.first(where: { $0.id == checkpointID }) else {
                return .failure("Checkpoint '\(checkpointID)' was not found in this repository.")
            }

            let scope: WorkingTreeCheckpointRestoreScope
            if let paths = request.paths, !paths.isEmpty {
                scope = .paths(paths)
            } else {
                scope = .all
            }

            let actor = GitUndoActor(sessionID: request.session.id, displayName: request.session.displayName)
            let controller = checkpointControllerProvider()
            let result = try await controller.restore(
                checkpoint: target,
                scope: scope,
                undoManager: undoManager,
                syncState: syncState,
                actor: actor
            )

            let totalChanged = result.restoredPaths.count + result.deletedPaths.count
            onRestoredCheckpoint?(AgentRestoreNotice(
                agentName: request.session.displayName,
                sessionLabel: request.session.label,
                checkpointTitle: target.displayTitle,
                restoredCount: totalChanged
            ))

            return .success(
                text: "Restored \(totalChanged) file\(totalChanged == 1 ? "" : "s") from checkpoint \"\(target.displayTitle)\".",
                structured: [
                    "checkpoint_id": .string(target.id),
                    "before_restore_checkpoint_id": .string(result.beforeRestoreCheckpoint.id),
                    "restored_paths": .array(result.restoredPaths.map { .string($0) }),
                    "deleted_paths": .array(result.deletedPaths.map { .string($0) }),
                    "restored_index": .bool(result.restoredIndex)
                ]
            )
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - undo_last

    private func handleUndoLast(_ request: AgentRequest) async -> AgentResponse {
        guard !isBusy() else {
            return .failure("Wait for the current Git operation in Commit+ to finish before undoing.")
        }

        guard let top = undoManager.undoStack.last else {
            return .failure("There is nothing to undo in this repository window.")
        }

        guard let entryActor = top.actor else {
            return .failure(
                "Cannot undo: the most recent action (\"\(top.label)\") was performed by the user, not this agent session."
            )
        }
        guard entryActor.sessionID == request.session.id else {
            return .failure(
                "Cannot undo: the most recent action (\"\(top.displayLabel)\") belongs to a different agent session."
            )
        }

        guard let entry = undoManager.popForUndo() else {
            return .failure("There is nothing to undo in this repository window.")
        }

        do {
            try await undoExecutor.execute(
                entry.undoOperation,
                in: entry.repositoryURL,
                credentialResolver: nil
            )
            undoManager.completeUndo(entry)
            await refreshAfterMutation()
            return .success(
                text: "Undid \(entry.displayLabel).",
                structured: [
                    "undone_action": .string(entry.displayLabel),
                    "label": .string(entry.label)
                ]
            )
        } catch {
            undoManager.restoreUndo(entry)
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Refresh

    private func refreshAfterMutation() async {
        await gitService.invalidateBranchListCache(in: repositoryURL)
        await syncState.refresh(repositoryURL: repositoryURL, force: true)
        NotificationCenter.default.post(
            name: .repositoryDidChange,
            object: nil,
            userInfo: ["repositoryURL": repositoryURL]
        )
        NotificationCenter.default.post(
            name: .repositoryLocalStateDidRefresh,
            object: nil,
            userInfo: ["repositoryURL": repositoryURL]
        )
    }
}
