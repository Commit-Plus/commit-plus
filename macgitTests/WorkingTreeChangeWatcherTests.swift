// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreServices
import XCTest
@testable import macgit

final class WorkingTreeChangeWatcherTests: XCTestCase {

    // MARK: - Task 3.1: FSEvents path and flag filtering

    func testFilterBatchIncludesWorkingTreeMutationsAndDropsGitDirectory() {
        let root = "/tmp/example-repo"
        let modifiedFlag = Int(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
        let createdFlag = Int(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemIsFile)
        let xattrOnlyFlag = Int(kFSEventStreamEventFlagItemXattrMod | kFSEventStreamEventFlagItemIsFile)

        let batch = WorkingTreeChangeWatcher.filterBatch(
            [
                ("\(root)/src/App.swift", modifiedFlag),
                ("\(root)/src/App.swift", createdFlag), // duplicate path
                ("\(root)/README.md", createdFlag),
                ("\(root)/.git/index", modifiedFlag),
                ("\(root)/.git/refs/worktree/commit-plus/checkpoints/1", createdFlag),
                ("\(root)/.git", modifiedFlag),
                ("\(root)/sub/.git/HEAD", modifiedFlag),
                ("\(root)/metadata-only.txt", xattrOnlyFlag),
                ("/tmp/other-repo/file.swift", modifiedFlag),
            ],
            worktreeRootPath: root,
            gitDirectoryPath: "\(root)/.git"
        )

        XCTAssertFalse(batch.requiresRescan)
        XCTAssertEqual(batch.relativePaths, ["src/App.swift", "README.md"])
    }

    func testHeadAndHeadReflogChangesAreReportedSeparately() {
        let root = "/tmp/example-repo"
        let modifiedFlag = Int(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)
        let renamedFlag = Int(kFSEventStreamEventFlagItemRenamed | kFSEventStreamEventFlagItemIsFile)

        let headOnly = WorkingTreeChangeWatcher.filterBatch(
            [("\(root)/.git/HEAD", renamedFlag), ("\(root)/.git/index", modifiedFlag)],
            worktreeRootPath: root,
            gitDirectoryPath: "\(root)/.git"
        )
        XCTAssertTrue(headOnly.headChanged)
        XCTAssertTrue(headOnly.relativePaths.isEmpty)
        XCTAssertFalse(headOnly.isEmpty)

        let reflog = WorkingTreeChangeWatcher.filterBatch(
            [("\(root)/.git/logs/HEAD", modifiedFlag), ("\(root)/src/App.swift", modifiedFlag)],
            worktreeRootPath: root,
            gitDirectoryPath: "\(root)/.git"
        )
        XCTAssertTrue(reflog.headChanged)
        XCTAssertEqual(reflog.relativePaths, ["src/App.swift"])

        // A linked worktree's HEAD lives in its own Git directory outside the worktree.
        let linkedGitDir = "/tmp/main-repo/.git/worktrees/linked-wt"
        XCTAssertEqual(
            WorkingTreeChangeWatcher.filterEvent(
                path: "\(linkedGitDir)/HEAD",
                flags: renamedFlag,
                worktreeRootPath: "/tmp/linked-wt",
                gitDirectoryPath: linkedGitDir
            ),
            .head
        )
        XCTAssertEqual(
            WorkingTreeChangeWatcher.watchedPaths(rootPath: "/tmp/linked-wt", gitDirectoryPath: linkedGitDir),
            ["/tmp/linked-wt", linkedGitDir]
        )
        XCTAssertEqual(
            WorkingTreeChangeWatcher.watchedPaths(rootPath: root, gitDirectoryPath: "\(root)/.git"),
            [root]
        )
    }

    func testFilterEventDropsExternalLinkedWorktreeGitDirectory() {
        let worktreeRoot = "/tmp/linked-wt"
        let externalGitDir = "/tmp/main-repo/.git/worktrees/linked-wt"
        let modifiedFlag = Int(kFSEventStreamEventFlagItemModified | kFSEventStreamEventFlagItemIsFile)

        XCTAssertNil(
            WorkingTreeChangeWatcher.filterEvent(
                path: "\(externalGitDir)/index",
                flags: modifiedFlag,
                worktreeRootPath: worktreeRoot,
                gitDirectoryPath: externalGitDir
            )
        )
        XCTAssertNil(
            WorkingTreeChangeWatcher.filterEvent(
                path: "\(worktreeRoot)/.git",
                flags: modifiedFlag,
                worktreeRootPath: worktreeRoot,
                gitDirectoryPath: externalGitDir
            )
        )
        XCTAssertEqual(
            WorkingTreeChangeWatcher.filterEvent(
                path: "\(worktreeRoot)/Sources/Main.swift",
                flags: modifiedFlag,
                worktreeRootPath: worktreeRoot,
                gitDirectoryPath: externalGitDir
            ),
            .path("Sources/Main.swift")
        )
    }

    func testFilterEventRecognizesRescanFlags() {
        let root = "/tmp/example-repo"
        for flag in [
            kFSEventStreamEventFlagMustScanSubDirs,
            kFSEventStreamEventFlagRootChanged,
            kFSEventStreamEventFlagUserDropped,
            kFSEventStreamEventFlagKernelDropped,
        ] {
            let result = WorkingTreeChangeWatcher.filterEvent(
                path: root,
                flags: Int(flag),
                worktreeRootPath: root
            )
            XCTAssertEqual(result, .rescan)
        }
    }

    // MARK: - Task 3.2: Per-worktree mutation activity marker & grace window

    func testMutationTrackerClassifiesInFlightAndGraceWindowEventsAsAppOriginated() {
        let tracker = GitWorktreeMutationTracker()
        let repoA = URL(fileURLWithPath: "/tmp/repo-a", isDirectory: true)
        let repoB = URL(fileURLWithPath: "/tmp/repo-b", isDirectory: true)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertFalse(tracker.isAppOriginated(in: repoA, at: t0))

        // While a mutation is in flight, events on repoA are app-originated; repoB is unaffected.
        tracker.beginMutation(in: repoA)
        XCTAssertTrue(tracker.isAppOriginated(in: repoA, at: t0))
        XCTAssertFalse(tracker.isAppOriginated(in: repoB, at: t0))

        // Nested in-flight mutation keeps in-flight active until all finish.
        tracker.beginMutation(in: repoA)
        tracker.endMutation(in: repoA, at: t0.addingTimeInterval(1))
        XCTAssertTrue(tracker.isAppOriginated(in: repoA, at: t0.addingTimeInterval(10)))

        // After the last mutation ends at t0 + 10, events within 2 s grace window are app-originated.
        tracker.endMutation(in: repoA, at: t0.addingTimeInterval(10))
        XCTAssertTrue(tracker.isAppOriginated(in: repoA, at: t0.addingTimeInterval(10.0)))
        XCTAssertTrue(tracker.isAppOriginated(in: repoA, at: t0.addingTimeInterval(11.9)))
        XCTAssertTrue(tracker.isAppOriginated(in: repoA, at: t0.addingTimeInterval(12.0)))
        XCTAssertFalse(tracker.isAppOriginated(in: repoA, at: t0.addingTimeInterval(12.1)))

        // Direct file writes (e.g., file-snapshot restore or conflict editor save) use the same grace window.
        tracker.recordDirectMutation(in: repoB, at: t0.addingTimeInterval(20))
        XCTAssertTrue(tracker.isAppOriginated(in: repoB, at: t0.addingTimeInterval(21.5)))
        XCTAssertFalse(tracker.isAppOriginated(in: repoB, at: t0.addingTimeInterval(22.1)))
    }
}
