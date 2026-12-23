// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum ReviewPatchBuilder {
    /// One patch for hunk units, in order. Units of the same file share one `---`/`+++` header.
    ///
    /// `git apply` searches from the position in the header and takes the nearest match, so the
    /// positions must describe the image the patch is applied to, not the full reviewed diff:
    /// - `present`: units of the file already in that image (accepted units for the index, every
    ///   unit for the working tree, none for a fresh temporary index).
    /// - forward: old = oldStart + changes of present units before it; new = old + changes of
    ///   patch units before it.
    /// - reverse (patch units are all present): new = oldStart + changes of present units before
    ///   it; old = new - changes of patch units before it.
    static func combined(
        _ units: [ReviewUnit], in files: [ReviewFile], present: Set<String>, reverse: Bool
    ) -> String {
        var order: [String] = []
        for unit in units where !order.contains(unit.path) { order.append(unit.path) }
        let selected = Set(units.map(\.id))
        var result = ""
        for path in order {
            let fileUnits = files.first { $0.path == path }?.units ?? units.filter { $0.path == path }
            guard let header = fileUnits.compactMap(\.hunkPatch).first?.fileHeader else { continue }
            result += header
            var presentShift = 0
            var patchShift = 0
            for unit in fileUnits {
                guard let hunk = unit.hunkPatch else { continue }
                if selected.contains(unit.id) {
                    // Convert Git's "line before" convention for empty ranges to a first-line position.
                    let first = hunk.oldCount == 0 ? hunk.oldStart + 1 : hunk.oldStart
                    let imagePosition = first + presentShift
                    let oldPosition: Int
                    let newPosition: Int
                    if reverse {
                        newPosition = imagePosition
                        oldPosition = imagePosition - patchShift
                    } else {
                        oldPosition = imagePosition
                        newPosition = imagePosition + patchShift
                    }
                    result += hunk.text(
                        oldStart: hunk.oldCount == 0 ? oldPosition - 1 : oldPosition,
                        newStart: hunk.newCount == 0 ? newPosition - 1 : newPosition
                    )
                    patchShift += hunk.lineDelta
                }
                if present.contains(unit.id) { presentShift += hunk.lineDelta }
            }
        }
        return result
    }
}

extension GitStatusService {
    nonisolated static var reviewEnvironment: [String: String] {
        var environment = statusReadEnvironment
        environment["GIT_LITERAL_PATHSPECS"] = "1"
        return environment
    }

    // MARK: - Loading

