// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum WorktreeLandKind: Equatable, Sendable {
    case merge
    case rebase
    case squash
    case cherryPick
}

nonisolated struct WorktreeLandRequest: Equatable, Sendable {
    let kind: WorktreeLandKind
    let sourcePath: URL
    let sourceBranch: String?
    let base: String?
    /// The commit message for a squash.
    var squashMessage = ""
    /// The commits to cherry-pick; they are applied oldest first whatever order they are given in.
    var commits: [String] = []
}

/// A precondition that stopped a land action before anything ran. The message is shown to the user.
nonisolated struct WorktreeLandRefusal: LocalizedError, Equatable, Sendable {
    let message: String
    var errorDescription: String? { message }
}

/// The resolved worktrees for a land action, after its preconditions passed.
nonisolated struct WorktreeLandPlan: Equatable, Sendable {
    let request: WorktreeLandRequest
    let sourceBranch: String
    let base: String
    /// The worktree that has the base checked out. Nil for a rebase when no worktree has it.
    let target: URL?
    /// The worktree the action runs in.
    let workingWorktree: URL
    let ahead: Int
    let behind: Int
    /// Commits of the source not on the base, oldest first.
    let commitsToLand: [String]
}

nonisolated struct WorktreeLandSuccess: Equatable, Sendable {
    let kind: WorktreeLandKind
    /// The worktree whose HEAD moved, and the repository URL the undo entry targets.
    let worktree: URL
    let sourcePath: URL
    let sourceBranch: String
    let base: String
    let oldHead: String
    let newHead: String
    let commitCount: Int

    var label: String {
        switch kind {
        case .merge: "Merge \(sourceBranch) into \(base)"
        case .rebase: "Rebase \(sourceBranch) onto \(base)"
        case .squash: "Squash \(sourceBranch) into \(base)"
        case .cherryPick:
            commitCount == 1
                ? "Cherry-pick 1 commit from \(sourceBranch) onto \(base)"
                : "Cherry-pick \(commitCount) commits from \(sourceBranch) onto \(base)"
        }
    }

    /// Every worktree whose repository windows should refresh.
    var affectedWorktrees: [URL] {
        worktree == sourcePath ? [worktree] : [worktree, sourcePath]
    }
}

nonisolated enum WorktreeLandOutcome: Equatable, Sendable {
    case landed(WorktreeLandSuccess)
    /// The action stopped on conflicts in `worktree`. Git's conflict state is left for the user and no undo exists.
    case conflicted(worktree: URL, message: String)
}

nonisolated struct WorktreeDiscardPreview: Equatable, Sendable {
    let uncommittedCount: Int
    let unmergedCommitCount: Int
    /// Untracked files the safety snapshot cannot keep (over the size cap), so Undo cannot restore them.
    var unkeptPaths: [String] = []
}

nonisolated struct WorktreeDiscardSuccess: Equatable, Sendable {
    /// The main worktree the removal ran in and the undo entry targets.
    let mainWorktree: URL
    let path: URL
    let branch: String?
    /// The base the branch was compared with, so a restored branch records it as its creation source again.
    let base: String?
    let tip: String
    /// A temporary commit of the uncommitted files; nil when the worktree was clean.
    let snapshot: String?
    let label: String?
    let ref: String
    let preview: WorktreeDiscardPreview
}

extension GitStatusService {
    nonisolated static let discardedWorktreeRefPrefix = "refs/commit-plus/discarded-worktrees/"
    nonisolated static let discardedWorktreeRetention: TimeInterval = 14 * 24 * 60 * 60

    // MARK: - Preconditions

