// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension GitStatusService {
    private struct ReviewIndexBackup {
        let indexPath: String
        let backupURL: URL?
        let modificationDate: Date?
    }

    private struct ReviewTreeEntry {
        let mode: String
        let id: String
    }

    // MARK: - Split

    /// Commits the units of each group in order, building each commit's tree in a temporary index
    /// from the original HEAD so the files on disk are never written. On any failure or
    /// cancellation HEAD and the index return to their original state.
    func splitReview(
        _ snapshot: ReviewSnapshot,
        groups: [ReviewSplitGroup],
        noVerify: Bool = false,
        signOff: Bool = false,
        in repositoryURL: URL
    ) async throws -> ReviewSplitResult {
        guard !snapshot.scope.isReadOnly else { throw ReviewError.readOnly }
        guard let oldHead = snapshot.headHash else {
            throw ReviewError.splitRefused("Create a first commit before splitting changes.")
        }
        let activeGroups = groups.filter { !$0.unitIDs.isEmpty }
        guard !activeGroups.isEmpty else {
            throw ReviewError.splitRefused("Assign at least one change to a commit.")
        }
        var assigned = Set<String>()
        for group in activeGroups {
            guard !group.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ReviewError.splitRefused("Every commit needs a message.")
            }
            for id in group.unitIDs {
                guard snapshot.unit(withID: id) != nil else { throw ReviewError.unknownUnit }
                guard assigned.insert(id).inserted else {
                    throw ReviewError.splitRefused("A change is assigned to more than one commit.")
                }
            }
        }
        try await ensureReviewSplitPreconditions(snapshot, oldHead: oldHead, in: repositoryURL)

        let gitDirectory = try await gitDirectoryURL(in: repositoryURL)
        let scratch = gitDirectory.appendingPathComponent("commit-plus-review", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let token = UUID().uuidString
        let tempIndex = scratch.appendingPathComponent("index-\(token)")
        let backup = try await backUpReviewIndex(to: scratch.appendingPathComponent("original-\(token)"), in: repositoryURL)
        defer {
            try? FileManager.default.removeItem(at: tempIndex)
            try? FileManager.default.removeItem(at: tempIndex.appendingPathExtension("lock"))
            if let url = backup.backupURL { try? FileManager.default.removeItem(at: url) }
        }

        let trees = try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            try await buildReviewTrees(
                snapshot, groups: activeGroups, oldHead: oldHead, tempIndex: tempIndex, in: repositoryURL
            )
        }

        var created: [ReviewSplitCommit] = []
        var previousHead = oldHead
        var justCommitted = false
        do {
            for (position, group) in activeGroups.enumerated() {
                try Task.checkCancellation()
                guard try await reviewRevision("HEAD", in: repositoryURL) == previousHead else {
                    throw ReviewError.splitFailed(Self.reviewForeignChangeMessage)
                }
                let tree = trees[position]
                let message = group.message
                let parent = previousHead
                justCommitted = false
                let hash = try await Task { [self] in
                    // -i -m keeps the stat data and skip-worktree flags of unchanged entries.
                    _ = try await runGit(arguments: ["read-tree", "-i", "-m", tree], in: repositoryURL)
                    try await commit(message: message, in: repositoryURL, noVerify: noVerify, signOff: signOff)
                    return try await reviewRevision("HEAD", in: repositoryURL)
                }.value
                justCommitted = true
                let committedTree = try await reviewRevision("HEAD^{tree}", in: repositoryURL)
                let committedParent = try await reviewRevision("HEAD^", in: repositoryURL)
                guard committedTree == tree, committedParent == parent else {
                    throw ReviewError.splitFailed(
                        "A hook or another tool changed commit \(position + 1), so the split was undone."
                    )
                }
                created.append(ReviewSplitCommit(hash: hash, message: message, unitIDs: group.unitIDs))
                previousHead = hash
            }
        } catch {
            let head = try? await reviewRevision("HEAD", in: repositoryURL)
            let parent = try? await reviewRevision("HEAD^", in: repositoryURL)
            // Only undo what this split did: HEAD is still where it was, or is our own new commit.
            let ours = head == previousHead || (justCommitted && parent == previousHead)
            guard ours else { throw ReviewError.splitFailed(Self.reviewForeignChangeMessage) }
            await Task { [self] in
                await rollBackReviewSplit(to: oldHead, backup: backup, in: repositoryURL)
            }.value
            throw error
        }

        let newHead = previousHead
        let label = created.count == 1 ? "Commit Selected Changes" : "Split into \(created.count) Commits"
        let entry = await MainActor.run {
            GitUndoEntry(
                repositoryURL: repositoryURL,
                label: label,
                undoOperation: .sequence([
                    .requireHead(newHead),
                    .resetHead(target: oldHead, mode: .soft, expectedHead: newHead)
                ]),
                redoOperation: .sequence([
                    .requireHead(oldHead),
                    .resetHead(target: newHead, mode: .mixed, expectedHead: oldHead)
                ])
            )
        }
        let unassigned = snapshot.units.map(\.id).filter { !assigned.contains($0) }
        return ReviewSplitResult(
            commits: created, oldHead: oldHead, newHead: newHead,
            unassignedUnitIDs: unassigned, undoEntry: entry
        )
    }

    nonisolated static let reviewForeignChangeMessage =
        "Another tool changed the branch while the changes were being committed, so nothing was undone. Check the history before trying again."

    private func reviewRevision(_ revision: String, in repositoryURL: URL) async throws -> String {
        try await runGit(
            arguments: ["rev-parse", "--verify", revision],
            in: repositoryURL, environment: Self.statusReadEnvironment
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func ensureReviewSplitPreconditions(
        _ snapshot: ReviewSnapshot, oldHead: String, in repositoryURL: URL
    ) async throws {
        let operationInProgress = await inProgressOperation(in: repositoryURL) != nil
        let bisecting = await isBisectInProgress(in: repositoryURL)
        if operationInProgress || bisecting {
            throw ReviewError.splitRefused("Finish the current merge, rebase, cherry-pick, revert or bisect before splitting changes.")
        }
        let unmerged = try await runGitRaw(
            arguments: ["--no-optional-locks", "ls-files", "--unmerged", "-z"],
            in: repositoryURL, environment: Self.statusReadEnvironment
        )
        guard unmerged.isEmpty else {
            throw ReviewError.splitRefused("Resolve the merge conflicts before splitting changes.")
        }
        guard try await reviewRevision("HEAD", in: repositoryURL) == oldHead else {
            throw ReviewError.splitRefused("The branch moved after the review was loaded. Reload the review.")
        }
        let current = try await captureTransientWorkingTreeSnapshot(in: repositoryURL)
        guard current.worktreeTreeHash == snapshot.worktreeTreeHash else {
            throw ReviewError.splitRefused("The files changed after the review was loaded. Reload the review.")
        }
    }

    // MARK: - Trees

    private func buildReviewTrees(
        _ snapshot: ReviewSnapshot,
        groups: [ReviewSplitGroup],
        oldHead: String,
        tempIndex: URL,
        in repositoryURL: URL
    ) async throws -> [String] {
        var environment = Self.reviewEnvironment
        environment["GIT_INDEX_FILE"] = tempIndex.path
        let assignedIDs = Set(groups.flatMap(\.unitIDs))
        let wholeFilePaths = snapshot.files.filter { file in
            file.units.contains { assignedIDs.contains($0.id) }
                && (file.units.contains(where: \.isWholeFile) || file.units.allSatisfy { assignedIDs.contains($0.id) })
        }.flatMap(\.paths)
        let treeEntries = try await reviewTreeEntries(
            paths: wholeFilePaths, tree: snapshot.worktreeTreeHash, in: repositoryURL
        )
        let zeroID = String(repeating: "0", count: snapshot.worktreeTreeHash.count)

        var trees: [String] = []
        var selected = Set<String>()
        var previousTree = try await reviewRevision("\(oldHead)^{tree}", in: repositoryURL)
        for (position, group) in groups.enumerated() {
            try Task.checkCancellation()
            selected.formUnion(group.unitIDs)
            try? FileManager.default.removeItem(at: tempIndex)
            _ = try await runGitRaw(arguments: ["read-tree", oldHead], in: repositoryURL, environment: environment)

            var removals: [String] = []
            var additions: [String] = []
            var hunkUnits: [ReviewUnit] = []
            for file in snapshot.files {
                let chosen = file.units.filter { selected.contains($0.id) }
                guard !chosen.isEmpty else { continue }
                if chosen.count == file.units.count || file.units.contains(where: \.isWholeFile) {
                    for path in file.paths {
                        if let entry = treeEntries[path] {
                            additions.append("\(entry.mode) \(entry.id)\t\(path)")
                        } else {
                            removals.append("0 \(zeroID)\t\(path)")
                        }
                    }
                } else {
                    hunkUnits.append(contentsOf: chosen)
                }
            }
            let records = removals + additions
            if !records.isEmpty {
                var input = Data()
                for record in records {
                    input.append(Data(record.utf8))
                    input.append(0)
                }
                _ = try await runGitRaw(
                    arguments: ["update-index", "-z", "--index-info"],
                    in: repositoryURL, environment: environment, inputData: input
                )
            }
            if !hunkUnits.isEmpty {
                _ = try await runGitRaw(
                    arguments: ["apply", "--cached", "--whitespace=nowarn", "-"],
                    in: repositoryURL, environment: environment,
                    inputData: Data(ReviewPatchBuilder.combined(hunkUnits, in: snapshot.files, present: [], reverse: false).utf8)
                )
            }
            let tree = String(decoding: try await runGitRaw(
                arguments: ["write-tree"], in: repositoryURL, environment: environment
            ), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            guard tree != previousTree else {
                throw ReviewError.splitFailed("Commit \(position + 1) would not change anything.")
            }
            trees.append(tree)
            previousTree = tree
        }
        return trees
    }

    /// Entries of `tree` for exactly these paths; a missing key means the path is absent.
    private func reviewTreeEntries(
        paths: [String], tree: String, in repositoryURL: URL
    ) async throws -> [String: ReviewTreeEntry] {
        var result: [String: ReviewTreeEntry] = [:]
        let wanted = Set(paths)
        let unique = Array(wanted).sorted()
        let chunkSize = 200
        for start in stride(from: 0, to: unique.count, by: chunkSize) {
            let chunk = Array(unique[start..<min(start + chunkSize, unique.count)])
            let data = try await runGitRaw(
                arguments: ["ls-tree", "-r", "-z", "--full-tree", tree, "--"] + chunk,
                in: repositoryURL, environment: Self.reviewEnvironment
            )
            for record in data.split(separator: 0, omittingEmptySubsequences: true) {
                guard let tab = record.firstIndex(of: 0x09) else { continue }
                let meta = String(decoding: record[record.startIndex..<tab], as: UTF8.self).split(separator: " ")
                let path = String(decoding: record[record.index(after: tab)...], as: UTF8.self)
                guard meta.count == 3, wanted.contains(path) else { continue }
                result[path] = ReviewTreeEntry(mode: String(meta[0]), id: String(meta[2]))
            }
        }
        return result
    }

    // MARK: - Rollback

    private func backUpReviewIndex(to url: URL, in repositoryURL: URL) async throws -> ReviewIndexBackup {
        let path = String(decoding: try await runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--path-format=absolute", "--git-path", "index"],
            in: repositoryURL, environment: Self.statusReadEnvironment
        ), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard FileManager.default.fileExists(atPath: path) else {
            return ReviewIndexBackup(indexPath: path, backupURL: nil, modificationDate: nil)
        }
        let date = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        try FileManager.default.copyItem(atPath: path, toPath: url.path)
        return ReviewIndexBackup(indexPath: path, backupURL: url, modificationDate: date)
    }

    private func rollBackReviewSplit(to oldHead: String, backup: ReviewIndexBackup, in repositoryURL: URL) async {
        _ = try? await runGit(arguments: ["reset", "--soft", "--quiet", oldHead], in: repositoryURL)
        let fileManager = FileManager.default
        let indexURL = URL(fileURLWithPath: backup.indexPath)
        guard let backupURL = backup.backupURL else {
            try? fileManager.removeItem(at: indexURL)
            return
        }
        let staging = URL(fileURLWithPath: backup.indexPath + ".commit-plus-restore")
        try? fileManager.removeItem(at: staging)
        do {
            try fileManager.copyItem(at: backupURL, to: staging)
            // Racy-git checks compare entry times with the index file's own time.
            if let date = backup.modificationDate {
                try fileManager.setAttributes([.modificationDate: date], ofItemAtPath: staging.path)
            }
            _ = try fileManager.replaceItemAt(indexURL, withItemAt: staging)
        } catch {
            try? fileManager.removeItem(at: staging)
        }
    }
}