    func loadReview(
        scope: ReviewScope,
        maxTotalChangedLines: Int = ReviewLimits.maxTotalChangedLines,
        in repositoryURL: URL
    ) async throws -> ReviewSnapshot {
        try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            let transient = try await captureTransientWorkingTreeSnapshot(in: repositoryURL)
            try Task.checkCancellation()
            let base: String
            switch scope {
            case .uncommitted:
                guard transient.indexTreeHash != nil else { throw ReviewError.conflicts }
                if let head = transient.headHash {
                    base = head
                } else {
                    base = try await reviewEmptyTree(in: repositoryURL)
                }
            case .branch(let name):
                base = try await reviewBranchBase(name, headHash: transient.headHash, in: repositoryURL)
            }
            var (files, truncated) = try await reviewDiffFiles(
                base: base, target: transient.commitHash,
                maxTotalChangedLines: maxTotalChangedLines, in: repositoryURL
            )
            try Task.checkCancellation()
            var accepted = Set<String>()
            if case .uncommitted = scope, !files.isEmpty {
                accepted = try await markAcceptedReviewUnits(
                    in: &files, base: base, maxTotalChangedLines: maxTotalChangedLines, repositoryURL: repositoryURL
                )
            }
            return ReviewSnapshot(
                scope: scope,
                baseCommit: base,
                targetCommit: transient.commitHash,
                worktreeTreeHash: transient.worktreeTreeHash,
                indexTreeHash: transient.indexTreeHash,
                headHash: transient.headHash,
                branchName: transient.branchName,
                files: files,
                acceptedUnitIDs: accepted,
                skippedPaths: transient.skippedPaths,
                isTruncated: truncated || files.contains(where: \.isTruncated)
            )
        }
    }

    func reviewEmptyTree(in repositoryURL: URL) async throws -> String {
        try await runGit(
            arguments: ["hash-object", "-t", "tree", "/dev/null"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func reviewBranchBase(_ base: String, headHash: String?, in repositoryURL: URL) async throws -> String {
        guard headHash != nil else { throw ReviewError.noCommonAncestor(base) }
        for candidate in ["refs/heads/\(base)", base] {
            guard let tip = try? await runGit(
                arguments: ["rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ).trimmingCharacters(in: .whitespacesAndNewlines), !tip.isEmpty else { continue }
            guard let mergeBase = try? await runGit(
                arguments: ["merge-base", tip, "HEAD"],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ).trimmingCharacters(in: .whitespacesAndNewlines), !mergeBase.isEmpty else {
                throw ReviewError.noCommonAncestor(base)
            }
            return mergeBase
        }
        throw ReviewError.noCommonAncestor(base)
    }

    private func reviewDiffArguments(
        _ extra: [String], base: String, target: String?, only paths: [String] = []
    ) -> [String] {
        var arguments = ["--no-optional-locks"] + ReviewDiffParser.configOverrides + ["diff"] + extra
            + ReviewDiffParser.diffOptions
        if let target {
            arguments += [base, target]
        } else {
            arguments += ["--cached", base]
        }
        arguments.append("--")
        arguments += paths
        return arguments
    }

    /// Diff of `base` against `target`, or against the index when `target` is nil.
    private func reviewDiffFiles(
        base: String, target: String?, maxTotalChangedLines: Int, in repositoryURL: URL
    ) async throws -> (files: [ReviewFile], isTruncated: Bool) {
        let environment = Self.statusReadEnvironment
        let rawData = try await runGitRaw(
            arguments: reviewDiffArguments(["--raw", "-z", "--no-abbrev"], base: base, target: target),
            in: repositoryURL, environment: environment
        )
        let entries = ReviewDiffParser.parseRaw(rawData)
        guard !entries.isEmpty else { return ([], false) }
        try Task.checkCancellation()

        let numstat = ReviewDiffParser.parseNumstat(try await runGitRaw(
            arguments: reviewDiffArguments(["--numstat", "-z"], base: base, target: target),
            in: repositoryURL, environment: environment
        ))
        var truncatedPaths = Set<String>()
        var running = 0
        for entry in entries {
            let changed = numstat[entry.path] ?? 0
            if changed > ReviewLimits.maxFileChangedLines || running + changed > maxTotalChangedLines {
                truncatedPaths.insert(entry.path)
            } else {
                running += changed
            }
        }
        try Task.checkCancellation()
        guard !truncatedPaths.isEmpty else {
            let patch = try await reviewPatch(base: base, target: target, in: repositoryURL)
            return (try ReviewDiffParser.files(entries: entries, patch: patch), false)
        }

        // As a pathspec, a file replaced by a folder of the same name would also match the folder.
        let folders = Set(entries.flatMap { entry in
            entry.path.indices.filter { entry.path[$0] == "/" }.map { String(entry.path[..<$0]) }
        })
        for entry in entries where folders.contains(entry.path) { truncatedPaths.insert(entry.path) }

        // Read the files within the limit by name, in batches: naming every file that is left out
        // instead can exceed the system's limit for a command line.
        let shown = entries.filter { !truncatedPaths.contains($0.path) }
        var filesByPath: [String: ReviewFile] = [:]
        for batch in Self.reviewBatches(shown) {
            try Task.checkCancellation()
            let patch = try await reviewPatch(
                base: base, target: target, only: batch.flatMap { entry in [entry.oldPath, entry.path].compactMap { $0 } },
                findsRenames: batch[0].oldPath != nil, in: repositoryURL
            )
            for file in try ReviewDiffParser.files(entries: batch, patch: patch) { filesByPath[file.path] = file }
        }
        for file in try ReviewDiffParser.files(
            entries: entries.filter { truncatedPaths.contains($0.path) }, patch: Data(), truncatedPaths: truncatedPaths
        ) { filesByPath[file.path] = file }
        return (entries.compactMap { filesByPath[$0.path] }, true)
    }

    private func reviewPatch(
        base: String, target: String?, only paths: [String] = [], findsRenames: Bool = true, in repositoryURL: URL
    ) async throws -> Data {
        var environment = Self.statusReadEnvironment
        if !paths.isEmpty { environment["GIT_LITERAL_PATHSPECS"] = "1" }
        var arguments = reviewDiffArguments(["-p"], base: base, target: target, only: paths)
        if !findsRenames, let index = arguments.firstIndex(of: "--find-renames") { arguments[index] = "--no-renames" }
        do {
            return try await runGitRaw(
                arguments: arguments, in: repositoryURL, environment: environment,
                outputByteLimit: ReviewLimits.maxPatchBytes
            )
        } catch GitError.commandFailed(let message) where message.contains("exceeds the preview limit") {
            throw ReviewError.tooLarge
        }
    }

    /// Splits entries so each batch fits on a command line. Renames are kept apart from the rest,
    /// so Git cannot pair files here that it did not pair in the full diff.
    nonisolated static func reviewBatches(
        _ entries: [ReviewRawEntry], maxBytes: Int = 200_000
    ) -> [[ReviewRawEntry]] {
        var batches: [[ReviewRawEntry]] = []
        for group in [entries.filter { $0.oldPath == nil }, entries.filter { $0.oldPath != nil }] {
            var batch: [ReviewRawEntry] = []
            var size = 0
            for entry in group {
                let bytes = entry.path.utf8.count + (entry.oldPath?.utf8.count ?? 0) + 16
                if !batch.isEmpty, size + bytes > maxBytes {
                    batches.append(batch)
                    batch = []
                    size = 0
                }
                batch.append(entry)
                size += bytes
            }
            if !batch.isEmpty { batches.append(batch) }
        }
        return batches
    }

    /// Compares the index against the base to find units already staged, and flags files whose
    /// staged content is not a set of reviewed units.
    private func markAcceptedReviewUnits(
        in files: inout [ReviewFile], base: String, maxTotalChangedLines: Int, repositoryURL: URL
    ) async throws -> Set<String> {
        let staged = try await reviewDiffFiles(
            base: base, target: nil, maxTotalChangedLines: maxTotalChangedLines, in: repositoryURL
        ).files
        guard !staged.isEmpty else { return [] }
        let stagedByPath = Dictionary(staged.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var accepted = Set<String>()
        for index in files.indices {
            let file = files[index]
            let stagedMain = stagedByPath[file.path]
            let stagedOld = file.oldPath.flatMap { stagedByPath[$0] }
            guard stagedMain != nil || stagedOld != nil else { continue }
            if let stagedMain, stagedOld == nil, Self.isSameChange(stagedMain, file) {
                accepted.formUnion(file.units.map(\.id))
            } else if file.units.contains(where: \.isWholeFile) {
                files[index].isPartlyStaged = true
            } else if let stagedMain, stagedOld == nil, let matched = Self.matchStagedHunks(stagedMain, to: file) {
                accepted.formUnion(matched)
            } else {
                files[index].isPartlyStaged = true
            }
        }
        return accepted
    }

    /// Compares contents, not unit ids: a file cut by the size limit in one diff may be complete in
    /// the other, smaller one.
    nonisolated static func isSameChange(_ lhs: ReviewFile, _ rhs: ReviewFile) -> Bool {
        lhs.path == rhs.path && lhs.oldPath == rhs.oldPath
            && lhs.oldID == rhs.oldID && lhs.newID == rhs.newID
            && lhs.oldMode == rhs.oldMode && lhs.newMode == rhs.newMode
    }

    /// Reviewed unit ids for every staged hunk, matched by body and position in the base (both
    /// diffs start from the same base). Nil when a staged hunk matches none.
    nonisolated static func matchStagedHunks(_ staged: ReviewFile, to reviewed: ReviewFile) -> [String]? {
        var matched: [String] = []
        for unit in staged.units {
            guard let hunk = unit.hunkPatch,
                  let match = reviewed.units.first(where: { candidate in
                      guard let other = candidate.hunkPatch else { return false }
                      return other.oldStart == hunk.oldStart && other.body == hunk.body
                  }) else { return nil }
            matched.append(match.id)
        }
        return matched
    }

    // MARK: - Accept and unaccept

    func acceptReviewUnit(
        _ unit: ReviewUnit, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry {
        try ensureReviewWritable(snapshot)
        guard let file = snapshot.file(containing: unit.id) else { throw ReviewError.unknownUnit }
        guard !snapshot.acceptedUnitIDs.contains(unit.id) else { throw ReviewError.alreadyAccepted }
        if let hunk = unit.hunkPatch {
            guard !file.isPartlyStaged else { throw ReviewError.partlyStaged(file.path) }
            try await verifyReviewIndexUnchanged(file, against: snapshot, repositoryURL: repositoryURL)
            let patch = ReviewPatchBuilder.combined(
                [unit], in: snapshot.files, present: snapshot.acceptedUnitIDs, reverse: false
            )
            try await applyPatch(patch, in: repositoryURL, cached: true)
            return await Self.reviewPatchEntry(
                repositoryURL: repositoryURL, label: "Accept hunk in \(Self.reviewName(file.path))",
                patch: patch, cached: true, reverse: false
            )
        }
        try await verifyReviewUnchanged(file, against: snapshot, repositoryURL: repositoryURL)
        try await stageReviewPaths(unit.paths, in: repositoryURL)
        return await Self.reviewStageEntry(repositoryURL: repositoryURL, paths: unit.paths, stage: true)
    }

    func unacceptReviewUnit(
        _ unit: ReviewUnit, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry {
        try ensureReviewWritable(snapshot)
        guard let file = snapshot.file(containing: unit.id) else { throw ReviewError.unknownUnit }
        guard snapshot.acceptedUnitIDs.contains(unit.id) else { throw ReviewError.notAccepted }
        if unit.hunkPatch != nil {
            try await verifyReviewIndexUnchanged(file, against: snapshot, repositoryURL: repositoryURL)
            let patch = ReviewPatchBuilder.combined(
                [unit], in: snapshot.files, present: snapshot.acceptedUnitIDs, reverse: true
            )
            try await applyPatch(patch, in: repositoryURL, cached: true, reverse: true)
            return await Self.reviewPatchEntry(
                repositoryURL: repositoryURL, label: "Unaccept hunk in \(Self.reviewName(file.path))",
                patch: patch, cached: true, reverse: true
            )
        }
        try await unstageReviewPaths(unit.paths, isUnborn: snapshot.isUnborn, in: repositoryURL)
        return await Self.reviewStageEntry(repositoryURL: repositoryURL, paths: unit.paths, stage: false)
    }

    /// Stages everything of the file that is not accepted yet. Returns nil when nothing was left.
    func acceptReviewFile(
        _ file: ReviewFile, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry? {
        try ensureReviewWritable(snapshot)
        guard let current = snapshot.file(at: file.path) else { throw ReviewError.unknownUnit }
        let pending = current.units.filter { !snapshot.acceptedUnitIDs.contains($0.id) }
        guard !pending.isEmpty || current.isPartlyStaged else { return nil }
        if current.isPartlyStaged || current.units.contains(where: \.isWholeFile) {
            try await verifyReviewUnchanged(current, against: snapshot, repositoryURL: repositoryURL)
            try await stageReviewPaths(current.paths, in: repositoryURL)
            return await Self.reviewStageEntry(repositoryURL: repositoryURL, paths: current.paths, stage: true)
        }
        try await verifyReviewIndexUnchanged(current, against: snapshot, repositoryURL: repositoryURL)
        let patch = ReviewPatchBuilder.combined(
            pending, in: snapshot.files, present: snapshot.acceptedUnitIDs, reverse: false
        )
        try await applyPatch(patch, in: repositoryURL, cached: true)
        return await Self.reviewPatchEntry(
            repositoryURL: repositoryURL, label: "Accept \(Self.reviewName(current.path))",
            patch: patch, cached: true, reverse: false
        )
    }

    func unacceptReviewFile(
        _ file: ReviewFile, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry? {
        try ensureReviewWritable(snapshot)
        guard let current = snapshot.file(at: file.path) else { throw ReviewError.unknownUnit }
        let acceptedUnits = current.units.filter { snapshot.acceptedUnitIDs.contains($0.id) }
        guard !acceptedUnits.isEmpty || current.isPartlyStaged else { return nil }
        if current.isPartlyStaged || current.units.contains(where: \.isWholeFile) {
            try await unstageReviewPaths(current.paths, isUnborn: snapshot.isUnborn, in: repositoryURL)
            return await Self.reviewStageEntry(repositoryURL: repositoryURL, paths: current.paths, stage: false)
        }
        try await verifyReviewIndexUnchanged(current, against: snapshot, repositoryURL: repositoryURL)
        let patch = ReviewPatchBuilder.combined(
            acceptedUnits, in: snapshot.files, present: snapshot.acceptedUnitIDs, reverse: true
        )
        try await applyPatch(patch, in: repositoryURL, cached: true, reverse: true)
        return await Self.reviewPatchEntry(
            repositoryURL: repositoryURL, label: "Unaccept \(Self.reviewName(current.path))",
            patch: patch, cached: true, reverse: true
        )
    }

    // MARK: - Reject

    func rejectReviewUnit(
        _ unit: ReviewUnit, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry {
        try ensureReviewWritable(snapshot)
        guard let file = snapshot.file(containing: unit.id) else { throw ReviewError.unknownUnit }
        guard !snapshot.acceptedUnitIDs.contains(unit.id) else { throw ReviewError.unitIsAccepted }
        guard !file.isPartlyStaged else { throw ReviewError.partlyStaged(file.path) }
        if unit.hunkPatch != nil {
            try await verifyReviewUnchanged(file, against: snapshot, repositoryURL: repositoryURL)
            let patch = ReviewPatchBuilder.combined(
                [unit], in: snapshot.files, present: Set(file.units.map(\.id)), reverse: true
            )
            try await applyCheckedWorkingTreePatch(patch, reverse: true, in: repositoryURL)
            return await Self.reviewWorkingTreePatchEntry(
                repositoryURL: repositoryURL, label: "Reject hunk in \(Self.reviewName(file.path))",
                patch: patch
            )
        }
        return try await discardReviewFile(file, in: snapshot, repositoryURL: repositoryURL)
    }

    /// Rejects every unit of the file that is not accepted.
    func rejectReviewFile(
        _ file: ReviewFile, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry {
        try ensureReviewWritable(snapshot)
        guard let current = snapshot.file(at: file.path) else { throw ReviewError.unknownUnit }
        guard !current.isPartlyStaged else { throw ReviewError.partlyStaged(current.path) }
        let pending = current.units.filter { !snapshot.acceptedUnitIDs.contains($0.id) }
        guard !pending.isEmpty else { throw ReviewError.unitIsAccepted }
        if pending.count < current.units.count {
            try await verifyReviewUnchanged(current, against: snapshot, repositoryURL: repositoryURL)
            let patch = ReviewPatchBuilder.combined(
                pending, in: snapshot.files, present: Set(current.units.map(\.id)), reverse: true
            )
            try await applyCheckedWorkingTreePatch(patch, reverse: true, in: repositoryURL)
            return await Self.reviewWorkingTreePatchEntry(
                repositoryURL: repositoryURL, label: "Reject \(Self.reviewName(current.path))", patch: patch
            )
        }
        return try await discardReviewFile(current, in: snapshot, repositoryURL: repositoryURL)
    }

    private func discardReviewFile(
        _ file: ReviewFile, in snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws -> GitUndoEntry {
        if file.units.first?.wholeFileKind == .submodule { throw ReviewError.submoduleReject(file.path) }
        for path in file.paths { try Self.validateReviewPath(path) }
        try await verifyReviewUnchanged(file, against: snapshot, repositoryURL: repositoryURL)

        let paths = file.paths
        let backup = try await MainActor.run {
            try GitFileUndoSnapshotStore().capture(paths: paths, in: repositoryURL)
        }
        let label = "Reject \(Self.reviewName(file.path))"
        let redo: GitUndoOperation
        do {
            switch file.status {
            case .added, .copied:
                try removeReviewWorkingFiles([file.path], in: repositoryURL)
                redo = .removeUntrackedFiles(paths: [file.path])
            case .renamed:
                let oldPath = file.oldPath ?? file.path
                try await checkoutReviewPaths([oldPath], in: repositoryURL)
                try removeReviewWorkingFiles([file.path], in: repositoryURL)
                redo = .sequence([.discardFiles(paths: [oldPath]), .removeUntrackedFiles(paths: [file.path])])
            case .modified, .deleted, .typeChanged:
                try await checkoutReviewPaths([file.path], in: repositoryURL)
                redo = .discardFiles(paths: [file.path])
            }
        } catch {
            // Put the files back first; the backup is only deleted once that worked.
            let restored: Bool = await MainActor.run {
                do {
                    try GitFileUndoSnapshotStore().restore(snapshotID: backup.id, in: repositoryURL)
                    return true
                } catch {
                    return false
                }
            }
            if restored {
                try? await MainActor.run { try GitFileUndoSnapshotStore().delete(snapshotID: backup.id, in: repositoryURL) }
            }
            throw error
        }
        return await MainActor.run {
            GitUndoEntry(
                repositoryURL: repositoryURL, label: label,
                undoOperation: .restoreFileSnapshot(id: backup.id),
                // Redo deletes files Git may not track, so it only runs on what was rejected.
                redoOperation: .sequence([.requireFileSnapshotUnchanged(id: backup.id), redo])
            )
        }
    }

    /// Refuses when the file's content differs from what the review loaded.
    private func verifyReviewUnchanged(
        _ file: ReviewFile, against snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws {
        let current = try await captureTransientWorkingTreeSnapshot(in: repositoryURL)
        guard current.worktreeTreeHash != snapshot.worktreeTreeHash else { return }
        let changes = try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            try await runGitRaw(
                arguments: ["diff-tree", "-r", "--raw", "-z", "--no-renames", "--no-ext-diff",
                            snapshot.worktreeTreeHash, current.worktreeTreeHash, "--"] + file.paths,
                in: repositoryURL, environment: Self.reviewEnvironment
            )
        }
        guard changes.isEmpty else { throw ReviewError.changedSinceReview(file.path) }
    }

    /// Hunk positions assume the index still holds what the review loaded.
    private func verifyReviewIndexUnchanged(
        _ file: ReviewFile, against snapshot: ReviewSnapshot, repositoryURL: URL
    ) async throws {
        let current = try await captureTransientWorkingTreeSnapshot(in: repositoryURL)
        guard current.indexTreeHash != snapshot.indexTreeHash else { return }
        guard let now = current.indexTreeHash, let before = snapshot.indexTreeHash else {
            throw ReviewError.stagedChanged(file.path)
        }
        let changes = try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            try await runGitRaw(
                arguments: ["diff-tree", "-r", "--raw", "-z", "--no-renames", "--no-ext-diff",
                            before, now, "--"] + file.paths,
                in: repositoryURL, environment: Self.reviewEnvironment
            )
        }
        guard changes.isEmpty else { throw ReviewError.stagedChanged(file.path) }
    }

    // MARK: - Git helpers

    private func ensureReviewWritable(_ snapshot: ReviewSnapshot) throws {
        guard !snapshot.scope.isReadOnly else { throw ReviewError.readOnly }
    }

    private func stageReviewPaths(_ paths: [String], in repositoryURL: URL) async throws {
        // Not `git add`: it fails for a path that is in neither the index nor the working tree, such
        // as the old name after `git mv`.
        _ = try await runGit(
            arguments: ["update-index", "--add", "--remove", "--replace", "--"] + paths,
            in: repositoryURL, environment: Self.reviewEnvironment
        )
    }

    private func unstageReviewPaths(_ paths: [String], isUnborn: Bool, in repositoryURL: URL) async throws {
        let arguments = isUnborn
            ? ["rm", "--cached", "-r", "-q", "--ignore-unmatch", "--"] + paths
            : ["reset", "-q", "HEAD", "--"] + paths
        _ = try await runGit(arguments: arguments, in: repositoryURL, environment: Self.reviewEnvironment)
    }

    private func checkoutReviewPaths(_ paths: [String], in repositoryURL: URL) async throws {
        _ = try await runGit(
            arguments: ["checkout", "--"] + paths, in: repositoryURL, environment: Self.reviewEnvironment
        )
    }

    private func removeReviewWorkingFiles(_ paths: [String], in repositoryURL: URL) throws {
        beginDirectWorkingTreeMutation(in: repositoryURL)
        defer { endDirectWorkingTreeMutation(in: repositoryURL) }
        for path in paths {
            try Self.validateReviewPath(path)
            let url = repositoryURL.appendingPathComponent(path)
            var status = stat()
            if lstat(url.path, &status) == 0 {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    nonisolated static func validateReviewPath(_ path: String) throws {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !components.contains(".."), components.first != ".git" else {
            throw ReviewError.unsafePath(path)
        }
    }

    private nonisolated static func reviewName(_ path: String) -> String {
        (path as NSString).lastPathComponent
    }

    private static func reviewPatchEntry(
        repositoryURL: URL, label: String, patch: String, cached: Bool, reverse: Bool
    ) async -> GitUndoEntry {
        await MainActor.run {
            GitUndoEntryFactory.applyPatch(
                repositoryURL: repositoryURL, label: label, patch: patch, cached: cached, reverse: reverse
            )
        }
    }

    private static func reviewWorkingTreePatchEntry(
        repositoryURL: URL, label: String, patch: String
    ) async -> GitUndoEntry {
        await MainActor.run {
            GitUndoEntry(
                repositoryURL: repositoryURL, label: label,
                undoOperation: .checkedWorkingTreePatch(patch: patch, reverse: false),
                redoOperation: .checkedWorkingTreePatch(patch: patch, reverse: true)
            )
        }
    }

    private static func reviewStageEntry(repositoryURL: URL, paths: [String], stage: Bool) async -> GitUndoEntry {
        await MainActor.run {
            stage
                ? GitUndoEntryFactory.stageFiles(repositoryURL: repositoryURL, paths: paths)
                : GitUndoEntryFactory.unstageFiles(repositoryURL: repositoryURL, paths: paths)
        }
    }
}
