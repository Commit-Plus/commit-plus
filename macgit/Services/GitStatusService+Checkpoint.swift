// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension GitStatusService {
    nonisolated static let checkpointRefPrefix = "refs/worktree/commit-plus/checkpoints/"
    nonisolated static let defaultMaxUntrackedFileSizeBytes: Int64 = 50 * 1024 * 1024
    nonisolated static let checkpointAutomaticConfigKey = "commitplus.checkpoints.automatic"
    /// `--all` includes every ref under `refs/`, checkpoints too. Revision walks that mean "all
    /// branches, tags and remotes" use these arguments instead so checkpoint commits never show
    /// up in history, search, statistics or Repository AI. `--exclude` must precede `--all`.
    nonisolated static let allRefsExcludingCheckpoints = ["--exclude=\(checkpointRefPrefix)*", "--all"]

    private nonisolated static let checkpointAuthorName = "Commit+ Checkpoint"
    private nonisolated static let checkpointAuthorEmail = "checkpoint@commitplus.local"

    private struct ComputedCheckpointTrees: Sendable {
        let worktreeTreeHash: String
        let indexTreeHash: String?
        let headHash: String?
        let branchName: String?
        let skippedPaths: [String]
    }

    // MARK: - Capture & Transient Snapshot

    /// Captures a working-tree and index checkpoint without mutating HEAD, branches,
    /// the real index, stashes, or working-tree files.
    /// Returns `nil` when `deduplicate` is true and the latest checkpoint has identical
    /// working-tree and index trees.
    func captureCheckpoint(
        in repositoryURL: URL,
        trigger: WorkingTreeCheckpointTrigger,
        label: String? = nil,
        sessionLabel: String? = nil,
        deduplicate: Bool = true,
        capturedAt: Date = Date(),
        maxUntrackedFileSizeBytes: Int64 = GitStatusService.defaultMaxUntrackedFileSizeBytes
    ) async throws -> WorkingTreeCheckpoint? {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let trees = try await computeCheckpointTrees(
                in: repositoryURL,
                maxUntrackedFileSizeBytes: maxUntrackedFileSizeBytes
            )

            if deduplicate, let latest = try await latestCheckpoint(in: repositoryURL) {
                if latest.worktreeTreeHash == trees.worktreeTreeHash,
                   latest.indexTreeHash == trees.indexTreeHash {
                    return nil
                }
            }

            let trimmedLabel = label.flatMap { value -> String? in
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
            }
            let trimmedSessionLabel = sessionLabel.flatMap { value -> String? in
                value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : value
            }

            let env = checkpointPlumbingEnvironment(capturedAt: capturedAt)
            var parentArgs: [String] = []
            if let headHash = trees.headHash {
                parentArgs.append(contentsOf: ["-p", headHash])
            }

            if let indexTreeHash = trees.indexTreeHash {
                var indexCommitArgs = ["commit-tree", indexTreeHash]
                if let headHash = trees.headHash {
                    indexCommitArgs.append(contentsOf: ["-p", headHash])
                }
                indexCommitArgs.append("--no-gpg-sign")
                let indexCommitData = try await runGitRaw(
                    arguments: indexCommitArgs,
                    in: repositoryURL,
                    environment: env,
                    inputData: Data("Commit+ checkpoint index\n".utf8)
                )
                let indexCommitHash = String(decoding: indexCommitData, as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                parentArgs.append(contentsOf: ["-p", indexCommitHash])
            }

            let metadata = WorkingTreeCheckpointMetadata(
                trigger: trigger,
                label: trimmedLabel,
                sessionLabel: trimmedSessionLabel,
                branchName: trees.branchName,
                headHash: trees.headHash,
                indexTreeHash: trees.indexTreeHash,
                skippedPaths: trees.skippedPaths
            )
            let message = metadata.encodeCommitMessage()

            var commitArgs = ["commit-tree", trees.worktreeTreeHash]
            commitArgs.append(contentsOf: parentArgs)
            commitArgs.append("--no-gpg-sign")
            let commitData = try await runGitRaw(
                arguments: commitArgs,
                in: repositoryURL,
                environment: env,
                inputData: Data(message.utf8)
            )
            let commitHash = String(decoding: commitData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)

            let millis = max(0, Int64((capturedAt.timeIntervalSince1970 * 1000.0).rounded()))
            let id = String(format: "%013lld-%@", millis, UUID().uuidString.lowercased())
            let ref = Self.checkpointRefPrefix + id

            _ = try await runGitRaw(
                arguments: ["update-ref", ref, commitHash],
                in: repositoryURL,
                environment: env
            )

            return WorkingTreeCheckpoint(
                id: id,
                ref: ref,
                commitHash: commitHash,
                worktreeTreeHash: trees.worktreeTreeHash,
                indexTreeHash: trees.indexTreeHash,
                headHash: trees.headHash,
                branchName: trees.branchName,
                trigger: trigger,
                label: trimmedLabel,
                sessionLabel: trimmedSessionLabel,
                skippedPaths: trees.skippedPaths,
                capturedAt: Date(timeIntervalSince1970: floor(capturedAt.timeIntervalSince1970))
            )
        }
    }

    /// Captures a transient working-tree commit object without creating a ref.
    /// Used for comparing a checkpoint against the current working tree (including untracked files)
    /// and for planning a restore before confirmation.
    func captureTransientWorkingTreeSnapshot(
        in repositoryURL: URL,
        maxUntrackedFileSizeBytes: Int64 = GitStatusService.defaultMaxUntrackedFileSizeBytes
    ) async throws -> WorkingTreeTransientSnapshot {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let trees = try await computeCheckpointTrees(
                in: repositoryURL,
                maxUntrackedFileSizeBytes: maxUntrackedFileSizeBytes
            )
            let env = checkpointPlumbingEnvironment(capturedAt: Date())
            var commitArgs = ["commit-tree", trees.worktreeTreeHash]
            if let headHash = trees.headHash {
                commitArgs.append(contentsOf: ["-p", headHash])
            }
            commitArgs.append("--no-gpg-sign")
            let commitData = try await runGitRaw(
                arguments: commitArgs,
                in: repositoryURL,
                environment: env,
                inputData: Data("Commit+ transient working tree snapshot\n".utf8)
            )
            let commitHash = String(decoding: commitData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return WorkingTreeTransientSnapshot(
                commitHash: commitHash,
                worktreeTreeHash: trees.worktreeTreeHash,
                indexTreeHash: trees.indexTreeHash,
                headHash: trees.headHash,
                branchName: trees.branchName,
                skippedPaths: trees.skippedPaths
            )
        }
    }

    // MARK: - Listing & Lookup

    /// Lists all checkpoints for the current worktree, newest first.
    func listCheckpoints(in repositoryURL: URL) async throws -> [WorkingTreeCheckpoint] {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let data = try await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "for-each-ref",
                    "--sort=-committerdate",
                    "--sort=-refname",
                    "--format=%(refname)%00%(objectname)%00%(tree)%00%(committerdate:unix)%00%(contents)%00",
                    Self.checkpointRefPrefix
                ],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            return Self.parseForEachRefCheckpoints(data)
        }
    }

    func latestCheckpoint(in repositoryURL: URL) async throws -> WorkingTreeCheckpoint? {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let data = try await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "for-each-ref",
                    "--count=1",
                    "--sort=-committerdate",
                    "--sort=-refname",
                    "--format=%(refname)%00%(objectname)%00%(tree)%00%(committerdate:unix)%00%(contents)%00",
                    Self.checkpointRefPrefix
                ],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            return Self.parseForEachRefCheckpoints(data).first
        }
    }

    func checkpoint(forRef ref: String, in repositoryURL: URL) async throws -> WorkingTreeCheckpoint? {
        guard ref.hasPrefix(Self.checkpointRefPrefix) else { return nil }
        return try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let data = try await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "for-each-ref",
                    "--format=%(refname)%00%(objectname)%00%(tree)%00%(committerdate:unix)%00%(contents)%00",
                    ref
                ],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            return Self.parseForEachRefCheckpoints(data).first
        }
    }

    nonisolated static func parseForEachRefCheckpoints(_ data: Data) -> [WorkingTreeCheckpoint] {
        guard !data.isEmpty else { return [] }
        let fields = data.split(separator: 0, omittingEmptySubsequences: false)
        var checkpoints: [WorkingTreeCheckpoint] = []
        var index = 0
        while index + 4 < fields.count {
            let rawRef = String(decoding: fields[index], as: UTF8.self)
                .trimmingCharacters(in: .newlines)
            if rawRef.isEmpty {
                index += 1
                continue
            }
            let commitHash = String(decoding: fields[index + 1], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let treeHash = String(decoding: fields[index + 2], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let unixSecondsString = String(decoding: fields[index + 3], as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let contents = String(decoding: fields[index + 4], as: UTF8.self)
            index += 5

            guard rawRef.hasPrefix(checkpointRefPrefix),
                  let metadata = WorkingTreeCheckpointMetadata.decode(fromCommitMessage: contents) else {
                continue
            }
            let id = String(rawRef.dropFirst(checkpointRefPrefix.count))
            let timestamp = TimeInterval(unixSecondsString) ?? 0
            checkpoints.append(WorkingTreeCheckpoint(
                id: id,
                ref: rawRef,
                commitHash: commitHash,
                worktreeTreeHash: treeHash,
                indexTreeHash: metadata.indexTreeHash,
                headHash: metadata.headHash,
                branchName: metadata.branchName,
                trigger: metadata.trigger,
                label: metadata.label,
                sessionLabel: metadata.sessionLabel,
                skippedPaths: metadata.skippedPaths,
                capturedAt: Date(timeIntervalSince1970: timestamp)
            ))
        }
        return checkpoints
    }

    // MARK: - Delete & Prune

    func deleteCheckpoint(ref: String, in repositoryURL: URL) async throws {
        guard ref.hasPrefix(Self.checkpointRefPrefix) else {
            throw GitError.commandFailed("Refusing to delete a ref outside the checkpoint namespace.")
        }
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            _ = try await runGitRaw(
                arguments: ["update-ref", "-d", ref],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
        }
    }

    /// Prunes automatic and before-restore checkpoints that exceed the retention age or count.
    /// Manual checkpoints and refs referenced by the active undo/redo stacks are never pruned.
    @discardableResult
    func pruneCheckpoints(
        in repositoryURL: URL,
        policy: WorkingTreeCheckpointRetentionPolicy = .pro,
        protectedRefs: Set<String>? = nil,
        now: Date = Date()
    ) async throws -> [String] {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let checkpoints = try await listCheckpoints(in: repositoryURL)
            let protected = protectedRefs ?? GitUndoCheckpointRegistry.shared.protectedRefs(for: repositoryURL)
            let maxCount = max(0, policy.maxAutoCheckpoints)

            var refsToDelete: [String] = []
            var keptAutoCount = 0

            for checkpoint in checkpoints where checkpoint.trigger.isAutoPrunable {
                let isProtected = protected.contains(checkpoint.ref)
                let age = now.timeIntervalSince(checkpoint.capturedAt)
                let isExpired = age > policy.maxAge

                if isProtected {
                    keptAutoCount += 1
                    continue
                }
                if isExpired || keptAutoCount >= maxCount {
                    refsToDelete.append(checkpoint.ref)
                } else {
                    keptAutoCount += 1
                }
            }

            guard !refsToDelete.isEmpty else { return [] }
            let stdinCommands = refsToDelete.map { "delete \($0)\n" }.joined()
            _ = try await runGitRaw(
                arguments: ["update-ref", "--stdin"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment,
                inputData: Data(stdinCommands.utf8)
            )
            return refsToDelete
        }
    }

    // MARK: - Diff Stats & Ignore Filtering

    func checkpointDiffStat(
        from baseRevision: String,
        to targetRevision: String,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointDiffStat {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            var env = Self.statusReadEnvironment
            env["LC_ALL"] = "C"
            let data = try await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "diff",
                    "--shortstat",
                    "--no-ext-diff",
                    "--no-textconv",
                    baseRevision,
                    targetRevision,
                    "--"
                ],
                in: repositoryURL,
                environment: env
            )
            let text = String(decoding: data, as: UTF8.self)
            return WorkingTreeCheckpointDiffStat.parse(shortStat: text)
        }
    }

    /// Returns the subset of `relativePaths` that are ignored by Git's ignore rules.
    func ignoredPaths(
        from relativePaths: [String],
        in repositoryURL: URL
    ) async throws -> Set<String> {
        guard !relativePaths.isEmpty else { return [] }
        return try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            var input = Data()
            for path in relativePaths where !path.isEmpty {
                input.append(contentsOf: path.utf8)
                input.append(0)
            }
            guard !input.isEmpty else { return [] }
            let data = try await runGitRaw(
                arguments: ["--no-optional-locks", "check-ignore", "--stdin", "-z"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment,
                inputData: input,
                successExitCodes: [0, 1]
            )
            let parts = data.split(separator: 0, omittingEmptySubsequences: true)
            return Set(parts.map { String(decoding: $0, as: UTF8.self) })
        }
    }

    /// The newest `HEAD` reflog entry of this worktree, or nil when it has no reflog.
    func latestHeadReflogEntry(in repositoryURL: URL) async -> HeadReflogEntry? {
        await RepositoryActionAudit.$isSuppressed.withValue(true) {
            guard let data = try? await runGitRaw(
                arguments: ["--no-optional-locks", "log", "-g", "-1", "--date=unix", "--format=%H%x00%gs%x00%gd", "HEAD"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ) else {
                return nil
            }
            return HeadReflogEntry.parse(String(decoding: data, as: UTF8.self))
        }
    }

    func gitDirectoryURL(in repositoryURL: URL) async throws -> URL {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let data = try await runGitRaw(
                arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-dir"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            let path = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
    }

    // MARK: - Local Per-Repository Automatic Setting

    /// Returns `nil` when unset (follow global setting), or explicit `true` / `false`.
    func checkpointAutomaticOverride(in repositoryURL: URL) async -> Bool? {
        await RepositoryActionAudit.$isSuppressed.withValue(true) {
            guard let data = try? await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "config",
                    "--local",
                    "--get",
                    Self.checkpointAutomaticConfigKey
                ],
                in: repositoryURL,
                environment: Self.statusReadEnvironment,
                successExitCodes: [0, 1]
            ) else {
                return nil
            }
            let value = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            switch value {
            case "true", "yes", "on", "1":
                return true
            case "false", "no", "off", "0":
                return false
            default:
                return nil
            }
        }
    }

    func setCheckpointAutomaticOverride(_ value: Bool?, in repositoryURL: URL) async throws {
        if let value {
            _ = try await runGitRaw(
                arguments: [
                    "config",
                    "--local",
                    Self.checkpointAutomaticConfigKey,
                    value ? "true" : "false"
                ],
                in: repositoryURL
            )
        } else {
            _ = try await runGitRaw(
                arguments: [
                    "config",
                    "--local",
                    "--unset-all",
                    Self.checkpointAutomaticConfigKey
                ],
                in: repositoryURL,
                environment: ProcessInfo.processInfo.environment,
                successExitCodes: [0, 5]
            )
        }
    }

    // MARK: - Restore

    /// Checks whether any Git operation (merge, rebase, cherry-pick, revert, or bisect)
    /// is currently in progress and returns a user-facing refusal message if so.
    func checkpointRestoreBlockerMessage(in repositoryURL: URL) async -> String? {
        if let operation = await inProgressOperation(in: repositoryURL) {
            switch operation {
            case .rebase:
                return "Cannot restore a checkpoint while a rebase is in progress. Finish or abort the rebase first."
            case .merge:
                return "Cannot restore a checkpoint while a merge is in progress. Finish or abort the merge first."
            case .cherryPick:
                return "Cannot restore a checkpoint while a cherry-pick is in progress. Finish or abort the cherry-pick first."
            case .revert:
                return "Cannot restore a checkpoint while a revert is in progress. Finish or abort the revert first."
            }
        }
        if await isBisectInProgress(in: repositoryURL) {
            return "Cannot restore a checkpoint while a bisect is in progress. Finish or reset the bisect first."
        }
        return nil
    }

    /// Computes what restoring `target` with `scope` will write, delete, and whether the index
    /// will be restored, without modifying the repository or creating a checkpoint.
    func planCheckpointRestore(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope = .all,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestorePlan {
        if let blocker = await checkpointRestoreBlockerMessage(in: repositoryURL) {
            throw GitError.commandFailed(blocker)
        }

        let current = try await captureTransientWorkingTreeSnapshot(in: repositoryURL)
        let (pathsToRestore, pathsToDelete) = try await checkpointRestoreDiffPaths(
            fromTree: current.worktreeTreeHash,
            toTree: target.worktreeTreeHash,
            scope: scope,
            in: repositoryURL
        )

        let headMatches = current.headHash == target.headHash
        let headMismatchWarning = (scope == .all) && !headMatches
        let willRestoreIndex = (scope == .all) && headMatches && target.indexTreeHash != nil
            && target.indexTreeHash != current.indexTreeHash

        return WorkingTreeCheckpointRestorePlan(
            target: target,
            scope: scope,
            pathsToRestore: pathsToRestore,
            pathsToDelete: pathsToDelete,
            willRestoreIndex: willRestoreIndex,
            headMismatchWarning: headMismatchWarning,
            currentHeadHash: current.headHash
        )
    }

    /// Restores the working tree (and optionally the index for a full restore on matching HEAD)
    /// from `target`. Always captures a `before-restore` checkpoint first without deduplication.
    func restoreCheckpoint(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope = .all,
        restoreIndex: Bool = true,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestoreResult {
        try await restoreCheckpoint(
            target: target,
            scope: scope,
            restoreIndex: restoreIndex,
            expectedWorktreeTree: nil,
            in: repositoryURL
        )
    }

    /// When `expectedWorktreeTree` is set (undo/redo), the restore is refused unless the files in
    /// scope still match that tree.
    func restoreCheckpoint(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        restoreIndex: Bool,
        expectedWorktreeTree: String?,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestoreResult {
        if let blocker = await checkpointRestoreBlockerMessage(in: repositoryURL) {
            throw GitError.commandFailed(blocker)
        }

        guard let beforeRestore = try await captureCheckpoint(
            in: repositoryURL,
            trigger: .beforeRestore,
            label: Self.beforeRestoreLabel(for: target),
            deduplicate: false
        ) else {
            throw GitError.commandFailed("Could not capture a before-restore safety checkpoint.")
        }

        if let expectedWorktreeTree {
            // Undo/redo precondition: the files in scope must still be exactly as the previous
            // restore left them, so later edits (for example by an agent) are never overwritten.
            let (changed, removed) = try await checkpointRestoreDiffPaths(
                fromTree: expectedWorktreeTree,
                toTree: beforeRestore.worktreeTreeHash,
                scope: scope,
                in: repositoryURL
            )
            if !changed.isEmpty || !removed.isEmpty {
                try? await deleteCheckpoint(ref: beforeRestore.ref, in: repositoryURL)
                throw GitError.commandFailed(
                    "The working tree changed after the checkpoint was restored, so this action can no longer be undone or redone automatically. Restore from the Checkpoints window instead."
                )
            }
        }

        let (pathsToRestore, pathsToDelete) = try await checkpointRestoreDiffPaths(
            fromTree: beforeRestore.worktreeTreeHash,
            toTree: target.worktreeTreeHash,
            scope: scope,
            in: repositoryURL
        )

        // Delete paths absent from target before restoring paths present in target so
        // file <-> directory replacements never collide on disk.
        if !pathsToDelete.isEmpty {
            beginDirectWorkingTreeMutation(in: repositoryURL)
            defer { endDirectWorkingTreeMutation(in: repositoryURL) }
            try deleteWorkingTreePaths(pathsToDelete, in: repositoryURL)
        }

        if !pathsToRestore.isEmpty {
            // Paths are file names, not patterns: a name containing `*`, `?`, `[` or a leading `:`
            // must never widen the restore to other files.
            var restoreEnv = ProcessInfo.processInfo.environment
            restoreEnv["GIT_LITERAL_PATHSPECS"] = "1"
            // Chunk path arguments so large restores never exceed ARG_MAX.
            let chunkSize = 500
            for start in stride(from: 0, to: pathsToRestore.count, by: chunkSize) {
                let end = min(start + chunkSize, pathsToRestore.count)
                let chunk = Array(pathsToRestore[start..<end])
                _ = try await runGitRaw(
                    arguments: ["restore", "--source=\(target.worktreeTreeHash)", "--worktree", "--"] + chunk,
                    in: repositoryURL,
                    environment: restoreEnv
                )
            }
        }

        var didRestoreIndex = false
        if restoreIndex,
           scope == .all,
           beforeRestore.headHash == target.headHash,
           let indexTreeHash = target.indexTreeHash,
           indexTreeHash != beforeRestore.indexTreeHash {
            _ = try await runGitRaw(
                arguments: ["read-tree", indexTreeHash],
                in: repositoryURL
            )
            didRestoreIndex = true
        }

        return WorkingTreeCheckpointRestoreResult(
            targetCheckpoint: target,
            beforeRestoreCheckpoint: beforeRestore,
            scope: scope,
            restoredIndex: didRestoreIndex,
            restoredPaths: pathsToRestore,
            deletedPaths: pathsToDelete
        )
    }

    func restoreCheckpoint(
        targetRef: String,
        scope: WorkingTreeCheckpointRestoreScope = .all,
        restoreIndex: Bool = true,
        expectedWorktreeTree: String?,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestoreResult {
        guard let target = try await checkpoint(forRef: targetRef, in: repositoryURL) else {
            throw GitError.commandFailed("The selected checkpoint is no longer available.")
        }
        return try await restoreCheckpoint(
            target: target,
            scope: scope,
            restoreIndex: restoreIndex,
            expectedWorktreeTree: expectedWorktreeTree,
            in: repositoryURL
        )
    }

    // MARK: - Private Plumbing Helpers

    /// Undo/redo restores from a before-restore checkpoint; quoting its label again would nest
    /// "Before restoring" titles.
    nonisolated static func beforeRestoreLabel(for target: WorkingTreeCheckpoint) -> String {
        if target.trigger == .beforeRestore { return "Before undoing or redoing a restore" }
        if let label = target.label { return "Before restoring \"\(label)\"" }
        return "Before restoring \(target.shortCommitHash)"
    }

    func isBisectInProgress(in repositoryURL: URL) async -> Bool {
        await RepositoryActionAudit.$isSuppressed.withValue(true) {
            guard let data = try? await runGitRaw(
                arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-path", "BISECT_LOG"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ) else {
                return false
            }
            let path = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return !path.isEmpty && FileManager.default.fileExists(atPath: path)
        }
    }

    private func checkpointRestoreDiffPaths(
        fromTree: String,
        toTree: String,
        scope: WorkingTreeCheckpointRestoreScope,
        in repositoryURL: URL
    ) async throws -> (toRestore: [String], toDelete: [String]) {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let data = try await runGitRaw(
                arguments: [
                    "--no-optional-locks",
                    "diff",
                    "--name-status",
                    "-z",
                    "--no-renames",
                    "--no-ext-diff",
                    "--no-textconv",
                    fromTree,
                    toTree,
                    "--"
                ],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            let allowedPaths: Set<String>? = scope.selectedPaths.map(Set.init)
            let fields = data.split(separator: 0, omittingEmptySubsequences: false)
            var toRestore: [String] = []
            var toDelete: [String] = []
            var index = 0
            while index + 1 < fields.count {
                let status = String(decoding: fields[index], as: UTF8.self)
                let path = String(decoding: fields[index + 1], as: UTF8.self)
                index += 2
                guard !status.isEmpty, !path.isEmpty else { continue }
                if let allowedPaths, !allowedPaths.contains(path) { continue }
                if status.hasPrefix("D") {
                    toDelete.append(path)
                } else {
                    toRestore.append(path)
                }
            }
            return (toRestore, toDelete)
        }
    }

    private func deleteWorkingTreePaths(_ relativePaths: [String], in repositoryURL: URL) throws {
        let fileManager = FileManager.default
        let rootURL = repositoryURL.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = rootURL.path

        var candidateEmptyDirectories: Set<URL> = []

        for relativePath in relativePaths {
            guard !relativePath.isEmpty else { continue }
            let components = (relativePath as NSString).pathComponents
            guard !components.contains(".."), !relativePath.hasPrefix("/") else { continue }

            let fileURL = rootURL.appendingPathComponent(relativePath)
            // Use lstat-style existence check so broken symlinks are also deleted.
            var statBuf = stat()
            if lstat(fileURL.path, &statBuf) == 0 {
                try fileManager.removeItem(at: fileURL)
            }
            candidateEmptyDirectories.insert(fileURL.deletingLastPathComponent())
        }

        // Walk upward from deepest directories first and remove any directory left empty.
        let sortedDirs = candidateEmptyDirectories.sorted { $0.path.count > $1.path.count }
        for startDir in sortedDirs {
            var current = startDir.standardizedFileURL
            while current.path.count > rootPath.count, current.path.hasPrefix(rootPath + "/") {
                if current.lastPathComponent == ".git" { break }
                let contents = (try? fileManager.contentsOfDirectory(atPath: current.path)) ?? ["non-empty"]
                guard contents.isEmpty else { break }
                try? fileManager.removeItem(at: current)
                current = current.deletingLastPathComponent().standardizedFileURL
            }
        }
    }

    private func computeCheckpointTrees(
        in repositoryURL: URL,
        maxUntrackedFileSizeBytes: Int64
    ) async throws -> ComputedCheckpointTrees {
        let readEnv = Self.statusReadEnvironment

        let gitDirData = try await runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-dir"],
            in: repositoryURL,
            environment: readEnv
        )
        let gitDirPath = String(decoding: gitDirData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let gitDirURL = URL(fileURLWithPath: gitDirPath, isDirectory: true)

        let indexPathData = try await runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-path", "index"],
            in: repositoryURL,
            environment: readEnv
        )
        let realIndexPath = String(decoding: indexPathData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let headData = try await runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL,
            environment: readEnv,
            successExitCodes: [0, 1, 128]
        )
        let rawHead = String(decoding: headData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let headHash: String? = rawHead.isEmpty ? nil : rawHead

        let branchData = try await runGitRaw(
            arguments: ["--no-optional-locks", "symbolic-ref", "--quiet", "--short", "HEAD"],
            in: repositoryURL,
            environment: readEnv,
            successExitCodes: [0, 1]
        )
        let rawBranch = String(decoding: branchData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let branchName: String? = rawBranch.isEmpty ? nil : rawBranch

        // Step 1: seed a temporary index from the real index. Everything below reads or writes
        // only this copy: `git write-tree` on the real index would take `index.lock` and rewrite
        // the index, which collides with Git commands run concurrently by other tools.
        let scratchDir = gitDirURL.appendingPathComponent("commit-plus-checkpoints", isDirectory: true)
        let fileManager = FileManager.default
        try fileManager.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        let tempIndexURL = scratchDir.appendingPathComponent("index-\(UUID().uuidString)")
        let tempIndexLockURL = scratchDir.appendingPathComponent(tempIndexURL.lastPathComponent + ".lock")
        defer {
            try? fileManager.removeItem(at: tempIndexURL)
            try? fileManager.removeItem(at: tempIndexLockURL)
        }

        if fileManager.fileExists(atPath: realIndexPath) {
            try fileManager.copyItem(atPath: realIndexPath, toPath: tempIndexURL.path)
        }

        var tempEnv = readEnv
        tempEnv["GIT_INDEX_FILE"] = tempIndexURL.path

        // Step 2: compute the index tree from the copy. Omit it if unmerged entries exist.
        let unmergedData = try await runGitRaw(
            arguments: ["--no-optional-locks", "ls-files", "--unmerged"],
            in: repositoryURL,
            environment: tempEnv
        )
        let indexTreeHash: String?
        if !unmergedData.isEmpty {
            indexTreeHash = nil
        } else {
            let indexTreeData = try await runGitRaw(
                arguments: ["write-tree"],
                in: repositoryURL,
                environment: tempEnv
            )
            let tree = String(decoding: indexTreeData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            indexTreeHash = tree.isEmpty ? nil : tree
        }

        // Identify oversized untracked files and untracked embedded git repos.
        let untrackedData = try await runGitRaw(
            arguments: ["--no-optional-locks", "ls-files", "--others", "--exclude-standard", "-z"],
            in: repositoryURL,
            environment: tempEnv
        )
        let untrackedPaths = untrackedData
            .split(separator: 0, omittingEmptySubsequences: true)
            .map { String(decoding: $0, as: UTF8.self) }

        var skippedPaths: [String] = []
        var excludedNestedRepos: [String] = []
        for path in untrackedPaths {
            if path.hasSuffix("/") {
                let trimmed = String(path.dropLast())
                if !trimmed.isEmpty {
                    excludedNestedRepos.append(trimmed)
                }
                continue
            }
            let fileURL = repositoryURL.appendingPathComponent(path)
            var statBuf = stat()
            if lstat(fileURL.path, &statBuf) == 0,
               (statBuf.st_mode & S_IFMT) == S_IFREG,
               Int64(statBuf.st_size) > maxUntrackedFileSizeBytes {
                skippedPaths.append(path)
            }
        }

        var addArgs = ["add", "-A", "--", "."]
        for skipped in skippedPaths {
            addArgs.append(":(exclude,literal)\(skipped)")
        }
        for nested in excludedNestedRepos {
            addArgs.append(":(exclude,literal)\(nested)")
        }

        _ = try await runGitRaw(
            arguments: addArgs,
            in: repositoryURL,
            environment: tempEnv
        )

        let worktreeTreeData = try await runGitRaw(
            arguments: ["write-tree"],
            in: repositoryURL,
            environment: tempEnv
        )
        let worktreeTreeHash = String(decoding: worktreeTreeData, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return ComputedCheckpointTrees(
            worktreeTreeHash: worktreeTreeHash,
            indexTreeHash: indexTreeHash,
            headHash: headHash,
            branchName: branchName,
            skippedPaths: skippedPaths
        )
    }

    private func checkpointPlumbingEnvironment(capturedAt: Date) -> [String: String] {
        var env = Self.statusReadEnvironment
        let unixSeconds = Int64(floor(capturedAt.timeIntervalSince1970))
        let gitDate = "\(unixSeconds) +0000"
        env["GIT_AUTHOR_NAME"] = Self.checkpointAuthorName
        env["GIT_AUTHOR_EMAIL"] = Self.checkpointAuthorEmail
        env["GIT_COMMITTER_NAME"] = Self.checkpointAuthorName
        env["GIT_COMMITTER_EMAIL"] = Self.checkpointAuthorEmail
        env["GIT_AUTHOR_DATE"] = gitDate
        env["GIT_COMMITTER_DATE"] = gitDate
        return env
    }
}
