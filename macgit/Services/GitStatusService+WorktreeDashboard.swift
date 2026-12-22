// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Reads for the Worktree Dashboard: base branches, per-worktree divergence, combined diffs and
/// conflict previews. Every Git call goes through the `runGit` helpers.
extension GitStatusService {
    nonisolated static let worktreeDashboardMaxConcurrentReads = 4
    nonisolated static let worktreeDashboardMaxStatCalls = 500
    nonisolated static let worktreeDashboardMaxUntrackedFileBytes = 1_000_000
    nonisolated static let worktreeDashboardMaxUntrackedFilesCounted = 200
    nonisolated static let minimumGitForConflictPreview = "2.38"

    // MARK: - Base branch

    /// `origin/HEAD`'s branch when a local branch of that name exists, else the main worktree's branch.
    func repositoryDefaultBranch(in repositoryURL: URL) async -> String? {
        let locals = Set(await localBranches(in: repositoryURL))
        let remoteNames = await remotes(in: repositoryURL)
        let preferred = remoteNames.contains("origin") ? ["origin"] : []
        for remote in preferred + remoteNames.filter({ $0 != "origin" }) {
            guard let remoteDefault = await defaultBranch(in: repositoryURL, remote: remote) else { continue }
            let prefix = "\(remote)/"
            let name = remoteDefault.hasPrefix(prefix) ? String(remoteDefault.dropFirst(prefix.count)) : remoteDefault
            if locals.contains(name) { return name }
        }
        let output = (try? await runGit(arguments: ["worktree", "list", "--porcelain"], in: repositoryURL)) ?? ""
        if let mainBranch = parseWorktreePorcelain(output).first?.branch, locals.contains(mainBranch) {
            return mainBranch
        }
        return nil
    }

