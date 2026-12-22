// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class WorktreeDashboardIntegrationTests: XCTestCase {
    private var service: GitStatusService { GitStatusService.shared }

    private func commonDirectory(_ fixture: WorktreeDashboardFixture) async throws -> URL {
        try await service.gitCommonDirectory(in: fixture.repo)
    }

    // MARK: - 2.1 Base branch

    func testBaseIsBranchTheWorktreeWasCreatedFrom() async throws {
        let fixture = try WorktreeDashboardFixture()
        try fixture.addWorktree("feature")
        let resolution = await service.resolveWorktreeBase(
            for: "feature", gitCommonDirectory: try await commonDirectory(fixture), in: fixture.repo
        )
        XCTAssertEqual(resolution, WorktreeBaseResolution(branch: "main", source: .createdFrom))
    }

    func testStackedBranchUsesItsParentBranchAsBase() async throws {
        let fixture = try WorktreeDashboardFixture()
        try fixture.addWorktree("stack-a")
        try fixture.addWorktree("stack-b", from: "stack-a")
        let resolution = await service.resolveWorktreeBase(
            for: "stack-b", gitCommonDirectory: try await commonDirectory(fixture), in: fixture.repo
        )
        XCTAssertEqual(resolution, WorktreeBaseResolution(branch: "stack-a", source: .createdFrom))
    }

    func testExpiredReflogFallsBackToRepositoryDefaultBranch() async throws {
        let fixture = try WorktreeDashboardFixture()
        try fixture.addWorktree("stack-a")
        try fixture.addWorktree("stack-b", from: "stack-a")
        try fixture.git(["reflog", "expire", "--expire=now", "--all"], in: fixture.repo)
        let resolution = await service.resolveWorktreeBase(
            for: "stack-b", gitCommonDirectory: try await commonDirectory(fixture), in: fixture.repo
        )
        XCTAssertEqual(resolution, WorktreeBaseResolution(branch: "main", source: .repositoryDefault))
    }

    func testBaseOverridePersistsAcrossStoreInstances() async throws {
        let fixture = try WorktreeDashboardFixture()
        try fixture.addWorktree("feature")
        try fixture.git(["branch", "develop", "main"], in: fixture.repo)
        try await service.setWorktreeBaseOverride("develop", for: "feature", in: fixture.repo)

        let directory = try await commonDirectory(fixture)
        XCTAssertEqual(WorktreeBaseStore().base(for: "feature", in: directory), "develop")
        let resolution = await service.resolveWorktreeBase(for: "feature", gitCommonDirectory: directory, in: fixture.repo)
        XCTAssertEqual(resolution, WorktreeBaseResolution(branch: "develop", source: .override))

        try await service.setWorktreeBaseOverride(nil, for: "feature", in: fixture.repo)
        XCTAssertNil(WorktreeBaseStore().base(for: "feature", in: directory))
    }

    func testOverrideNamingAMissingBranchIsIgnored() async throws {
        let fixture = try WorktreeDashboardFixture()
        try fixture.addWorktree("feature")
        try await service.setWorktreeBaseOverride("gone", for: "feature", in: fixture.repo)
        let resolution = await service.resolveWorktreeBase(
            for: "feature", gitCommonDirectory: try await commonDirectory(fixture), in: fixture.repo
        )
        XCTAssertEqual(resolution.branch, "main")
        XCTAssertNotEqual(resolution.source, .override)
    }

    // MARK: - 2.2 Stats

    func testStatsCountCommitsUncommittedFilesAndLines() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        for index in 1...3 {
            try fixture.commit("c\(index)", file: "f\(index).txt", text: "a\nb\n", in: feature)
        }
        try fixture.commit("main moves", file: "main-only.txt", text: "m\n", in: fixture.repo)
        // Two modified tracked files and one untracked file with 2 lines.
        try fixture.write("one\ntwo changed\nthree\n", to: "lines.txt", in: feature)
        try fixture.write("a\nb\nc\n", to: "f1.txt", in: feature)
        try fixture.write("x\ny\n", to: "fresh.txt", in: feature)

        let maybeStats = await service.worktreeDashboardStats(at: feature, base: "main", in: fixture.repo)
        let stats = try XCTUnwrap(maybeStats)
        XCTAssertEqual(stats.ahead, 3)
        XCTAssertEqual(stats.behind, 1)
        XCTAssertEqual(stats.uncommittedCount, 3)
        // 3 commits x 2 lines, +1 (f1 gains a line), +1 added/-1 removed (lines.txt), +2 untracked.
        XCTAssertEqual(stats.addedLines, 6 + 1 + 1 + 2)
        XCTAssertEqual(stats.removedLines, 1)
        XCTAssertEqual(stats.changedPaths, ["f1.txt", "f2.txt", "f3.txt", "lines.txt", "fresh.txt"])
        XCTAssertNotNil(stats.lastModified)
        XCTAssertNotNil(stats.mergeBase)
    }

    func testRowsCoverMissingLockedAndDetachedWorktrees() async throws {
        let fixture = try WorktreeDashboardFixture()
        let healthy = try fixture.addWorktree("healthy")
        let locked = try fixture.addWorktree("locked-one")
        let gone = try fixture.addWorktree("gone")
        let detached = fixture.root.appendingPathComponent("detached", isDirectory: true)
        try fixture.git(["worktree", "add", "--detach", detached.path, "main"], in: fixture.repo)
        try fixture.git(["worktree", "lock", locked.path], in: fixture.repo)
        try FileManager.default.removeItem(at: gone)

        let store = RepositoryActionAuditStore(
            url: fixture.root.appendingPathComponent("audit.sqlite"), postsNotifications: false
        )
        let rows = await service.worktreeDashboardRows(in: fixture.repo, auditStore: store)
        func row(_ url: URL) -> WorktreeDashboardRow? {
            rows.first { WorktreeLabelStore.key(for: $0.path) == WorktreeLabelStore.key(for: url) }
        }

        XCTAssertEqual(rows.count, 5)
        XCTAssertTrue(try XCTUnwrap(row(fixture.repo)).isMain)
        XCTAssertEqual(try XCTUnwrap(row(healthy)).state, .normal)
        XCTAssertNotNil(try XCTUnwrap(row(healthy)).stats)
        XCTAssertEqual(try XCTUnwrap(row(locked)).state, .locked)
        XCTAssertEqual(try XCTUnwrap(row(detached)).state, .detached)
        XCTAssertNil(try XCTUnwrap(row(detached)).branch)
        let missing = try XCTUnwrap(row(gone))
        XCTAssertTrue([.missing, .prunable].contains(missing.state))
        XCTAssertNil(missing.stats)
    }

    func testRowsCanBeLimitedToOneWorktree() async throws {
        let fixture = try WorktreeDashboardFixture()
        let one = try fixture.addWorktree("one")
        try fixture.addWorktree("two")
        let store = RepositoryActionAuditStore(
            url: fixture.root.appendingPathComponent("audit.sqlite"), postsNotifications: false
        )
        let rows = await service.worktreeDashboardRows(
            in: fixture.repo, onlyPaths: [WorktreeLabelStore.key(for: one)], auditStore: store
        )
        XCTAssertEqual(rows.map(\.branch), ["one"])
    }

    // MARK: - 2.3 Overlap

    func testOverlapNamesEveryWorktreeChangingAFile() {
        let a = URL(fileURLWithPath: "/tmp/a"), b = URL(fileURLWithPath: "/tmp/b"), c = URL(fileURLWithPath: "/tmp/c")
        let two = WorktreeOverlapDetector.overlaps(in: [(a, ["x.swift", "a-only"]), (b, ["x.swift", "b-only"])])
        XCTAssertEqual(two, [WorktreeOverlap(path: "x.swift", worktrees: [a, b])])

        let three = WorktreeOverlapDetector.overlaps(in: [
            (a, ["shared", "ab"]), (b, ["shared", "ab", "bc"]), (c, ["shared", "bc"])
        ])
        XCTAssertEqual(three.map(\.path), ["ab", "bc", "shared"])
        XCTAssertEqual(three.first { $0.path == "shared" }?.worktrees, [a, b, c])
        XCTAssertEqual(three.first { $0.path == "ab" }?.worktrees, [a, b])
        XCTAssertTrue(WorktreeOverlapDetector.overlaps(in: [(a, ["1"]), (b, ["2"])]).isEmpty)
    }

    // MARK: - 2.4 Conflict preview

    private func snapshotOfRepository(_ fixture: WorktreeDashboardFixture, _ directories: [URL]) throws -> [String: String] {
        var state: [String: String] = [:]
        for directory in directories {
            state["status:\(directory.lastPathComponent)"] = try fixture.git(["status", "--porcelain=v1"], in: directory)
            state["index:\(directory.lastPathComponent)"] = try fixture.git(["ls-files", "--stage"], in: directory)
        }
        state["refs"] = try fixture.git(["for-each-ref"], in: fixture.repo)
        return state
    }

    func testConflictPreviewListsConflictsWithoutChangingAnything() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        let b = try fixture.addWorktree("b")
        try fixture.commit("a edits", file: "shared.txt", text: "from a\n", in: a)
        // B's conflicting edit is uncommitted.
        try fixture.write("from b\n", to: "shared.txt", in: b)
        try fixture.write("untracked\n", to: "scratch.txt", in: b)

        let before = try snapshotOfRepository(fixture, [fixture.repo, a, b])
        let preview = await service.previewWorktreeConflicts(left: .worktree(a), right: .worktree(b), in: fixture.repo)
        let after = try snapshotOfRepository(fixture, [fixture.repo, a, b])

        XCTAssertEqual(preview, .conflicts(["shared.txt"]))
        XCTAssertEqual(before, after)
        XCTAssertEqual(try String(contentsOf: b.appendingPathComponent("shared.txt"), encoding: .utf8), "from b\n")
    }

    func testConflictPreviewReportsCleanForNonOverlappingChanges() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        let b = try fixture.addWorktree("b")
        try fixture.commit("a edits", file: "shared.txt", text: "from a\n", in: a)
        try fixture.write("one\ntwo\nthree\nfour\n", to: "lines.txt", in: b)

        let preview = await service.previewWorktreeConflicts(left: .worktree(a), right: .worktree(b), in: fixture.repo)
        XCTAssertEqual(preview, .clean)
    }

    func testConflictPreviewAgainstBaseBranch() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        try fixture.commit("main edits", file: "shared.txt", text: "from main\n", in: fixture.repo)
        try fixture.write("from a\n", to: "shared.txt", in: a)
        let preview = await service.previewWorktreeConflicts(left: .worktree(a), right: .revision("main"), in: fixture.repo)
        XCTAssertEqual(preview, .conflicts(["shared.txt"]))
    }

    func testUnsupportedGitMapsToUnavailable() {
        let preview = GitStatusService.conflictPreview(
            fromMergeTreeFailure: "error: unknown option `write-tree'\nusage: git merge-tree [<options>]"
        )
        guard case .unavailable(let message) = preview else { return XCTFail("Expected unavailable, got \(preview)") }
        XCTAssertEqual(message, "Conflict preview needs Git 2.38 or later.")
        XCTAssertEqual(GitStatusService.conflictPreview(fromMergeTreeFailure: ""), .unavailable("Conflict preview is unavailable."))
        let tree = String(repeating: "a", count: 40)
        XCTAssertEqual(
            GitStatusService.conflictPreview(fromMergeTreeFailure: "\(tree)\0b.txt\0a.txt\0"),
            .conflicts(["a.txt", "b.txt"])
        )
    }

    // MARK: - 2.5 Combined diff

    func testCombinedDiffIncludesCommittedUncommittedAndUntrackedFiles() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("committed", file: "committed.txt", text: "c\n", in: feature)
        try fixture.write("one\nchanged\nthree\n", to: "lines.txt", in: feature)
        try fixture.write("new\n", to: "untracked.txt", in: feature)

        let diff = try await service.worktreeCombinedDiff(at: feature, base: "main", in: fixture.repo)
        XCTAssertEqual(Set(diff.files.map(\.path)), ["committed.txt", "lines.txt", "untracked.txt"])
        let untracked = try XCTUnwrap(diff.files.first { $0.path == "untracked.txt" })
        XCTAssertEqual(untracked.status, .added)
        let patch = try await service.comparisonPatch(file: untracked, snapshot: diff.snapshot, mode: .tips, in: feature)
        XCTAssertFalse(patch.hunks.isEmpty)
    }

    // MARK: - 2.6 Agent column

    func testAgentSessionFromCheckpointAndAuditRecordWithNewestWinning() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        let store = RepositoryActionAuditStore(
            url: fixture.root.appendingPathComponent("audit.sqlite"), postsNotifications: false
        )
        let none = await service.worktreeAgentSession(at: feature, auditStore: store)
        XCTAssertNil(none)

        let capturedAt = Date().addingTimeInterval(-600)
        _ = try await service.captureCheckpoint(
            in: feature, trigger: .agent, sessionLabel: "Claude Code", deduplicate: false, capturedAt: capturedAt
        )
        let checkpointSession = await service.worktreeAgentSession(at: feature, auditStore: store)
        let fromCheckpoint = try XCTUnwrap(checkpointSession)
        XCTAssertEqual(fromCheckpoint.name, "Claude Code")
        XCTAssertEqual(fromCheckpoint.source, .checkpoint)
        XCTAssertEqual(fromCheckpoint.lastSeen.timeIntervalSince1970, capturedAt.timeIntervalSince1970, accuracy: 2)

        await store.record(RepositoryActionAuditRecord(
            repositoryPath: feature.standardizedFileURL.path,
            title: "commit", origin: .agent, actorName: "Codex", command: "commit -m x",
            output: "", status: .succeeded, finishedAt: Date().addingTimeInterval(-30), duration: 0.1
        ))
        let auditSession = await service.worktreeAgentSession(at: feature, auditStore: store)
        let fromAudit = try XCTUnwrap(auditSession)
        XCTAssertEqual(fromAudit.name, "Codex")
        XCTAssertEqual(fromAudit.source, .audit)

        let other = try fixture.addWorktree("other")
        let otherSession = await service.worktreeAgentSession(at: other, auditStore: store)
        XCTAssertNil(otherSession)
    }
}
