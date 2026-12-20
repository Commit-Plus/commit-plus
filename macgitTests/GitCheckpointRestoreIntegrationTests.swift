// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class GitCheckpointRestoreIntegrationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()
    }

    // MARK: - Task 2.1: Full restore, partial restore, index restore, moved HEAD, refusals

    func testFullRestoreRestoresModifiedDeletedCreatedFilesAndIndexWithoutMovingHead() async throws {
        let repoURL = try makeTempRepo()
        let repoPath = repoURL.standardizedFileURL.path

        // Set up initial dirty state: staged file, unstaged edit, untracked file.
        try "staged-v1\n".write(to: repoURL.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "staged.txt"], in: repoURL)
        try "tracked-v1\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "untracked-v1\n".write(to: repoURL.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        let indexTreeBefore = try runGitOutput(["write-tree"], in: repoURL)

        let cpOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: "Good state",
            deduplicate: false
        )
        let checkpoint = try XCTUnwrap(cpOpt)

        // Simulate coding agent making messy changes:
        // - overwrite tracked.txt
        // - delete notes.txt
        // - create nested new file agent/extra.txt
        // - modify and unstage staged.txt
        try "agent broke this\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: repoURL.appendingPathComponent("notes.txt"))
        let nestedDir = repoURL.appendingPathComponent("agent/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        try "extra\n".write(to: nestedDir.appendingPathComponent("extra.txt"), atomically: true, encoding: .utf8)
        try runGit(["reset", "HEAD", "staged.txt"], in: repoURL)
        try "staged-broken\n".write(to: repoURL.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)

        let plan = try await GitStatusService.shared.planCheckpointRestore(
            target: checkpoint,
            scope: .all,
            in: repoURL
        )
        XCTAssertTrue(plan.willRestoreIndex)
        XCTAssertFalse(plan.headMismatchWarning)
        XCTAssertEqual(plan.pathsToDelete, ["agent/sub/extra.txt"])
        XCTAssertEqual(Set(plan.pathsToRestore), Set(["notes.txt", "staged.txt", "tracked.txt"]))

        let auditBefore = await RepositoryActionAuditStore.shared.summaries(repositoryPath: repoPath).count
        let result = try await GitStatusService.shared.restoreCheckpoint(
            target: checkpoint,
            scope: .all,
            in: repoURL
        )
        let auditAfter = await RepositoryActionAuditStore.shared.summaries(repositoryPath: repoPath).count

        // Restore commands (git restore / git read-tree) stay recorded in the action audit.
        XCTAssertGreaterThan(auditAfter, auditBefore)

        // Working tree matches checkpoint exactly.
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "tracked-v1\n")
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("notes.txt"), encoding: .utf8), "untracked-v1\n")
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("staged.txt"), encoding: .utf8), "staged-v1\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: nestedDir.appendingPathComponent("extra.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoURL.appendingPathComponent("agent").path))

        // Index restored and HEAD untouched.
        XCTAssertTrue(result.restoredIndex)
        XCTAssertEqual(try runGitOutput(["write-tree"], in: repoURL), indexTreeBefore)
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), headBefore)
        XCTAssertEqual(result.beforeRestoreCheckpoint.trigger, .beforeRestore)
    }

    func testPartialRestoreChangesOnlySelectedFilesAndLeavesIndexAlone() async throws {
        let repoURL = try makeTempRepo()
        try "a-v1\n".write(to: repoURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b-v1\n".write(to: repoURL.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "c-v1\n".write(to: repoURL.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)

        let cpOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            deduplicate: false
        )
        let checkpoint = try XCTUnwrap(cpOpt)

        try "a-v2\n".write(to: repoURL.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "b-v2\n".write(to: repoURL.appendingPathComponent("b.txt"), atomically: true, encoding: .utf8)
        try "c-v2\n".write(to: repoURL.appendingPathComponent("c.txt"), atomically: true, encoding: .utf8)
        try "d-new\n".write(to: repoURL.appendingPathComponent("d.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "c.txt"], in: repoURL)
        let indexTreeBefore = try runGitOutput(["write-tree"], in: repoURL)

        let result = try await GitStatusService.shared.restoreCheckpoint(
            target: checkpoint,
            scope: .paths(["a.txt", "d.txt"]),
            in: repoURL
        )

        XCTAssertFalse(result.restoredIndex)
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("a.txt"), encoding: .utf8), "a-v1\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoURL.appendingPathComponent("d.txt").path))
        // Unselected files untouched.
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("b.txt"), encoding: .utf8), "b-v2\n")
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("c.txt"), encoding: .utf8), "c-v2\n")
        // Index untouched for partial restore.
        XCTAssertEqual(try runGitOutput(["write-tree"], in: repoURL), indexTreeBefore)
    }

    func testMovedHeadRestoresWorkingTreeOnlyAndLeavesIndexAndHeadUnchanged() async throws {
        let repoURL = try makeTempRepo()
        try "v1\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let cpOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            deduplicate: false
        )
        let checkpoint = try XCTUnwrap(cpOpt)

        // Advance HEAD with a new commit, plus stage another change.
        try "v2-committed\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)
        try runGit(["commit", "-m", "second commit"], in: repoURL)
        let movedHead = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)

        try "staged-after-move\n".write(to: repoURL.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "other.txt"], in: repoURL)
        let indexTreeBefore = try runGitOutput(["write-tree"], in: repoURL)

        let plan = try await GitStatusService.shared.planCheckpointRestore(
            target: checkpoint,
            scope: .all,
            in: repoURL
        )
        XCTAssertTrue(plan.headMismatchWarning)
        XCTAssertFalse(plan.willRestoreIndex)

        let result = try await GitStatusService.shared.restoreCheckpoint(
            target: checkpoint,
            scope: .all,
            in: repoURL
        )
        XCTAssertFalse(result.restoredIndex)
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), movedHead)
        XCTAssertEqual(try runGitOutput(["write-tree"], in: repoURL), indexTreeBefore)
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "v1\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoURL.appendingPathComponent("other.txt").path))
    }

    func testRestoreRefusedDuringMergeAndRebase() async throws {
        // Merge conflict case.
        let mergeRepo = try makeTempRepo()
        let mergeCPOpt = try await GitStatusService.shared.captureCheckpoint(in: mergeRepo, trigger: .manual, deduplicate: false)
        let mergeCP = try XCTUnwrap(mergeCPOpt)
        try runGit(["checkout", "-b", "side"], in: mergeRepo)
        try "side change\n".write(to: mergeRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "side"], in: mergeRepo)
        try runGit(["checkout", "main"], in: mergeRepo)
        try "main change\n".write(to: mergeRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "main"], in: mergeRepo)
        _ = try? runGitOutput(["merge", "side"], in: mergeRepo) // Leaves merge conflict in progress.

        do {
            _ = try await GitStatusService.shared.restoreCheckpoint(target: mergeCP, scope: .all, in: mergeRepo)
            XCTFail("Expected restore to be refused during merge")
        } catch {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("merge"))
        }

        // Rebase conflict case.
        let rebaseRepo = try makeTempRepo()
        let rebaseCPOpt = try await GitStatusService.shared.captureCheckpoint(in: rebaseRepo, trigger: .manual, deduplicate: false)
        let rebaseCP = try XCTUnwrap(rebaseCPOpt)
        try runGit(["checkout", "-b", "topic"], in: rebaseRepo)
        try "topic change\n".write(to: rebaseRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "topic"], in: rebaseRepo)
        try runGit(["checkout", "main"], in: rebaseRepo)
        try "main change\n".write(to: rebaseRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "main"], in: rebaseRepo)
        try runGit(["checkout", "topic"], in: rebaseRepo)
        _ = try? runGitOutput(["rebase", "main"], in: rebaseRepo) // Leaves rebase conflict in progress.

        do {
            _ = try await GitStatusService.shared.restoreCheckpoint(target: rebaseCP, scope: .all, in: rebaseRepo)
            XCTFail("Expected restore to be refused during rebase")
        } catch {
            XCTAssertTrue(error.localizedDescription.lowercased().contains("rebase"))
        }
    }

    // MARK: - Task 2.2: Undo and Redo via GitUndoExecutor & protection registry

    @MainActor
    func testUndoAndRedoCheckpointRestoreAndRegistryProtection() async throws {
        let repoURL = try makeTempRepo()
        try "checkpoint-state\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let cpOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: "CP1",
            deduplicate: false
        )
        let checkpoint = try XCTUnwrap(cpOpt)

        try "before-restore-state\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "pre-restore-only\n".write(to: repoURL.appendingPathComponent("temp.txt"), atomically: true, encoding: .utf8)

        let result = try await GitStatusService.shared.restoreCheckpoint(
            target: checkpoint,
            scope: .all,
            in: repoURL
        )
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "checkpoint-state\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoURL.appendingPathComponent("temp.txt").path))

        let undoManager = GitUndoManager()
        let entry = GitUndoEntryFactory.restoreCheckpoint(repositoryURL: repoURL, result: result)
        undoManager.register(entry)

        // Both before-restore and target refs are protected from pruning while in the undo stack.
        let protected = GitUndoCheckpointRegistry.shared.protectedRefs(for: repoURL)
        XCTAssertTrue(protected.contains(result.beforeRestoreCheckpoint.ref))
        XCTAssertTrue(protected.contains(checkpoint.ref))

        // Aggressive pruning with maxAutoCheckpoints = 0 must NOT delete the protected before-restore checkpoint.
        let pruned = try await GitStatusService.shared.pruneCheckpoints(
            in: repoURL,
            policy: WorkingTreeCheckpointRetentionPolicy(maxAutoCheckpoints: 0, maxAge: 0),
            now: Date().addingTimeInterval(3600)
        )
        XCTAssertFalse(pruned.contains(result.beforeRestoreCheckpoint.ref))

        // Execute undo -> returns to pre-restore state.
        let executor = GitUndoExecutor()
        let poppedUndo = try XCTUnwrap(undoManager.popForUndo())
        try await executor.execute(poppedUndo.undoOperation, in: repoURL)
        undoManager.completeUndo(poppedUndo)

        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "before-restore-state\n")
        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("temp.txt"), encoding: .utf8), "pre-restore-only\n")

        // Execute redo -> reapplies checkpoint target state.
        let poppedRedo = try XCTUnwrap(undoManager.popForRedo())
        try await executor.execute(poppedRedo.redoOperation, in: repoURL)
        undoManager.completeRedo(poppedRedo)

        XCTAssertEqual(try String(contentsOf: repoURL.appendingPathComponent("tracked.txt"), encoding: .utf8), "checkpoint-state\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repoURL.appendingPathComponent("temp.txt").path))

        // Clearing undo manager unregisters protection.
        undoManager.removeAll()
        let protectedAfterClear = GitUndoCheckpointRegistry.shared.protectedRefs(for: repoURL)
        XCTAssertFalse(protectedAfterClear.contains(result.beforeRestoreCheckpoint.ref))
        XCTAssertFalse(protectedAfterClear.contains(checkpoint.ref))
    }

    // MARK: - Helpers

    // MARK: - Review fixes

    func testPartialRestoreTreatsPathsLiterally() async throws {
        let repoURL = try makeTempRepo()
        let pattern = repoURL.appendingPathComponent("f[1].txt")
        let lookalike = repoURL.appendingPathComponent("f1.txt")
        try "pattern-v1\n".write(to: pattern, atomically: true, encoding: .utf8)
        try "lookalike-v1\n".write(to: lookalike, atomically: true, encoding: .utf8)
        let captured = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL, trigger: .manual, label: nil, deduplicate: false
        )
        let checkpoint = try XCTUnwrap(captured)

        try "pattern-v2\n".write(to: pattern, atomically: true, encoding: .utf8)
        try "lookalike-v2\n".write(to: lookalike, atomically: true, encoding: .utf8)

        _ = try await GitStatusService.shared.restoreCheckpoint(
            target: checkpoint,
            scope: .paths(["f[1].txt"]),
            in: repoURL
        )
        XCTAssertEqual(try String(contentsOf: pattern, encoding: .utf8), "pattern-v1\n")
        XCTAssertEqual(try String(contentsOf: lookalike, encoding: .utf8), "lookalike-v2\n")
    }

    @MainActor
    func testUndoRestoreIsRefusedAfterLaterEditsAndKeepsThem() async throws {
        let repoURL = try makeTempRepo()
        let tracked = repoURL.appendingPathComponent("tracked.txt")
        try "checkpoint-state\n".write(to: tracked, atomically: true, encoding: .utf8)
        let captured = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL, trigger: .manual, label: nil, deduplicate: false
        )
        let checkpoint = try XCTUnwrap(captured)
        try "before-restore\n".write(to: tracked, atomically: true, encoding: .utf8)

        let result = try await GitStatusService.shared.restoreCheckpoint(target: checkpoint, scope: .all, in: repoURL)
        let entry = GitUndoEntryFactory.restoreCheckpoint(repositoryURL: repoURL, result: result)

        // An agent edits the restored file afterwards.
        try "agent-edit\n".write(to: tracked, atomically: true, encoding: .utf8)
        let countBefore = try await GitStatusService.shared.listCheckpoints(in: repoURL).count

        do {
            try await GitUndoExecutor().execute(entry.undoOperation, in: repoURL)
            XCTFail("Undo should be refused when the working tree changed after the restore")
        } catch {}

        XCTAssertEqual(try String(contentsOf: tracked, encoding: .utf8), "agent-edit\n")
        let countAfter = try await GitStatusService.shared.listCheckpoints(in: repoURL).count
        XCTAssertEqual(countAfter, countBefore, "A refused undo must not leave a before-restore checkpoint behind")
    }

    func testFullRestoreSkipsIndexWhenItAlreadyMatches() async throws {
        let repoURL = try makeTempRepo()
        let captured = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL, trigger: .manual, label: nil, deduplicate: false
        )
        let checkpoint = try XCTUnwrap(captured)
        let fileURL = repoURL.appendingPathComponent("untracked-new.txt")
        try "new\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let plan = try await GitStatusService.shared.planCheckpointRestore(target: checkpoint, scope: .all, in: repoURL)
        XCTAssertFalse(plan.willRestoreIndex)
        XCTAssertEqual(plan.pathsToDelete, ["untracked-new.txt"])

        let result = try await GitStatusService.shared.restoreCheckpoint(target: checkpoint, scope: .all, in: repoURL)
        XCTAssertFalse(result.restoredIndex)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path))
    }

    private func makeTempRepo() throws -> URL {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-checkpoint-restore-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(repoURL)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: repoURL)
        try runGit(["config", "user.name", "Mac Git Tests"], in: repoURL)
        try runGit(["config", "user.email", "tests@example.com"], in: repoURL)
        try "base\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)
        try runGit(["commit", "-m", "initial"], in: repoURL)
        return repoURL
    }

    private func runGit(_ arguments: [String], in repositoryURL: URL) throws {
        _ = try runGitOutput(arguments, in: repositoryURL)
    }

    private func runGitOutput(_ arguments: [String], in repositoryURL: URL) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = repositoryURL
        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = stderr
        try task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let output = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "git failed"
            throw GitError.commandFailed(output)
        }
        return (String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