    /// The branch that `branch` was created from, read from the first reflog entry
    /// (`branch: Created from <ref>`). Nil when the reflog is gone or names something that is not a branch.
    func worktreeBranchCreationSource(of branch: String, in repositoryURL: URL) async -> String? {
        guard let output = try? await runGit(
            arguments: ["reflog", "show", "--format=%gs", "refs/heads/\(branch)"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ) else { return nil }
        guard let last = output.split(whereSeparator: \.isNewline).last else { return nil }
        let prefix = "branch: Created from "
        guard last.hasPrefix(prefix) else { return nil }
        let reference = last.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !reference.isEmpty, reference != "HEAD" else { return nil }

        let locals = Set(await localBranches(in: repositoryURL))
        var candidates = [reference]
        if reference.hasPrefix("refs/heads/") { candidates.append(String(reference.dropFirst("refs/heads/".count))) }
        if reference.hasPrefix("refs/remotes/") { candidates.append(String(reference.dropFirst("refs/remotes/".count))) }
        let remoteNames = Set(await remotes(in: repositoryURL))
        for candidate in candidates {
            if locals.contains(candidate), candidate != branch { return candidate }
            if let slash = candidate.firstIndex(of: "/"), remoteNames.contains(String(candidate[..<slash])) {
                let local = String(candidate[candidate.index(after: slash)...])
                if locals.contains(local), local != branch { return local }
            }
        }
        return nil
    }

    /// Override, then the branch's creation source, then the repository default branch.
    func resolveWorktreeBase(
        for branch: String?,
        gitCommonDirectory: URL,
        in repositoryURL: URL
    ) async -> WorktreeBaseResolution {
        if let branch {
            let locals = Set(await localBranches(in: repositoryURL))
            if let override = WorktreeBaseStore().base(for: branch, in: gitCommonDirectory), locals.contains(override) {
                return WorktreeBaseResolution(branch: override, source: .override)
            }
            if let created = await worktreeBranchCreationSource(of: branch, in: repositoryURL) {
                return WorktreeBaseResolution(branch: created, source: .createdFrom)
            }
        }
        return WorktreeBaseResolution(
            branch: await repositoryDefaultBranch(in: repositoryURL),
            source: .repositoryDefault
        )
    }

    func setWorktreeBaseOverride(_ base: String?, for branch: String, in repositoryURL: URL) async throws {
        let gitDirectory = try await gitCommonDirectory(in: repositoryURL)
        try WorktreeBaseStore().setBase(base, for: branch, in: gitDirectory)
    }

    // MARK: - Stats

    /// Divergence and changes of one worktree against `base`, or nil when its folder is missing.
    func worktreeDashboardStats(
        at path: URL,
        base: String?,
        in repositoryURL: URL
    ) async -> WorktreeDashboardStats? {
        guard FileManager.default.fileExists(atPath: path.path) else { return nil }
        let environment = Self.statusReadEnvironment
        var stats = WorktreeDashboardStats()
        stats.uncommittedCount = max(0, await dirtyCount(in: path))

        var baseReference: String?
        if let base, await tipHash(for: "refs/heads/\(base)", in: path) != nil {
            baseReference = "refs/heads/\(base)"
        }
        let hasHead = await tipHash(for: "HEAD", in: path) != nil

        if let baseReference, hasHead {
            if let counts = try? await runGit(
                arguments: ["rev-list", "--left-right", "--count", "\(baseReference)...HEAD"],
                in: path,
                environment: environment
            ) {
                let parts = counts.split(whereSeparator: { $0 == "\t" || $0 == " " || $0 == "\n" })
                if parts.count == 2 {
                    stats.behind = Int(parts[0]) ?? 0
                    stats.ahead = Int(parts[1]) ?? 0
                }
            }
            stats.mergeBase = (try? await runGit(
                arguments: ["merge-base", baseReference, "HEAD"],
                in: path,
                environment: environment
            ))?.trimmingCharacters(in: .whitespacesAndNewlines)
            if stats.mergeBase?.isEmpty == true { stats.mergeBase = nil }
        }

        guard hasHead else { return stats }
        let comparison = stats.mergeBase ?? baseReference ?? "HEAD"

        if let numstat = try? await runGit(
            arguments: ["diff", "--numstat", "-z", "--no-renames", "--no-ext-diff", "--no-textconv", comparison, "--"],
            in: path,
            environment: environment
        ) {
            let totals = Self.parseNumstatTotals(numstat)
            stats.addedLines = totals.added
            stats.removedLines = totals.removed
        }

        var changed: Set<String> = []
        if let names = try? await runGit(
            arguments: ["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", comparison, "--"],
            in: path,
            environment: environment
        ) {
            changed.formUnion(Self.pathList(from: names))
        }
        var untracked: [String] = []
        if let others = try? await runGit(
            arguments: ["ls-files", "--others", "--exclude-standard", "-z"],
            in: path,
            environment: environment
        ) {
            untracked = Self.pathList(from: others).filter { !$0.hasSuffix("/") }.sorted()
            changed.formUnion(untracked)
        }
        stats.changedPaths = changed
        stats.addedLines += Self.countAddedLines(inUntracked: untracked, in: path)
        stats.lastModified = await newestModificationDate(of: changed, in: path)
        return stats
    }

    private func newestModificationDate(of paths: Set<String>, in worktree: URL) async -> Date? {
        var newest: Date?
        for relative in paths.sorted().prefix(Self.worktreeDashboardMaxStatCalls) {
            var info = stat()
            guard lstat(worktree.appendingPathComponent(relative).path, &info) == 0 else { continue }
            let date = Date(
                timeIntervalSince1970: TimeInterval(info.st_mtimespec.tv_sec)
                    + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000
            )
            if newest == nil || date > newest! { newest = date }
        }
        if let newest { return newest }
        guard let output = try? await runGit(
            arguments: ["log", "-1", "--format=%ct", "HEAD"],
            in: worktree,
            environment: Self.statusReadEnvironment
        ), let seconds = TimeInterval(output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            return nil
        }
        return Date(timeIntervalSince1970: seconds)
    }

    /// Sums `git diff --numstat -z --no-renames` output. Binary files (`-`) count as zero.
    nonisolated static func parseNumstatTotals(_ output: String) -> (added: Int, removed: Int) {
        var added = 0
        var removed = 0
        for record in output.split(separator: "\0", omittingEmptySubsequences: true) {
            let fields = record.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3 else { continue }
            added += Int(fields[0]) ?? 0
            removed += Int(fields[1]) ?? 0
        }
        return (added, removed)
    }

    /// Counts lines in untracked text files, skipping binaries, large files and files past the cap.
    nonisolated static func countAddedLines(inUntracked paths: [String], in worktree: URL) -> Int {
        var total = 0
        for relative in paths.prefix(worktreeDashboardMaxUntrackedFilesCounted) {
            let url = worktree.appendingPathComponent(relative)
            var info = stat()
            guard lstat(url.path, &info) == 0,
                  (info.st_mode & S_IFMT) == S_IFREG,
                  Int(info.st_size) <= worktreeDashboardMaxUntrackedFileBytes,
                  let data = try? Data(contentsOf: url),
                  !data.contains(0) else { continue }
            var lines = data.reduce(0) { $1 == 0x0A ? $0 + 1 : $0 }
            if let last = data.last, last != 0x0A { lines += 1 }
            total += lines
        }
        return total
    }

    // MARK: - Agent sessions

    /// The newest of the worktree's agent checkpoints and agent audit records.
    func worktreeAgentSession(
        at path: URL,
        auditStore: RepositoryActionAuditStore = .shared
    ) async -> WorktreeAgentSession? {
        var candidates: [WorktreeAgentSession] = []
        if FileManager.default.fileExists(atPath: path.path),
           let checkpoints = try? await listCheckpoints(in: path),
           let newest = checkpoints.first(where: { $0.trigger == .agent }) {
            let name = [newest.sessionLabel, newest.label]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? "Agent"
            candidates.append(WorktreeAgentSession(name: name, lastSeen: newest.capturedAt, source: .checkpoint))
        }
        if let activity = await auditStore.latestAgentActivity(repositoryPath: path.standardizedFileURL.path) {
            let name = activity.actorName.flatMap { $0.isEmpty ? nil : $0 } ?? "Agent"
            candidates.append(WorktreeAgentSession(name: name, lastSeen: activity.finishedAt, source: .audit))
        }
        return candidates.max { $0.lastSeen < $1.lastSeen }
    }

    // MARK: - Rows

    /// One row per worktree. `onlyPaths` limits the rows to those worktrees (for per-worktree refreshes).
    func worktreeDashboardRows(
        in repositoryURL: URL,
        onlyPaths: Set<String>? = nil,
        auditStore: RepositoryActionAuditStore = .shared
    ) async -> [WorktreeDashboardRow] {
        let output = (try? await runGit(arguments: ["worktree", "list", "--porcelain"], in: repositoryURL)) ?? ""
        let parsed = parseWorktreePorcelain(output).filter { !$0.isBare }
        guard let mainPath = parsed.first?.path else { return [] }
        let gitDirectory = try? await gitCommonDirectory(in: repositoryURL)
        let labels = gitDirectory.map { WorktreeLabelStore().labels(in: $0) } ?? [:]
        let mainKey = WorktreeLabelStore.key(for: mainPath)
        let selected = parsed.filter { onlyPaths?.contains(WorktreeLabelStore.key(for: $0.path)) ?? true }

        var rows: [Int: WorktreeDashboardRow] = [:]
        var next = 0
        await withTaskGroup(of: (Int, WorktreeDashboardRow).self) { group in
            func add(_ index: Int) {
                let entry = selected[index]
                group.addTask {
                    let row = await self.worktreeDashboardRow(
                        for: entry,
                        isMain: WorktreeLabelStore.key(for: entry.path) == mainKey,
                        label: labels[WorktreeLabelStore.key(for: entry.path)],
                        gitCommonDirectory: gitDirectory,
                        repositoryURL: repositoryURL,
                        auditStore: auditStore
                    )
                    return (index, row)
                }
            }
            while next < min(Self.worktreeDashboardMaxConcurrentReads, selected.count) {
                add(next)
                next += 1
            }
            for await (index, row) in group {
                rows[index] = row
                if next < selected.count {
                    add(next)
                    next += 1
                }
            }
        }
        return selected.indices.compactMap { rows[$0] }
    }

    private func worktreeDashboardRow(
        for entry: ParsedWorktree,
        isMain: Bool,
        label: String?,
        gitCommonDirectory: URL?,
        repositoryURL: URL,
        auditStore: RepositoryActionAuditStore
    ) async -> WorktreeDashboardRow {
        let exists = FileManager.default.fileExists(atPath: entry.path.path)
        let state: WorktreeDashboardState
        if entry.isPrunable {
            state = .prunable
        } else if !exists {
            state = .missing
        } else if entry.isLocked {
            state = .locked
        } else if entry.isDetached || entry.branch == nil {
            state = .detached
        } else {
            state = .normal
        }

        let base: WorktreeBaseResolution
        if let gitCommonDirectory {
            base = await resolveWorktreeBase(for: entry.branch, gitCommonDirectory: gitCommonDirectory, in: repositoryURL)
        } else {
            base = WorktreeBaseResolution(branch: await repositoryDefaultBranch(in: repositoryURL), source: .repositoryDefault)
        }
        let stats = exists ? await worktreeDashboardStats(at: entry.path, base: base.branch, in: repositoryURL) : nil
        let agent = await worktreeAgentSession(at: entry.path, auditStore: auditStore)
        return WorktreeDashboardRow(
            path: entry.path,
            head: entry.head,
            branch: entry.branch,
            label: label,
            isMain: isMain,
            isLocked: entry.isLocked,
            state: state,
            base: base,
            stats: stats,
            agent: agent
        )
    }

    // MARK: - Combined diff

    /// The worktree's changes against its base: committed, uncommitted and untracked files.
    func worktreeCombinedDiff(
        at path: URL,
        base: String?,
        in repositoryURL: URL
    ) async throws -> WorktreeCombinedDiff {
        let environment = Self.statusReadEnvironment
        var mergeBase: String?
        if let base {
            mergeBase = (try? await runGit(
                arguments: ["merge-base", "refs/heads/\(base)", "HEAD"],
                in: path,
                environment: environment
            ))?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let head = try await runGit(arguments: ["rev-parse", "HEAD"], in: path, environment: environment)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let from = (mergeBase?.isEmpty == false) ? mergeBase! : head
        let transient = try await captureTransientWorkingTreeSnapshot(in: path)
        let snapshot = ReferenceComparisonSnapshot(
            base: from,
            target: transient.commitHash,
            mergeBases: [from],
            baseOnlyCount: 0,
            targetOnlyCount: 0
        )
        let files = try await comparisonFiles(snapshot: snapshot, mode: .tips, in: path)
        return WorktreeCombinedDiff(snapshot: snapshot, files: files)
    }

    // MARK: - Conflict preview

    /// The commit that represents one side: HEAD for a clean worktree, a temporary commit of the
    /// working tree otherwise. Creates no ref and touches no index, branch or working tree.
    func conflictPreviewCommit(for side: WorktreeConflictSide, in repositoryURL: URL) async throws -> String {
        switch side {
        case .revision(let revision):
            return try await runGit(
                arguments: ["rev-parse", "--verify", "\(revision)^{commit}"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        case .worktree(let path):
            if await dirtyCount(in: path) > 0 {
                return try await captureTransientWorkingTreeSnapshot(in: path).commitHash
            }
            return try await runGit(
                arguments: ["rev-parse", "--verify", "HEAD"],
                in: path,
                environment: Self.statusReadEnvironment
            ).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// The paths that would conflict if both sides were merged, computed with `git merge-tree`.
    func previewWorktreeConflicts(
        left: WorktreeConflictSide,
        right: WorktreeConflictSide,
        in repositoryURL: URL
    ) async -> WorktreeConflictPreview {
        let leftCommit: String
        let rightCommit: String
        do {
            leftCommit = try await conflictPreviewCommit(for: left, in: repositoryURL)
            rightCommit = try await conflictPreviewCommit(for: right, in: repositoryURL)
        } catch {
            return .unavailable(error.localizedDescription)
        }
        do {
            _ = try await runGit(
                arguments: ["merge-tree", "--write-tree", "--name-only", "--no-messages", "-z", leftCommit, rightCommit],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            )
            return .clean
        } catch GitError.commandFailed(let output) {
            return Self.conflictPreview(fromMergeTreeFailure: output)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    /// Maps a failed `merge-tree` run to a preview. Output that starts with a tree id lists conflicting
    /// paths; anything else (an unknown `--write-tree` option on Git older than 2.38, for example) is unavailable.
    nonisolated static func conflictPreview(fromMergeTreeFailure output: String) -> WorktreeConflictPreview {
        let components: [Substring]
        if output.contains("\0") {
            components = output.split(separator: "\0", omittingEmptySubsequences: true)
        } else {
            components = output.split(whereSeparator: \.isNewline)
        }
        if let tree = components.first, [40, 64].contains(tree.count), tree.allSatisfy(\.isHexDigit) {
            return .conflicts(components.dropFirst().map(String.init).sorted())
        }
        let lowered = output.lowercased()
        if lowered.contains("unknown option") || lowered.contains("write-tree") || lowered.contains("usage:") {
            return .unavailable("Conflict preview needs Git \(minimumGitForConflictPreview) or later.")
        }
        let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return .unavailable(message.isEmpty ? "Conflict preview is unavailable." : message)
    }
}
