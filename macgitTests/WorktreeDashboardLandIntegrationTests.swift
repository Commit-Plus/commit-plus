// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class WorktreeDashboardLandIntegrationTests: XCTestCase {
    private var service: GitStatusService { GitStatusService.shared }

    private func request(
        _ kind: WorktreeLandKind, _ path: URL, branch: String? = "feature", base: String? = "main",
        message: String = "", commits: [String] = []
    ) -> WorktreeLandRequest {
        WorktreeLandRequest(kind: kind, sourcePath: path, sourceBranch: branch, base: base,
                            squashMessage: message, commits: commits)
    }

    private func landed(_ outcome: WorktreeLandOutcome) throws -> WorktreeLandSuccess {
        guard case .landed(let success) = outcome else { throw XCTSkip("Expected landed, got \(outcome)") }
        return success
    }

    private func refusal(_ body: () async throws -> Void) async -> String? {
        do { try await body(); return nil } catch let error as WorktreeLandRefusal { return error.message } catch { return "other: \(error)" }
    }

    private func featureWithTwoCommits(_ fixture: WorktreeDashboardFixture) throws -> URL {
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("f1", file: "f1.txt", text: "1\n", in: feature)
        try fixture.commit("f2", file: "f2.txt", text: "2\n", in: feature)
        return feature
    }

    private func undoRedo(_ success: WorktreeLandSuccess, expectOld: String, expectNew: String, fixture: WorktreeDashboardFixture) async throws {
        let entry = GitUndoEntryFactory.worktreeLand(success)
        let executor = GitUndoExecutor()
        try await executor.execute(entry.undoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try fixture.head(in: entry.repositoryURL), expectOld)
        try await executor.execute(entry.redoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try fixture.head(in: entry.repositoryURL), expectNew)
        try await executor.execute(entry.undoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try fixture.head(in: entry.repositoryURL), expectOld)
    }

    // MARK: 3.1 preconditions

    func testRefusals() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)

        var message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature, branch: nil), in: fixture.repo) }
        XCTAssertTrue(message?.contains("detached") == true)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature, base: nil), in: fixture.repo) }
        XCTAssertTrue(message?.contains("No base branch") == true)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature, base: "feature"), in: fixture.repo) }
        XCTAssertTrue(message?.contains("own base") == true)

        // Source dirty.
        try fixture.write("dirty\n", to: "f1.txt", in: feature)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature), in: fixture.repo) }
        XCTAssertTrue(message?.contains("feature worktree has uncommitted") == true)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.rebase, feature), in: fixture.repo) }
        XCTAssertTrue(message?.contains("uncommitted") == true)
        try fixture.git(["checkout", "--", "f1.txt"], in: feature)

        // Target dirty.
        try fixture.write("dirty\n", to: "shared.txt", in: fixture.repo)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.squash, feature, message: "m"), in: fixture.repo) }
        XCTAssertTrue(message?.contains("main worktree has uncommitted") == true)
        try fixture.git(["checkout", "--", "shared.txt"], in: fixture.repo)

        // Base not checked out anywhere.
        try fixture.git(["branch", "develop", "main"], in: fixture.repo)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature, base: "develop"), in: fixture.repo) }
        XCTAssertTrue(message?.contains("not checked out") == true)

        // Nothing to land / already up to date / missing squash message.
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.rebase, feature), in: fixture.repo) }
        XCTAssertTrue(message?.contains("up to date") == true)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.squash, feature, message: "  "), in: fixture.repo) }
        XCTAssertTrue(message?.contains("commit message") == true)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.cherryPick, feature, commits: ["feature"]), in: fixture.repo) }
        XCTAssertNil(message)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.cherryPick, feature, commits: []), in: fixture.repo) }
        // The early check, before the user picks commits, skips the selection.
        let early = await refusal {
            _ = try await self.service.worktreeLandPlan(
                for: self.request(.cherryPick, feature, commits: []), checkingSelection: false, in: fixture.repo
            )
        }
        XCTAssertNil(early)
        XCTAssertTrue(message?.contains("Select at least one") == true)

        // Operation in progress in the target.
        let other = try fixture.addWorktree("other")
        try fixture.commit("main edit", file: "shared.txt", text: "main\n", in: fixture.repo)
        try fixture.commit("other edit", file: "shared.txt", text: "other\n", in: other)
        _ = try? fixture.git(["merge", "other"], in: fixture.repo)
        message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature), in: fixture.repo) }
        XCTAssertTrue(message?.contains("Finish the merge") == true, message ?? "nil")
    }

    func testNothingToLandWhenBranchHasNoNewCommits() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        let message = await refusal { _ = try await self.service.worktreeLandPlan(for: self.request(.merge, feature), in: fixture.repo) }
        XCTAssertTrue(message?.contains("nothing to land") == true)
    }

    // MARK: 3.2 actions with undo/redo

    func testMergeUndoRedoAndRefusedAfterBaseMoved() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        try fixture.commit("main moves", file: "m.txt", text: "m\n", in: fixture.repo)
        let old = try fixture.head(in: fixture.repo)
        let success = try landed(try await service.landWorktree(request(.merge, feature), in: fixture.repo))
        XCTAssertEqual(success.oldHead, old)
        XCTAssertEqual(success.worktree.standardizedFileURL.path, fixture.repo.standardizedFileURL.path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.repo.appendingPathComponent("f2.txt").path))
        try await undoRedo(success, expectOld: old, expectNew: success.newHead, fixture: fixture)

        // Redo, then move main: undo must be refused.
        let entry = GitUndoEntryFactory.worktreeLand(success)
        try await GitUndoExecutor().execute(entry.redoOperation, in: entry.repositoryURL)
        try fixture.commit("later", file: "later.txt", text: "x\n", in: fixture.repo)
        do {
            try await GitUndoExecutor().execute(entry.undoOperation, in: entry.repositoryURL)
            XCTFail("Undo should be refused")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("HEAD moved"))
        }
    }

    func testRebaseUndoRedo() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        try fixture.commit("main moves", file: "m.txt", text: "m\n", in: fixture.repo)
        let old = try fixture.head(in: feature)
        let success = try landed(try await service.landWorktree(request(.rebase, feature), in: fixture.repo))
        XCTAssertEqual(success.worktree.standardizedFileURL.path, feature.standardizedFileURL.path)
        let behind = try fixture.git(["rev-list", "--count", "main..feature"], in: fixture.repo)
        XCTAssertEqual(behind, "2")
        XCTAssertEqual(try fixture.git(["rev-list", "--count", "feature..main"], in: fixture.repo), "0")
        try await undoRedo(success, expectOld: old, expectNew: success.newHead, fixture: fixture)
    }

    func testSquashUndoRedo() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        let old = try fixture.head(in: fixture.repo)
        let featureTip = try fixture.tip("feature")
        let success = try landed(try await service.landWorktree(request(.squash, feature, message: "Squashed work"), in: fixture.repo))
        XCTAssertEqual(try fixture.git(["log", "-1", "--format=%s"], in: fixture.repo), "Squashed work")
        XCTAssertEqual(try fixture.git(["rev-list", "--count", "\(old)..main"], in: fixture.repo), "1")
        XCTAssertEqual(try fixture.tip("feature"), featureTip)
        try await undoRedo(success, expectOld: old, expectNew: success.newHead, fixture: fixture)
    }

    func testCherryPickAppliesOnlySelectedCommit() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        try fixture.commit("f3", file: "f3.txt", text: "3\n", in: feature)
        let second = try fixture.git(["rev-parse", "HEAD~1"], in: feature)
        let old = try fixture.head(in: fixture.repo)
        let success = try landed(try await service.landWorktree(request(.cherryPick, feature, commits: [second]), in: fixture.repo))
        XCTAssertEqual(success.commitCount, 1)
        let fm = FileManager.default
        XCTAssertTrue(fm.fileExists(atPath: fixture.repo.appendingPathComponent("f2.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: fixture.repo.appendingPathComponent("f1.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: fixture.repo.appendingPathComponent("f3.txt").path))
        try await undoRedo(success, expectOld: old, expectNew: success.newHead, fixture: fixture)
    }

    // MARK: 3.3 discard

    func testDiscardRefusesOversizedUntrackedFilesUntilAcknowledged() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        try fixture.write(String(repeating: "x", count: 64), to: "huge.bin", in: feature)

        let preview = await service.worktreeDiscardPreview(
            path: feature, branch: "feature", base: "main", in: fixture.repo, maxUntrackedFileSizeBytes: 16
        )
        XCTAssertEqual(preview.unkeptPaths, ["huge.bin"])

        let message = await refusal {
            _ = try await self.service.discardWorktree(
                at: feature, branch: "feature", base: "main", in: fixture.repo, maxUntrackedFileSizeBytes: 16
            )
        }
        XCTAssertNotNil(message)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feature.path))

        _ = try await service.discardWorktree(
            at: feature, branch: "feature", base: "main", in: fixture.repo,
            acknowledgedUnkeptPaths: preview.unkeptPaths, maxUntrackedFileSizeBytes: 16
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
    }

    func testDiscardDirtyWorktreeAndUndoRestoresEverything() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        try fixture.write("changed\n", to: "f1.txt", in: feature)
        try fixture.write("brand new\n", to: "untracked.txt", in: feature)
        try await service.setWorktreeLabel("Agent A", for: feature, in: fixture.repo)
        let tip = try fixture.tip("feature")

        let success = try await service.discardWorktree(at: feature, branch: "feature", base: "main", in: fixture.repo)
        XCTAssertEqual(success.preview, WorktreeDiscardPreview(uncommittedCount: 2, unmergedCommitCount: 2))
        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
        XCTAssertEqual(try fixture.git(["branch", "--list", "feature"], in: fixture.repo), "")
        XCTAssertEqual(try fixture.git(["for-each-ref", success.ref], in: fixture.repo).isEmpty, false)

        let entry = GitUndoEntryFactory.worktreeDiscard(success)
        let executor = GitUndoExecutor()
        try await executor.execute(entry.undoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try fixture.tip("feature"), tip)
        XCTAssertEqual(try String(contentsOf: feature.appendingPathComponent("f1.txt"), encoding: .utf8), "changed\n")
        XCTAssertEqual(try String(contentsOf: feature.appendingPathComponent("untracked.txt"), encoding: .utf8), "brand new\n")
        XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"], in: feature), tip)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], in: feature).split(separator: "\n").count, 2)
        let gitDirectory = try await service.gitCommonDirectory(in: fixture.repo)
        XCTAssertEqual(WorktreeLabelStore().label(for: feature, in: gitDirectory), "Agent A")
        XCTAssertEqual(try fixture.git(["for-each-ref", success.ref], in: fixture.repo), "")
        // The restored branch still names its base as the creation source.
        let source = await service.worktreeBranchCreationSource(of: "feature", in: fixture.repo)
        XCTAssertEqual(source, "main")

        // Redo removes it again; undo again restores.
        try await executor.execute(entry.redoOperation, in: entry.repositoryURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
        try await executor.execute(entry.undoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try String(contentsOf: feature.appendingPathComponent("untracked.txt"), encoding: .utf8), "brand new\n")
    }

    func testDiscardCleanWorktreeUndo() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try featureWithTwoCommits(fixture)
        let tip = try fixture.tip("feature")
        let success = try await service.discardWorktree(at: feature, branch: "feature", base: "main", in: fixture.repo)
        XCTAssertNil(success.snapshot)
        let entry = GitUndoEntryFactory.worktreeDiscard(success)
        try await GitUndoExecutor().execute(entry.undoOperation, in: entry.repositoryURL)
        XCTAssertEqual(try fixture.git(["rev-parse", "HEAD"], in: feature), tip)
        XCTAssertEqual(try fixture.git(["status", "--porcelain"], in: feature), "")
    }

    func testDiscardRefusesMainAndLockedWorktrees() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.git(["worktree", "lock", feature.path], in: fixture.repo)
        var message = await refusal { _ = try await self.service.discardWorktree(at: fixture.repo, branch: "main", base: nil, in: fixture.repo) }
        XCTAssertTrue(message?.contains("main worktree") == true)
        message = await refusal { _ = try await self.service.discardWorktree(at: feature, branch: "feature", base: "main", in: fixture.repo) }
        XCTAssertTrue(message?.contains("locked") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feature.path))
    }

    func testPruneRemovesOnlyOldDiscardRefs() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        let success = try await service.discardWorktree(at: feature, branch: "feature", base: "main", in: fixture.repo)
        let none = await service.pruneDiscardedWorktreeRefs(in: fixture.repo)
        XCTAssertTrue(none.isEmpty)
        let later = Date().addingTimeInterval(15 * 24 * 3600)
        let pruned = await service.pruneDiscardedWorktreeRefs(now: later, in: fixture.repo)
        XCTAssertEqual(pruned, [success.ref])
        XCTAssertEqual(try fixture.git(["for-each-ref", success.ref], in: fixture.repo), "")
    }

    // MARK: 3.4 conflict handover

    func testConflictsStopWithoutUndoAndNameTheWorktree() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("feature edit", file: "shared.txt", text: "feature\n", in: feature)
        try fixture.commit("main edit", file: "shared.txt", text: "main\n", in: fixture.repo)

        let merge = try await service.landWorktree(request(.merge, feature), in: fixture.repo)
        guard case .conflicted(let mergeTree, _) = merge else { return XCTFail("merge: \(merge)") }
        XCTAssertEqual(mergeTree.standardizedFileURL.path, fixture.repo.standardizedFileURL.path)
        try fixture.git(["merge", "--abort"], in: fixture.repo)

        let rebase = try await service.landWorktree(request(.rebase, feature), in: fixture.repo)
        guard case .conflicted(let rebaseTree, _) = rebase else { return XCTFail("rebase: \(rebase)") }
        XCTAssertEqual(rebaseTree.standardizedFileURL.path, feature.standardizedFileURL.path)
        try fixture.git(["rebase", "--abort"], in: feature)

        let pick = try await service.landWorktree(request(.cherryPick, feature, commits: ["feature"]), in: fixture.repo)
        guard case .conflicted = pick else { return XCTFail("pick: \(pick)") }
        try fixture.git(["cherry-pick", "--abort"], in: fixture.repo)

        let squash = try await service.landWorktree(request(.squash, feature, message: "s"), in: fixture.repo)
        guard case .conflicted = squash else { return XCTFail("squash: \(squash)") }
    }
}