    /// Checks everything a land action needs, just before it runs. Throws `WorktreeLandRefusal`
    /// with a message for the first precondition that fails; nothing is changed.
    /// With `checkingSelection` false the squash message and the cherry-pick selection are not checked,
    /// so the dashboard can refuse early, before asking for them.
    func worktreeLandPlan(
        for request: WorktreeLandRequest,
        checkingSelection: Bool = true,
        in repositoryURL: URL
    ) async throws -> WorktreeLandPlan {
        guard let sourceBranch = request.sourceBranch, !sourceBranch.isEmpty else {
            throw WorktreeLandRefusal(message: "This worktree has a detached HEAD, so there is no branch to land. Create a branch first.")
        }
        guard let base = request.base, !base.isEmpty else {
            throw WorktreeLandRefusal(message: "No base branch is set for \(sourceBranch). Choose a base branch first.")
        }
        guard base != sourceBranch else {
            throw WorktreeLandRefusal(message: "\(sourceBranch) is its own base. Choose another base branch first.")
        }
        guard await tipHash(for: "refs/heads/\(base)", in: repositoryURL) != nil else {
            throw WorktreeLandRefusal(message: "The base branch \(base) no longer exists.")
        }
        guard FileManager.default.fileExists(atPath: request.sourcePath.path) else {
            throw WorktreeLandRefusal(message: "The worktree folder for \(sourceBranch) is missing.")
        }

        let listing = (try? await runGit(arguments: ["worktree", "list", "--porcelain"], in: repositoryURL)) ?? ""
        let worktrees = parseWorktreePorcelain(listing)
        let sourceKey = WorktreeLabelStore.key(for: request.sourcePath)
        guard let source = worktrees.first(where: { WorktreeLabelStore.key(for: $0.path) == sourceKey }),
              source.branch == sourceBranch else {
            throw WorktreeLandRefusal(message: "The worktree is no longer on \(sourceBranch). Refresh the dashboard and try again.")
        }
        if let operation = await inProgressOperation(in: request.sourcePath) {
            throw WorktreeLandRefusal(message: "Finish the \(operation.displayName.lowercased()) in the \(sourceBranch) worktree first.")
        }

        var target: URL?
        if request.kind != .rebase {
            guard let entry = worktrees.first(where: { $0.branch == base }),
                  FileManager.default.fileExists(atPath: entry.path.path) else {
                throw WorktreeLandRefusal(message: "\(base) is not checked out in any worktree. Check it out in a worktree first.")
            }
            if let operation = await inProgressOperation(in: entry.path) {
                throw WorktreeLandRefusal(message: "Finish the \(operation.displayName.lowercased()) in the \(base) worktree first.")
            }
            guard await dirtyCount(in: entry.path) == 0 else {
                throw WorktreeLandRefusal(message: "The \(base) worktree has uncommitted changes. Commit, stash or discard them first.")
            }
            target = entry.path
        } else if let entry = worktrees.first(where: { $0.branch == base }) {
            target = entry.path
        }

        if request.kind != .cherryPick {
            guard await dirtyCount(in: request.sourcePath) == 0 else {
                throw WorktreeLandRefusal(message: "The \(sourceBranch) worktree has uncommitted changes. Commit or discard them first.")
            }
        }

        let counts = (try? await runGit(
            arguments: ["rev-list", "--left-right", "--count", "refs/heads/\(base)...refs/heads/\(sourceBranch)"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        )) ?? ""
        let parts = counts.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
        let behind = parts.count == 2 ? Int(parts[0]) ?? 0 : 0
        let ahead = parts.count == 2 ? Int(parts[1]) ?? 0 : 0
        let commitsToLand = (try? await runGit(
            arguments: ["rev-list", "--reverse", "refs/heads/\(base)..refs/heads/\(sourceBranch)"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ))?.split(whereSeparator: \.isNewline).map(String.init) ?? []

        switch request.kind {
        case .merge, .squash, .cherryPick:
            guard ahead > 0 else {
                throw WorktreeLandRefusal(message: "\(sourceBranch) has no commits that \(base) lacks, so there is nothing to land.")
            }
        case .rebase:
            guard behind > 0 else {
                throw WorktreeLandRefusal(message: "\(sourceBranch) is already up to date with \(base).")
            }
        }

        var selected = commitsToLand
        switch checkingSelection ? request.kind : .merge {
        case .squash:
            guard !request.squashMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw WorktreeLandRefusal(message: "Enter a commit message for the squash.")
            }
        case .cherryPick:
            guard !request.commits.isEmpty else {
                throw WorktreeLandRefusal(message: "Select at least one commit to cherry-pick.")
            }
            var resolved: Set<String> = []
            for commit in request.commits {
                guard let hash = try? await runGit(
                    arguments: ["rev-parse", "--verify", "\(commit)^{commit}"],
                    in: repositoryURL,
                    environment: Self.statusReadEnvironment
                ).trimmingCharacters(in: .whitespacesAndNewlines), commitsToLand.contains(hash) else {
                    throw WorktreeLandRefusal(message: "Commit \(commit.prefix(7)) is not one of the commits of \(sourceBranch) that \(base) lacks.")
                }
                resolved.insert(hash)
            }
            selected = commitsToLand.filter { resolved.contains($0) }
        case .merge, .rebase:
            break
        }

        return WorktreeLandPlan(
            request: request,
            sourceBranch: sourceBranch,
            base: base,
            target: target,
            workingWorktree: request.kind == .rebase ? request.sourcePath : (target ?? request.sourcePath),
            ahead: ahead,
            behind: behind,
            commitsToLand: selected
        )
    }

    // MARK: - Land actions

    /// Runs a merge, rebase, squash or cherry-pick in the right worktree. Returns `.conflicted` when Git
    /// stopped on conflicts; otherwise the old and new HEAD so the caller can register undo.
    func landWorktree(_ request: WorktreeLandRequest, in repositoryURL: URL) async throws -> WorktreeLandOutcome {
        let plan = try await worktreeLandPlan(for: request, in: repositoryURL)
        let directory = plan.workingWorktree
        let oldHead = try await headHash(in: directory)

        do {
            switch request.kind {
            case .merge:
                _ = try await merge(branch: plan.sourceBranch, options: MergeOptions(), in: directory)
            case .rebase:
                try await rebaseCommit(plan.base, in: directory)
            case .cherryPick:
                try await cherryPickCommits(plan.commitsToLand, in: directory)
            case .squash:
                _ = try await merge(branch: plan.sourceBranch, options: MergeOptions(squash: true), in: directory)
                do {
                    try await commit(message: request.squashMessage, in: directory)
                } catch {
                    // The target was clean, so a hard reset only drops the squashed changes.
                    _ = try? await runGit(arguments: ["reset", "--hard", oldHead], in: directory)
                    throw WorktreeLandRefusal(message: "The squash produced no commit: \(error.localizedDescription)")
                }
            }
        } catch let refusal as WorktreeLandRefusal {
            throw refusal
        } catch {
            let stopped = await inProgressOperation(in: directory) != nil
            let conflicted = stopped ? true : await hasConflicts(in: directory)
            if conflicted {
                return .conflicted(worktree: directory, message: error.localizedDescription)
            }
            throw error
        }

        let newHead = try await headHash(in: directory)
        guard newHead != oldHead else {
            throw WorktreeLandRefusal(message: "Nothing changed: \(plan.base) already contains these changes.")
        }
        return .landed(WorktreeLandSuccess(
            kind: request.kind,
            worktree: directory,
            sourcePath: request.sourcePath,
            sourceBranch: plan.sourceBranch,
            base: plan.base,
            oldHead: oldHead,
            newHead: newHead,
            commitCount: request.kind == .cherryPick ? plan.commitsToLand.count : plan.ahead
        ))
    }

    private func headHash(in directory: URL) async throws -> String {
        try await runGit(arguments: ["rev-parse", "--verify", "HEAD"], in: directory, environment: Self.statusReadEnvironment)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Discard

    /// What discarding would lose from view: uncommitted files and commits not on the base.
    func worktreeDiscardPreview(
        path: URL,
        branch: String?,
        base: String?,
        in repositoryURL: URL,
        maxUntrackedFileSizeBytes: Int64 = GitStatusService.defaultMaxUntrackedFileSizeBytes
    ) async -> WorktreeDiscardPreview {
        var unkept: [String] = []
        if FileManager.default.fileExists(atPath: path.path),
           let transient = try? await captureTransientWorkingTreeSnapshot(
            in: path, maxUntrackedFileSizeBytes: maxUntrackedFileSizeBytes
           ) {
            unkept = transient.skippedPaths
        }
        let uncommitted = FileManager.default.fileExists(atPath: path.path) ? max(0, await dirtyCount(in: path)) : 0
        var unmerged = 0
        if let branch, let base, base != branch,
           let output = try? await runGit(
            arguments: ["rev-list", "--count", "refs/heads/\(base)..refs/heads/\(branch)"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
           ) {
            unmerged = Int(output.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return WorktreeDiscardPreview(uncommittedCount: uncommitted, unmergedCommitCount: unmerged, unkeptPaths: unkept)
    }

    /// Removes a worktree and deletes its branch after saving a safety snapshot under
    /// `refs/commit-plus/discarded-worktrees/<uuid>`. The main and locked worktrees are refused.
    func discardWorktree(
        at path: URL,
        branch: String?,
        base: String?,
        in repositoryURL: URL,
        acknowledgedUnkeptPaths: [String] = [],
        maxUntrackedFileSizeBytes: Int64 = GitStatusService.defaultMaxUntrackedFileSizeBytes
    ) async throws -> WorktreeDiscardSuccess {
        let listing = (try? await runGit(arguments: ["worktree", "list", "--porcelain"], in: repositoryURL)) ?? ""
        let worktrees = parseWorktreePorcelain(listing)
        guard let main = worktrees.first?.path else {
            throw WorktreeLandRefusal(message: "Could not read the repository's worktrees.")
        }
        let key = WorktreeLabelStore.key(for: path)
        guard key != WorktreeLabelStore.key(for: main) else {
            throw WorktreeLandRefusal(message: "The main worktree cannot be discarded.")
        }
        guard let entry = worktrees.first(where: { WorktreeLabelStore.key(for: $0.path) == key }) else {
            throw WorktreeLandRefusal(message: "That worktree no longer exists. Refresh the dashboard.")
        }
        guard !entry.isLocked else {
            throw WorktreeLandRefusal(message: "The worktree is locked. Unlock it before discarding it.")
        }

        let exists = FileManager.default.fileExists(atPath: path.path)
        let preview = await worktreeDiscardPreview(
            path: path, branch: branch, base: base, in: main, maxUntrackedFileSizeBytes: maxUntrackedFileSizeBytes
        )
        let gitDirectory = try await gitCommonDirectory(in: main)
        let label = WorktreeLabelStore().label(for: path, in: gitDirectory)

        let tip: String
        var snapshot: String?
        var anchor: String
        if exists {
            tip = try await headHash(in: path)
            let transient = try await captureTransientWorkingTreeSnapshot(
                in: path, maxUntrackedFileSizeBytes: maxUntrackedFileSizeBytes
            )
            let unacknowledged = transient.skippedPaths.filter { !acknowledgedUnkeptPaths.contains($0) }
            guard unacknowledged.isEmpty else {
                throw WorktreeLandRefusal(message: "Files that Undo cannot restore changed since you confirmed (\(unacknowledged.prefix(3).joined(separator: ", "))). Review the discard again.")
            }
            anchor = transient.commitHash
            if preview.uncommittedCount > 0 { snapshot = transient.commitHash }
        } else if let branch, let branchTip = await tipHash(for: "refs/heads/\(branch)", in: main) {
            tip = branchTip
            // A new commit on top of the tip, so the safety ref is dated now and pruning counts from the discard.
            anchor = try await runGit(
                arguments: ["commit-tree", "\(branchTip)^{tree}", "-p", branchTip, "-m", "Commit+ discarded worktree"],
                in: main
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            throw WorktreeLandRefusal(message: "The worktree folder is missing and it has no branch to restore. Use Prune Worktrees instead.")
        }

        let ref = Self.discardedWorktreeRefPrefix + UUID().uuidString.lowercased()
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            _ = try await runGit(arguments: ["update-ref", ref, anchor], in: main)
        }

        do {
            if exists {
                try await removeWorktree(at: path, force: true, in: main, notifyChange: false)
            } else {
                _ = try await runGit(arguments: ["worktree", "prune"], in: main)
                try? WorktreeLabelStore().removeLabel(for: path, in: gitDirectory)
            }
            if let branch {
                _ = try await deleteBranch(name: branch, force: true, in: main)
            }
        } catch {
            let refExists = await tipHash(for: ref, in: main) != nil
            if refExists, FileManager.default.fileExists(atPath: path.path) {
                // Nothing was lost; drop the safety ref again.
                _ = try? await runGit(arguments: ["update-ref", "-d", ref], in: main)
            }
            throw error
        }
        return WorktreeDiscardSuccess(
            mainWorktree: main,
            path: path,
            branch: branch,
            base: base,
            tip: tip,
            snapshot: snapshot,
            label: label,
            ref: ref,
            preview: preview
        )
    }

    /// Deletes discard safety refs whose snapshot is older than `retention`. Returns the deleted refs.
    @discardableResult
    func pruneDiscardedWorktreeRefs(
        olderThan retention: TimeInterval = GitStatusService.discardedWorktreeRetention,
        now: Date = Date(),
        in repositoryURL: URL
    ) async -> [String] {
        guard let output = try? await runGit(
            arguments: ["for-each-ref", "--format=%(refname) %(committerdate:unix)", Self.discardedWorktreeRefPrefix],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ) else { return [] }
        var deleted: [String] = []
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: " ")
            guard fields.count == 2, let seconds = TimeInterval(fields[1]) else { continue }
            guard now.timeIntervalSince(Date(timeIntervalSince1970: seconds)) > retention else { continue }
            let ref = String(fields[0])
            try? await RepositoryActionAudit.$isSuppressed.withValue(true) {
                _ = try await runGit(arguments: ["update-ref", "-d", ref], in: repositoryURL)
            }
            deleted.append(ref)
        }
        return deleted
    }
}
