// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class GitCheckpointIntegrationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()
    }

    // MARK: - Task 1.2: Metadata trailer round-trip

    func testMetadataTrailerRoundTripWithNewlinesBackslashesAndNonASCII() throws {
        let original = WorkingTreeCheckpointMetadata(
            trigger: .manual,
            label: "Before agent run 🚀\nLine 2: sửa lỗi 日本語\r\nPath C:\\tmp\\file",
            branchName: "feature/cải-tiến",
            headHash: "0123456789abcdef0123456789abcdef01234567",
            indexTreeHash: "fedcba9876543210fedcba9876543210fedcba98",
            skippedPaths: [
                "assets/large video.mp4",
                "data/tệp lớn [1].bin",
                "weird\\path\nline.dat"
            ]
        )

        let message = original.encodeCommitMessage()
        let decoded = WorkingTreeCheckpointMetadata.decode(fromCommitMessage: message)

        XCTAssertEqual(decoded, original)
    }

    func testMetadataTrailerRoundTripMinimalUnbornMetadata() {
        let original = WorkingTreeCheckpointMetadata(
            trigger: .automatic,
            label: nil,
            branchName: "main",
            headHash: nil,
            indexTreeHash: nil,
            skippedPaths: []
        )

        let message = original.encodeCommitMessage()
        let decoded = WorkingTreeCheckpointMetadata.decode(fromCommitMessage: message)

        XCTAssertEqual(decoded, original)
    }

    func testDiffStatParserHandlesShortStatVariations() {
        XCTAssertEqual(
            WorkingTreeCheckpointDiffStat.parse(shortStat: " 3 files changed, 12 insertions(+), 4 deletions(-)"),
            WorkingTreeCheckpointDiffStat(filesChanged: 3, insertions: 12, deletions: 4)
        )
        XCTAssertEqual(
            WorkingTreeCheckpointDiffStat.parse(shortStat: " 1 file changed, 1 insertion(+)"),
            WorkingTreeCheckpointDiffStat(filesChanged: 1, insertions: 1, deletions: 0)
        )
        XCTAssertEqual(
            WorkingTreeCheckpointDiffStat.parse(shortStat: ""),
            WorkingTreeCheckpointDiffStat(filesChanged: 0, insertions: 0, deletions: 0)
        )
    }

    // MARK: - Task 1.3: Capture without side effects

    func testCaptureDirtyWorkingTreeExcludesIgnoredSkipsOversizedAndPreservesGitState() async throws {
        let repoURL = try makeTempRepo()
        try "ignored.log\nbuild/\n".write(to: repoURL.appendingPathComponent(".gitignore"), atomically: true, encoding: .utf8)
        try runGit(["add", ".gitignore"], in: repoURL)
        try runGit(["commit", "-m", "add gitignore"], in: repoURL)

        // Create a stash so we verify the stash list is untouched.
        try "stashed change\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["stash", "push", "-m", "keep me"], in: repoURL)

        // Prepare staged, unstaged, untracked, ignored, and oversized untracked files.
        try "staged content\n".write(to: repoURL.appendingPathComponent("staged.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "staged.txt"], in: repoURL)
        try "unstaged edit\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "brand new untracked\n".write(to: repoURL.appendingPathComponent("untracked.txt"), atomically: true, encoding: .utf8)
        try "secret ignored\n".write(to: repoURL.appendingPathComponent("ignored.log"), atomically: true, encoding: .utf8)
        try Data(repeating: 0x41, count: 2048).write(to: repoURL.appendingPathComponent("huge [1].bin"))

        // Remove user config and enable gpgsign to verify fixed author/committer and --no-gpg-sign.
        _ = try? runGitOutput(["config", "--unset", "user.name"], in: repoURL)
        _ = try? runGitOutput(["config", "--unset", "user.email"], in: repoURL)
        try runGit(["config", "commit.gpgsign", "true"], in: repoURL)

        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        let statusBefore = try runGitOutput(["status", "--porcelain=v2", "-uall"], in: repoURL)
        let branchesBefore = try runGitOutput(["branch", "--list"], in: repoURL)
        let tagsBefore = try runGitOutput(["tag", "--list"], in: repoURL)
        let stashesBefore = try runGitOutput(["stash", "list"], in: repoURL)
        let indexTreeBefore = try runGitOutput(["write-tree"], in: repoURL)

        let checkpoint = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: "Before agent\nsecond line",
            deduplicate: false,
            maxUntrackedFileSizeBytes: 1024
        )
        let captured = try XCTUnwrap(checkpoint)

        // Verify git state is completely unchanged.
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), headBefore)
        XCTAssertEqual(try runGitOutput(["status", "--porcelain=v2", "-uall"], in: repoURL), statusBefore)
        XCTAssertEqual(try runGitOutput(["branch", "--list"], in: repoURL), branchesBefore)
        XCTAssertEqual(try runGitOutput(["tag", "--list"], in: repoURL), tagsBefore)
        XCTAssertEqual(try runGitOutput(["stash", "list"], in: repoURL), stashesBefore)
        XCTAssertEqual(try runGitOutput(["write-tree"], in: repoURL), indexTreeBefore)

        // Verify metadata and tree contents.
        XCTAssertEqual(captured.headHash, headBefore)
        XCTAssertEqual(captured.branchName, "main")
        XCTAssertEqual(captured.trigger, .manual)
        XCTAssertEqual(captured.label, "Before agent\nsecond line")
        XCTAssertEqual(captured.indexTreeHash, indexTreeBefore)
        XCTAssertEqual(captured.skippedPaths, ["huge [1].bin"])

        let treeFiles = Set(
            try runGitOutput(["ls-tree", "-r", "--name-only", captured.worktreeTreeHash], in: repoURL)
                .split(separator: "\n")
                .map(String.init)
        )
        XCTAssertTrue(treeFiles.contains("staged.txt"))
        XCTAssertTrue(treeFiles.contains("tracked.txt"))
        XCTAssertTrue(treeFiles.contains("untracked.txt"))
        XCTAssertFalse(treeFiles.contains("ignored.log"))
        XCTAssertFalse(treeFiles.contains("huge [1].bin"))

        // Verify transient snapshot creates no ref.
        let countBeforeTransient = try await GitStatusService.shared.listCheckpoints(in: repoURL).count
        let transient = try await GitStatusService.shared.captureTransientWorkingTreeSnapshot(
            in: repoURL,
            maxUntrackedFileSizeBytes: 1024
        )
        XCTAssertEqual(transient.worktreeTreeHash, captured.worktreeTreeHash)
        let countAfterTransient = try await GitStatusService.shared.listCheckpoints(in: repoURL).count
        XCTAssertEqual(countAfterTransient, countBeforeTransient)
    }

    func testCaptureOnUnbornBranch() async throws {
        let repoURL = try makeEmptyTempRepo()
        try "hello unborn\n".write(to: repoURL.appendingPathComponent("first.txt"), atomically: true, encoding: .utf8)

        let capturedOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false
        )
        let captured = try XCTUnwrap(capturedOpt)

        XCTAssertNil(captured.headHash)
        XCTAssertEqual(captured.branchName, "main")
        XCTAssertNotNil(captured.indexTreeHash)

        let treeFiles = try runGitOutput(["ls-tree", "-r", "--name-only", captured.worktreeTreeHash], in: repoURL)
        XCTAssertEqual(treeFiles, "first.txt")
    }

    // MARK: - Task 1.4: Deduplication and linked worktree isolation

    func testDeduplicationSkipsIdenticalStateAndCapturesChanges() async throws {
        let repoURL = try makeTempRepo()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let first = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: true,
            capturedAt: t0
        )
        XCTAssertNotNil(first)

        // Same working tree and index -> deduplicated (nil).
        let duplicate = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: true,
            capturedAt: t0.addingTimeInterval(10)
        )
        XCTAssertNil(duplicate)

        // Modifying working tree -> captured.
        try "changed\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let second = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: true,
            capturedAt: t0.addingTimeInterval(20)
        )
        XCTAssertNotNil(second)

        // Staging the same working tree content changes index tree -> captured.
        try runGit(["add", "tracked.txt"], in: repoURL)
        let third = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: true,
            capturedAt: t0.addingTimeInterval(30)
        )
        XCTAssertNotNil(third)

        let listed = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        XCTAssertEqual(listed.count, 3)
        XCTAssertEqual(listed.map(\.ref), [third?.ref, second?.ref, first?.ref])
    }

    func testLinkedWorktreesListOnlyTheirOwnCheckpoints() async throws {
        let mainRepoURL = try makeTempRepo()
        let linkedWorktreeURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-checkpoint-wt-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(linkedWorktreeURL)

        try runGit(["worktree", "add", "-b", "wt-branch", linkedWorktreeURL.path], in: mainRepoURL)

        let mainCPOpt = try await GitStatusService.shared.captureCheckpoint(
            in: mainRepoURL,
            trigger: .manual,
            label: "Main WT",
            deduplicate: false
        )
        let mainCP = try XCTUnwrap(mainCPOpt)
        let linkedCPOpt = try await GitStatusService.shared.captureCheckpoint(
            in: linkedWorktreeURL,
            trigger: .manual,
            label: "Linked WT",
            deduplicate: false
        )
        let linkedCP = try XCTUnwrap(linkedCPOpt)

        let mainList = try await GitStatusService.shared.listCheckpoints(in: mainRepoURL)
        let linkedList = try await GitStatusService.shared.listCheckpoints(in: linkedWorktreeURL)

        XCTAssertEqual(mainList.map(\.ref), [mainCP.ref])
        XCTAssertEqual(linkedList.map(\.ref), [linkedCP.ref])
        XCTAssertEqual(linkedList.first?.branchName, "wt-branch")
    }

    // MARK: - Task 1.5: Capture plumbing stays out of session action audit

    func testCaptureAddsNoAuditStoreRecords() async throws {
        let repoURL = try makeTempRepo()
        let repoPath = repoURL.standardizedFileURL.path
        let before = await RepositoryActionAuditStore.shared.summaries(repositoryPath: repoPath)

        _ = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false
        )
        _ = try await GitStatusService.shared.captureTransientWorkingTreeSnapshot(in: repoURL)
        _ = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        _ = try await GitStatusService.shared.pruneCheckpoints(in: repoURL)

        let after = await RepositoryActionAuditStore.shared.summaries(repositoryPath: repoPath)
        XCTAssertEqual(after.count, before.count)
    }

    // MARK: - Task 1.6: Delete and retention pruning

    func testPruneRespectsAgeCountManualAndProtectedRefs() async throws {
        let repoURL = try makeTempRepo()
        let now = Date(timeIntervalSince1970: 1_700_100_000)

        // Old manual checkpoint (10 days old) -> MUST be kept.
        try "m1\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let oldManualOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: "Keep manual",
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-10 * 24 * 3600)
        )
        let oldManual = try XCTUnwrap(oldManualOpt)

        // Old automatic checkpoint (10 days old) -> pruned by age.
        try "a1\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let oldAutoOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-10 * 24 * 3600)
        )
        let oldAuto = try XCTUnwrap(oldAutoOpt)

        // Old before-restore checkpoint protected by undo stack -> MUST be kept.
        try "b1\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let protectedBeforeRestoreOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .beforeRestore,
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-10 * 24 * 3600)
        )
        let protectedBeforeRestore = try XCTUnwrap(protectedBeforeRestoreOpt)

        // 3 recent automatic checkpoints with maxAutoCheckpoints = 2 -> oldest recent one pruned by count.
        try "a2\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let recentAutoOldestOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-300)
        )
        let recentAutoOldest = try XCTUnwrap(recentAutoOldestOpt)
        try "a3\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let recentAutoMidOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-200)
        )
        let recentAutoMid = try XCTUnwrap(recentAutoMidOpt)
        try "a4\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let recentAutoNewestOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .automatic,
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-100)
        )
        let recentAutoNewest = try XCTUnwrap(recentAutoNewestOpt)

        let policy = WorkingTreeCheckpointRetentionPolicy(
            maxAutoCheckpoints: 2,
            maxAge: 7 * 24 * 3600
        )
        let deleted = try await GitStatusService.shared.pruneCheckpoints(
            in: repoURL,
            policy: policy,
            protectedRefs: [protectedBeforeRestore.ref],
            now: now
        )

        XCTAssertEqual(Set(deleted), Set([oldAuto.ref, recentAutoOldest.ref]))

        let remaining = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        let remainingRefs = Set(remaining.map(\.ref))
        XCTAssertEqual(
            remainingRefs,
            Set([oldManual.ref, protectedBeforeRestore.ref, recentAutoMid.ref, recentAutoNewest.ref])
        )

        // Verify individual delete works on manual checkpoint too.
        try await GitStatusService.shared.deleteCheckpoint(ref: oldManual.ref, in: repoURL)
        let afterDelete = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        XCTAssertFalse(afterDelete.contains { $0.ref == oldManual.ref })
    }

    // MARK: - Helpers

    // MARK: - Review fixes

    func testCaptureNeverLocksOrRewritesTheRealIndex() async throws {
        let repoURL = try makeTempRepo()
        try "changed\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "new\n".write(to: repoURL.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "new.txt"], in: repoURL)

        let indexURL = repoURL.appendingPathComponent(".git/index")
        let indexBefore = try Data(contentsOf: indexURL)
        let modifiedBefore = try XCTUnwrap(
            try FileManager.default.attributesOfItem(atPath: indexURL.path)[.modificationDate] as? Date
        )

        // Another tool holds the index lock: capture must still succeed without touching it.
        let lockURL = repoURL.appendingPathComponent(".git/index.lock")
        try Data().write(to: lockURL)
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let checkpoint = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: nil,
            deduplicate: false
        )
        XCTAssertNotNil(checkpoint?.indexTreeHash)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
        XCTAssertEqual(try Data(contentsOf: indexURL), indexBefore)
        let modifiedAfter = try FileManager.default.attributesOfItem(atPath: indexURL.path)[.modificationDate] as? Date
        XCTAssertEqual(modifiedAfter, modifiedBefore)
    }

    func testOnlyWorkingTreeWritingCommandsCountAsAppChanges() {
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["fetch", "--prune", "origin"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["push", "origin", "main"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["update-ref", "refs/heads/x", "HEAD"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["config", "--local", "a.b", "c"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["add", "--", "a.txt"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["reset", "HEAD", "--", "a.txt"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["apply", "--cached", "-"]))
        XCTAssertFalse(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["status", "--porcelain"]))
        XCTAssertTrue(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["checkout", "main"]))
        XCTAssertTrue(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["reset", "--hard", "HEAD"]))
        XCTAssertTrue(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["restore", "--worktree", "--", "a.txt"]))
        XCTAssertTrue(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["stash", "push"]))
        XCTAssertTrue(RepositoryActionAudit.mayWriteWorkingTree(arguments: ["apply", "-"]))
    }

    func testCheckpointsStayOutOfAllRefsHistory() async throws {
        let repoURL = try makeTempRepo()
        try "changed\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        _ = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL, trigger: .manual, label: nil, deduplicate: false
        )
        let history = await GitStatusService.shared.commitHistory(allBranches: true, in: repoURL)
        XCTAssertEqual(history.count, 1)
        XCTAssertFalse(history.contains { $0.message.hasPrefix("Commit+ checkpoint") })
    }

    func testBeforeRestoreLabelsDoNotNest() {
        func checkpoint(_ trigger: WorkingTreeCheckpointTrigger, label: String?) -> WorkingTreeCheckpoint {
            WorkingTreeCheckpoint(
                id: "1", ref: GitStatusService.checkpointRefPrefix + "1", commitHash: String(repeating: "a", count: 40),
                worktreeTreeHash: String(repeating: "b", count: 40), indexTreeHash: nil, headHash: nil,
                branchName: nil, trigger: trigger, label: label, skippedPaths: [], capturedAt: Date()
            )
        }
        XCTAssertEqual(GitStatusService.beforeRestoreLabel(for: checkpoint(.manual, label: "Before agent")),
                       "Before restoring \"Before agent\"")
        XCTAssertEqual(GitStatusService.beforeRestoreLabel(for: checkpoint(.beforeRestore, label: "Before restoring \"x\"")),
                       "Before undoing or redoing a restore")
    }

    func testLatestHeadReflogEntryReportsExternalResetAndCheckout() async throws {
        let repoURL = try makeTempRepo()
        try "second\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "second"], in: repoURL)

        let afterCommit = await GitStatusService.shared.latestHeadReflogEntry(in: repoURL)
        XCTAssertEqual(afterCommit?.subject, "commit: second")
        XCTAssertEqual(afterCommit?.rewritesWorkingTree, false)

        try runGit(["reset", "--hard", "HEAD~1"], in: repoURL)
        let afterReset = await GitStatusService.shared.latestHeadReflogEntry(in: repoURL)
        XCTAssertEqual(afterReset?.subject, "reset: moving to HEAD~1")
        XCTAssertEqual(afterReset?.rewritesWorkingTree, true)
        XCTAssertEqual(afterReset?.commitHash, try runGitOutput(["rev-parse", "HEAD"], in: repoURL))
        let resetDate = try XCTUnwrap(afterReset?.date)
        XCTAssertLessThan(abs(resetDate.timeIntervalSinceNow), 60)

        try runGit(["switch", "-c", "topic"], in: repoURL)
        let afterSwitch = await GitStatusService.shared.latestHeadReflogEntry(in: repoURL)
        XCTAssertEqual(afterSwitch?.subject, "checkout: moving from main to topic")
        XCTAssertEqual(afterSwitch?.rewritesWorkingTree, true)
    }

    func testHeadReflogEntryClassifiesCommands() {
        func entry(_ subject: String) -> HeadReflogEntry {
            HeadReflogEntry(commitHash: "abc", subject: subject, date: Date())
        }
        for subject in ["reset: moving to HEAD~1", "checkout: moving from main to topic",
                        "rebase (start): checkout main", "rebase -i (finish): returning to refs/heads/x",
                        "merge topic: Fast-forward", "pull: Fast-forward"] {
            XCTAssertTrue(entry(subject).rewritesWorkingTree, subject)
        }
        for subject in ["commit: add file", "commit (amend): fix", "cherry-pick: x", "commit (initial): first",
                        "resetting: nothing"] {
            XCTAssertFalse(entry(subject).rewritesWorkingTree, subject)
        }
        XCTAssertNil(HeadReflogEntry.parse(""))
        XCTAssertEqual(
            HeadReflogEntry.parse("abc\u{0}reset: moving to HEAD~1\u{0}HEAD@{1700000000}\n"),
            HeadReflogEntry(commitHash: "abc", subject: "reset: moving to HEAD~1", date: Date(timeIntervalSince1970: 1_700_000_000))
        )
    }

    // MARK: - Agent trigger and session trailer

    func testAgentCheckpointTrailerRoundTripAndUnknownTriggerFallback() {
        let original = WorkingTreeCheckpointMetadata(
            trigger: .agent,
            label: "Before refactor",
            sessionLabel: "Claude Code session 14:05",
            branchName: "main",
            headHash: "0123456789abcdef0123456789abcdef01234567",
            indexTreeHash: "fedcba9876543210fedcba9876543210fedcba98",
            skippedPaths: []
        )
        let message = original.encodeCommitMessage()
        XCTAssertTrue(message.contains("Checkpoint-Trigger: agent"))
        XCTAssertTrue(message.contains("Checkpoint-Session: Claude Code session 14:05"))
        XCTAssertEqual(WorkingTreeCheckpointMetadata.decode(fromCommitMessage: message), original)

        // Unknown trigger or unknown extra trailer must not crash older/newer parsers.
        let unknownTriggerMessage = """
        Commit+ checkpoint (future)

        Checkpoint-Trigger: future-trigger
        Checkpoint-Label: Future label
        Checkpoint-Future-Field: some value
        """
        XCTAssertNil(WorkingTreeCheckpointMetadata.decode(fromCommitMessage: unknownTriggerMessage))

        let knownWithUnknownTrailer = """
        Commit+ checkpoint: Hello

        Checkpoint-Trigger: agent
        Checkpoint-Label: Hello
        Checkpoint-Session: Codex session 09:30
        Checkpoint-Unknown-Trailer: ignored value
        """
        let decodedKnown = WorkingTreeCheckpointMetadata.decode(fromCommitMessage: knownWithUnknownTrailer)
        XCTAssertEqual(decodedKnown?.trigger, .agent)
        XCTAssertEqual(decodedKnown?.label, "Hello")
        XCTAssertEqual(decodedKnown?.sessionLabel, "Codex session 09:30")

        // parseForEachRefCheckpoints skips unknown-trigger entries while keeping valid ones.
        let combined = [
            GitStatusService.checkpointRefPrefix + "1",
            String(repeating: "1", count: 40),
            String(repeating: "2", count: 40),
            "1700000001",
            unknownTriggerMessage,
            GitStatusService.checkpointRefPrefix + "2",
            String(repeating: "3", count: 40),
            String(repeating: "4", count: 40),
            "1700000002",
            message
        ].joined(separator: "\u{0}") + "\u{0}"
        let parsed = GitStatusService.parseForEachRefCheckpoints(Data(combined.utf8))
        XCTAssertEqual(parsed.count, 1)
        XCTAssertEqual(parsed[0].id, "2")
        XCTAssertEqual(parsed[0].trigger, .agent)
        XCTAssertEqual(parsed[0].sessionLabel, "Claude Code session 14:05")
    }

    func testAgentCheckpointCaptureRoundTripsAndPrunesLikeAutomatic() async throws {
        let repoURL = try makeTempRepo()
        let now = Date(timeIntervalSince1970: 1_700_200_000)

        let manualOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .manual,
            label: "User bookmark",
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-10 * 24 * 3600)
        )
        let manual = try XCTUnwrap(manualOpt)

        let oldAgentOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .agent,
            label: "Before Claude Code session 14:05",
            sessionLabel: "Claude Code session 14:05",
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-10 * 24 * 3600)
        )
        let oldAgent = try XCTUnwrap(oldAgentOpt)
        XCTAssertEqual(oldAgent.trigger, .agent)
        XCTAssertEqual(oldAgent.sessionLabel, "Claude Code session 14:05")
        XCTAssertTrue(oldAgent.trigger.isAutoPrunable)

        let recentAgent1Opt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .agent,
            label: "Before refactor",
            sessionLabel: "Codex session 15:00",
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-200)
        )
        let recentAgent1 = try XCTUnwrap(recentAgent1Opt)
        let recentAgent2Opt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .agent,
            label: "After refactor",
            sessionLabel: "Codex session 15:00",
            deduplicate: false,
            capturedAt: now.addingTimeInterval(-100)
        )
        let recentAgent2 = try XCTUnwrap(recentAgent2Opt)

        let listedBeforePrune = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        let listedRecent = try XCTUnwrap(listedBeforePrune.first { $0.id == recentAgent2.id })
        XCTAssertEqual(listedRecent.trigger, .agent)
        XCTAssertEqual(listedRecent.sessionLabel, "Codex session 15:00")

        let policy = WorkingTreeCheckpointRetentionPolicy(maxAutoCheckpoints: 1, maxAge: 24 * 3600)
        let pruned = try await GitStatusService.shared.pruneCheckpoints(
            in: repoURL,
            policy: policy,
            protectedRefs: [],
            now: now
        )
        XCTAssertEqual(Set(pruned), Set([oldAgent.ref, recentAgent1.ref]))

        let remaining = try await GitStatusService.shared.listCheckpoints(in: repoURL)
        XCTAssertEqual(Set(remaining.map(\.ref)), Set([manual.ref, recentAgent2.ref]))
    }

    private func makeEmptyTempRepo() throws -> URL {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-checkpoint-test-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(repoURL)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: repoURL)
        try runGit(["config", "user.name", "Mac Git Tests"], in: repoURL)
        try runGit(["config", "user.email", "tests@example.com"], in: repoURL)
        return repoURL
    }

    private func makeTempRepo() throws -> URL {
        let repoURL = try makeEmptyTempRepo()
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
