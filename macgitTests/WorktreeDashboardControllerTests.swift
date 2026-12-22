// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

@MainActor
final class WorktreeDashboardControllerTests: XCTestCase {
    private final class Clock { var date = Date() }

    private func makeController(
        _ fixture: WorktreeDashboardFixture,
        clock: Clock = Clock(),
        undo: GitUndoManager? = nil,
        allowed: @escaping () -> Bool = { true },
        upgrade: @escaping () -> Void = {},
        handover: @escaping (URL) -> Void = { _ in },
        interval: TimeInterval = 0.4
    ) -> WorktreeDashboardController {
        let store = RepositoryActionAuditStore(
            url: fixture.root.appendingPathComponent("audit-\(UUID().uuidString).sqlite"), postsNotifications: false
        )
        return WorktreeDashboardController(
            repositoryURL: fixture.repo,
            undoManager: undo ?? GitUndoManager(),
            auditStore: store,
            configuration: .init(activeWindow: 30, minRefreshInterval: interval),
            now: { clock.date },
            startsWatchers: false,
            isPlanAllowed: allowed,
            onRequireUpgrade: upgrade,
            onConflictHandover: handover
        )
    }

    func testReloadBuildsRowsSelectionAndOverlaps() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        let b = try fixture.addWorktree("b")
        try fixture.write("a\n", to: "shared.txt", in: a)
        try fixture.write("b\n", to: "shared.txt", in: b)
        let controller = makeController(fixture)
        await controller.reload()

        XCTAssertEqual(controller.rows.count, 3)
        XCTAssertNotNil(controller.selectedPath)
        let overlaps = controller.overlaps
        XCTAssertEqual(overlaps.map(\.path), ["shared.txt"])
        XCTAssertEqual(Set(overlaps[0].worktrees.map(WorktreeLabelStore.key)), [WorktreeLabelStore.key(for: a), WorktreeLabelStore.key(for: b)])
        let rowA = try XCTUnwrap(controller.rows.first { $0.branch == "a" })
        XCTAssertEqual(controller.overlaps(for: rowA).count, 1)
    }

    func testActiveIndicatorExpiresAfterWindow() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        let clock = Clock()
        let controller = makeController(fixture, clock: clock)
        await controller.reload()
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "a" })
        XCTAssertFalse(controller.isActive(row))
        controller.noteFileActivity(in: a)
        XCTAssertTrue(controller.isActive(row))
        clock.date = clock.date.addingTimeInterval(29)
        XCTAssertTrue(controller.isActive(row))
        clock.date = clock.date.addingTimeInterval(2)
        XCTAssertFalse(controller.isActive(row))
        controller.stop()
    }

    func testBurstOfChangesIsCoalescedAndRefreshesCounts() async throws {
        let fixture = try WorktreeDashboardFixture()
        let a = try fixture.addWorktree("a")
        let controller = makeController(fixture, interval: 0.5)
        await controller.reload()
        try fixture.write("x\ny\n", to: "new.txt", in: a)
        for _ in 0..<10 { controller.noteFileActivity(in: a) }
        try await Task.sleep(for: .seconds(0.3))
        XCTAssertLessThanOrEqual(controller.worktreeRefreshCount, 1)
        try await Task.sleep(for: .seconds(1.5))
        XCTAssertEqual(controller.worktreeRefreshCount, 1)
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "a" })
        XCTAssertEqual(row.stats?.uncommittedCount, 1)
        XCTAssertEqual(row.stats?.addedLines, 2)
        controller.stop()
    }

    func testFreePlanLandIsRefusedWithUpgradePrompt() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("f", file: "f.txt", text: "f\n", in: feature)
        var upgrades = 0
        let undo = GitUndoManager()
        let controller = makeController(fixture, undo: undo, allowed: { false }, upgrade: { upgrades += 1 })
        await controller.reload()
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "feature" })
        let before = try fixture.tip("main")
        let outcome = await controller.land(.merge, row: row)
        XCTAssertNil(outcome)
        XCTAssertEqual(upgrades, 1)
        XCTAssertEqual(try fixture.tip("main"), before)
        XCTAssertFalse(undo.canUndo)
        await controller.discard(row: row)
        XCTAssertEqual(upgrades, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: feature.path))
    }

    func testLandRegistersUndoAndNotifiesAffectedWorktrees() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("f", file: "f.txt", text: "f\n", in: feature)
        let undo = GitUndoManager()
        let controller = makeController(fixture, undo: undo)
        await controller.reload()
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "feature" })

        var notified: [String] = []
        let token = NotificationCenter.default.addObserver(forName: .repositoryDidChange, object: nil, queue: .main) { note in
            if let url = note.userInfo?["repositoryURL"] as? URL { notified.append(WorktreeLabelStore.key(for: url)) }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        let outcome = await controller.land(.merge, row: row)
        guard case .landed = outcome else { return XCTFail("\(String(describing: outcome))") }
        XCTAssertTrue(undo.canUndo)
        XCTAssertEqual(undo.undoStack.last?.label, "Merge feature into main")
        XCTAssertTrue(notified.contains(WorktreeLabelStore.key(for: fixture.repo)))
        XCTAssertTrue(notified.contains(WorktreeLabelStore.key(for: feature)))
        let merged = try XCTUnwrap(controller.rows.first { $0.branch == "feature" })
        XCTAssertEqual(merged.stats?.ahead, 0)
    }

    func testConflictRegistersNoUndoAndHandsOver() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        try fixture.commit("f", file: "shared.txt", text: "f\n", in: feature)
        try fixture.commit("m", file: "shared.txt", text: "m\n", in: fixture.repo)
        let undo = GitUndoManager()
        var handedOver: URL?
        let controller = makeController(fixture, undo: undo, handover: { handedOver = $0 })
        await controller.reload()
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "feature" })
        _ = await controller.land(.merge, row: row)
        XCTAssertFalse(undo.canUndo)
        XCTAssertEqual(handedOver.map(WorktreeLabelStore.key), WorktreeLabelStore.key(for: fixture.repo))
    }

    func testDiscardRegistersUndoAndRemovesRow() async throws {
        let fixture = try WorktreeDashboardFixture()
        let feature = try fixture.addWorktree("feature")
        let undo = GitUndoManager()
        let controller = makeController(fixture, undo: undo)
        await controller.reload()
        let row = try XCTUnwrap(controller.rows.first { $0.branch == "feature" })
        await controller.discard(row: row)
        XCTAssertTrue(undo.canUndo)
        XCTAssertNil(controller.rows.first { $0.branch == "feature" })
        XCTAssertFalse(FileManager.default.fileExists(atPath: feature.path))
    }
}
