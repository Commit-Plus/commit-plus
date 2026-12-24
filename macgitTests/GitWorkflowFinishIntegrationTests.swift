// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

@MainActor
final class GitWorkflowFinishIntegrationTests: XCTestCase {
    private var repository: WorkflowTestRepository!
    private let service = GitFlowService()

    override func setUp() async throws {
        repository = try WorkflowTestRepository()
    }

    override func tearDown() async throws {
        repository.remove()
    }

    // MARK: - Start and merge

    func testStartsCustomTypeFromItsConfiguredBranch() async throws {
        try repository.git("branch", "staging")
        try repository.commit("ahead\n", to: "ahead.txt", message: "main only")
        var configuration = GitFlowConfiguration.detected(branches: ["main"])
        configuration.isEnabled = true
        let staging = GitFlowBaseBranch(id: .custom(), name: "staging")
        configuration.baseBranches.append(staging)
        let docs = GitFlowTopicType(
            id: .custom(), name: "Docs", prefix: "docs/", color: .teal,
            startBranchID: staging.id, finishTargetIDs: [.main], strategy: .squash, createsTag: false
        )
        configuration.topicTypes.append(docs)

        let plan = try GitFlowPlanner().startPlan(topicID: docs.id, topicName: "readme", configuration: configuration)
        _ = try await service.start(plan, in: repository.url)

        XCTAssertEqual(try repository.currentBranch(), "docs/readme")
        XCTAssertEqual(try repository.tip("HEAD"), try repository.tip("staging"))
    }

    func testMergesIntoThreeTargetsInOrderAndUndoRedo() async throws {
        try repository.git("branch", "staging")
        try repository.git("branch", "develop")
        try makeTopic(commits: 1)
        let targets = ["main", "staging", "develop"]
        let before = try targets.map(repository.tip)

        let result = try await service.finish(
            plan(targets: targets, tag: "2.0", strategy: .mergeNoFastForward), in: repository.url
        )

        XCTAssertEqual(result.targetResults.map(\.branch), targets)
        for target in targets {
            XCTAssertEqual(try parents(of: target).count, 2, target)
        }
        XCTAssertEqual(try repository.tip("2.0"), try repository.tip("main"))
        try await assertUndoAndRedo(result, targets: targets, before: before)
    }

    func testMissingTargetStopsBeforeAnyChange() async throws {
        try makeTopic(commits: 1)
        let mainTip = try repository.tip("main")
        await assertFinishFails(
            plan(targets: ["main", "missing"], strategy: .mergeNoFastForward),
            with: .missingTargetBranch("missing")
        )
        XCTAssertEqual(try repository.tip("main"), mainTip)
        XCTAssertEqual(try repository.currentBranch(), "ship/2.0")
        await assertNoCheckpoint()
    }

    // MARK: - Squash

    func testSquashCreatesOneCommitTagsItAndDeletesTopic() async throws {
        try makeTopic(commits: 3)
        try repository.git("checkout", "main")
        try repository.commit("main\n", to: "main.txt", message: "main moved")
        try repository.git("checkout", "ship/2.0")
        // Settings Git refuses to combine with --squash must not break the finish.
        try repository.git("config", "merge.ff", "false")
        let mainTip = try repository.tip("main")

        let result = try await service.finish(plan(tag: "2.0", message: "Ship 2.0\n\nDetails"), in: repository.url)

        XCTAssertEqual(try parents(of: "main"), [mainTip])
        XCTAssertEqual(try repository.git("log", "-1", "--format=%B", "main"), "Ship 2.0\n\nDetails")
        XCTAssertEqual(try repository.git("show", "main:topic3.txt"), "3")
        XCTAssertEqual(try repository.tip("2.0"), try repository.tip("main"))
        XCTAssertEqual(try repository.git("cat-file", "-t", "2.0"), "tag")
        XCTAssertTrue(result.didDeleteSourceBranch)
        XCTAssertNil(result.deletionWarning)
        XCTAssertThrowsError(try repository.tip("refs/heads/ship/2.0"))
        await assertNoCheckpoint()
        try await assertUndoAndRedo(result, targets: ["main"], before: [mainTip])
    }

    func testSquashCanKeepTopic() async throws {
        try makeTopic(commits: 1)
        let mainTip = try repository.tip("main")
        let result = try await service.finish(plan(deleteSource: false), in: repository.url)
        XCTAssertFalse(result.didDeleteSourceBranch)
        XCTAssertEqual(try repository.tip("ship/2.0"), result.sourceTip)
        XCTAssertEqual(try repository.git("log", "-1", "--format=%s", "main"), "Finish ship 'ship/2.0'")
        try await assertUndoAndRedo(result, targets: ["main"], before: [mainTip])
    }

    func testSquashWithNothingToIntegrateChangesNothing() async throws {
        try repository.git("checkout", "-b", "ship/2.0")
        let error = GitFlowFinishError.nothingToFinish(source: "ship/2.0", target: "main")
        await assertFinishFails(plan(), with: error)

        // Commits without a net change are found only after the squash.
        try repository.commit("changed\n", to: "tracked.txt", message: "change")
        try repository.commit("base\n", to: "tracked.txt", message: "change back")
        let mainTip = try repository.tip("main")
        await assertFinishFails(plan(), with: error)

        XCTAssertEqual(try repository.tip("main"), mainTip)
        XCTAssertEqual(try repository.currentBranch(), "ship/2.0")
        XCTAssertEqual(try repository.git("status", "--porcelain"), "")
        await assertNoCheckpoint()
    }

    func testSquashConflictResumesAfterStaging() async throws {
        try await startConflictingSquash()

        await assertResumeFails(with: .unresolvedChanges)
        let pending = await GitFlowRecoveryStore().checkpoint(in: repository.url)
        XCTAssertEqual(pending?.step, .squash)

        try repository.write("resolved\n", to: "tracked.txt")
        try repository.git("add", "tracked.txt")
        let mainTip = try repository.tip("main")
        let result = try await service.resumeFinish(in: repository.url)

        XCTAssertEqual(try parents(of: "main"), [mainTip])
        XCTAssertEqual(try repository.git("log", "-1", "--format=%s", "main"), "Ship it")
        XCTAssertEqual(try repository.git("show", "main:tracked.txt"), "resolved")
        XCTAssertEqual(result.createdTagName, "2.0")
        XCTAssertTrue(result.didDeleteSourceBranch)
        await assertNoCheckpoint()
    }

    func testSquashCommittedManuallyIsAccepted() async throws {
        try await startConflictingSquash()
        try repository.write("resolved\n", to: "tracked.txt")
        try repository.git("add", "tracked.txt")
        try repository.git("commit", "-m", "manual")
        let committed = try repository.tip("main")

        let result = try await service.resumeFinish(in: repository.url)

        XCTAssertEqual(try repository.tip("main"), committed)
        XCTAssertEqual(result.targetResults.first?.tipAfterMerge, committed)
        XCTAssertEqual(try repository.tip("2.0"), committed)
    }

    func testSquashConflictAborts() async throws {
        let (mainTip, topicTip) = try await startConflictingSquash()

        try await service.abortFinish(in: repository.url)

        XCTAssertEqual(try repository.tip("main"), mainTip)
        XCTAssertEqual(try repository.tip("ship/2.0"), topicTip)
        XCTAssertEqual(try repository.currentBranch(), "ship/2.0")
        XCTAssertEqual(try repository.git("status", "--porcelain"), "")
        await assertNoCheckpoint()
    }

    func testAbortIsRefusedWhenTargetMoved() async throws {
        try await startConflictingSquash()
        try repository.write("resolved\n", to: "tracked.txt")
        try repository.git("add", "tracked.txt")
        try repository.git("commit", "-m", "one")
        try repository.git("commit", "--allow-empty", "-m", "two")
        let mainTip = try repository.tip("main")

        do {
            try await service.abortFinish(in: repository.url)
            XCTFail("Expected abort to be refused")
        } catch {
            XCTAssertEqual(error as? GitFlowFinishError, .targetRefMoved("main"))
        }
        await assertResumeFails(with: .targetRefMoved("main"))
        XCTAssertEqual(try repository.tip("main"), mainTip)
        let checkpoint = await GitFlowRecoveryStore().checkpoint(in: repository.url)
        XCTAssertNotNil(checkpoint)
    }

    func testPendingFinishKeepsItsTargetsAndBlocksOthers() async throws {
        try await startConflictingSquash()
        await assertFinishFails(plan(), with: .pendingFinishRecovery)

        // The configuration is not consulted again; the saved plan decides the targets.
        try await GitFlowConfigurationStore().save(
            GitFlowConfiguration(isEnabled: true, mainBranch: "other"), in: repository.url
        )
        try repository.write("resolved\n", to: "tracked.txt")
        try repository.git("add", "tracked.txt")
        let result = try await service.resumeFinish(in: repository.url)
        XCTAssertEqual(result.targetResults.map(\.branch), ["main"])
    }

    // MARK: - Rebase

    func testRebaseTagsTargetAndUndoRedo() async throws {
        for deleteSource in [true, false] {
            let tag = deleteSource ? "deleted" : "kept"
            try repository.git("checkout", "main")
            try repository.git("checkout", "-B", "ship/2.0")
            try repository.commit("\(tag)\n", to: "topic-\(tag).txt", message: "topic")
            try repository.git("checkout", "main")
            try repository.commit("\(tag)\n", to: "main-\(tag).txt", message: "main moved")
            try repository.git("checkout", "ship/2.0")
            let mainTip = try repository.tip("main")

            let result = try await service.finish(
                plan(tag: tag, strategy: .rebaseFastForward, deleteSource: deleteSource), in: repository.url
            )

            XCTAssertEqual(try parents(of: "main"), [mainTip])
            XCTAssertEqual(try repository.tip(tag), try repository.tip("main"))
            try await assertUndoAndRedo(result, targets: ["main"], before: [mainTip])
        }
    }

    // MARK: - Finishes interrupted before the update

    func testLegacyPrimaryMergeConflictResumes() async throws {
        let sourceTip = try makeLegacyReleaseConflict()
        try await saveCheckpoint(GitWorkflowLegacyFixtures.releaseCheckpoint(sourceTip: sourceTip, phase: "primaryMerge"))
        try repository.write("resolved\n", to: "tracked.txt")
        try repository.git("add", "tracked.txt")

        let result = try await service.resumeFinish(in: repository.url)

        XCTAssertEqual(result.targetResults.map(\.branch), ["main", "develop"])
        XCTAssertEqual(result.createdTagName, "2.0")
        XCTAssertEqual(try repository.tip("2.0"), try repository.tip("main"))
        XCTAssertTrue(result.didDeleteSourceBranch)
        await assertNoCheckpoint()
    }

    func testLegacyPrimaryMergeConflictAborts() async throws {
        let sourceTip = try makeLegacyReleaseConflict()
        let mainTip = try repository.tip("main")
        try await saveCheckpoint(GitWorkflowLegacyFixtures.releaseCheckpoint(sourceTip: sourceTip, phase: "primaryMerge"))

        try await service.abortFinish(in: repository.url)

        XCTAssertEqual(try repository.tip("main"), mainTip)
        XCTAssertEqual(try repository.currentBranch(), "release/2.0")
        await assertNoCheckpoint()
    }

    func testLegacySecondaryMergeResumesWithoutRepeatingTheFirst() async throws {
        try repository.git("branch", "develop")
        try repository.git("checkout", "-b", "release/2.0")
        try repository.commit("release\n", to: "release.txt", message: "release")
        let sourceTip = try repository.tip("HEAD")
        let mainBefore = try repository.tip("main")
        try repository.git("checkout", "main")
        try repository.git("merge", "--no-ff", "release/2.0", "-m", "Finish release 'release/2.0'")
        let mainAfter = try repository.tip("main")
        try await saveCheckpoint(GitWorkflowLegacyFixtures.releaseCheckpoint(
            sourceTip: sourceTip,
            targetResults: GitWorkflowLegacyFixtures.targetResult(branch: "main", before: mainBefore, after: mainAfter),
            phase: "secondaryMerge"
        ))

        let result = try await service.resumeFinish(in: repository.url)

        XCTAssertEqual(try repository.tip("main"), mainAfter)
        XCTAssertEqual(result.targetResults.map(\.branch), ["main", "develop"])
        XCTAssertEqual(try parents(of: "develop").count, 2)
    }

    func testLegacyRebaseCheckpointResumes() async throws {
        try repository.git("branch", "develop")
        try repository.git("checkout", "-b", "feature/search")
        try repository.commit("feature\n", to: "feature.txt", message: "feature")
        let sourceTip = try repository.tip("HEAD")
        try await saveCheckpoint(GitWorkflowLegacyFixtures.featureRebaseCheckpoint(
            sourceTip: sourceTip, targetTip: try repository.tip("develop"), phase: "topicRebase"
        ))
        let result = try await service.resumeFinish(in: repository.url)
        XCTAssertEqual(try repository.tip("develop"), sourceTip)
        XCTAssertEqual(result.targetResults.map(\.branch), ["develop"])
    }

    // MARK: - Helpers

    private func plan(
        targets: [String] = ["main"],
        tag: String? = nil,
        strategy: GitFlowTopicFinishStrategy = .squash,
        deleteSource: Bool = true,
        message: String? = nil
    ) -> GitFlowFinishPlan {
        GitFlowFinishPlan(
            topicID: .custom(), topicName: "Ship", sourceBranch: "ship/2.0", targetBranches: targets,
            tagName: tag, createTag: tag != nil, deleteSourceBranch: deleteSource,
            strategy: strategy, commitMessage: message
        )
    }

    private func makeTopic(commits: Int) throws {
        try repository.git("checkout", "-b", "ship/2.0", "main")
        for index in 1...commits {
            try repository.commit("\(index)\n", to: "topic\(index).txt", message: "topic \(index)")
        }
    }

    @discardableResult
    private func startConflictingSquash() async throws -> (mainTip: String, topicTip: String) {
        try repository.git("checkout", "-b", "ship/2.0")
        try repository.commit("topic\n", to: "tracked.txt", message: "topic")
        try repository.git("checkout", "main")
        try repository.commit("main\n", to: "tracked.txt", message: "main")
        try repository.git("checkout", "ship/2.0")
        let tips = (try repository.tip("main"), try repository.tip("ship/2.0"))
        do {
            _ = try await service.finish(plan(tag: "2.0", message: "Ship it"), in: repository.url)
            XCTFail("Expected a conflict")
        } catch {}
        XCTAssertEqual(try repository.currentBranch(), "main")
        return tips
    }

    private func makeLegacyReleaseConflict() throws -> String {
        try repository.git("branch", "develop")
        try repository.git("checkout", "-b", "release/2.0")
        try repository.commit("release\n", to: "tracked.txt", message: "release")
        let sourceTip = try repository.tip("HEAD")
        try repository.git("checkout", "main")
        try repository.commit("main\n", to: "tracked.txt", message: "main")
        XCTAssertThrowsError(try repository.git("merge", "--no-ff", "release/2.0", "-m", "Finish release"))
        return sourceTip
    }

    private func saveCheckpoint(_ data: Data) async throws {
        let url = try await GitFlowRecoveryStore().checkpointURL(in: repository.url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func parents(of ref: String) throws -> [String] {
        try repository.git("rev-list", "--parents", "-n", "1", ref).split(separator: " ").dropFirst().map(String.init)
    }

    private func assertUndoAndRedo(
        _ result: GitFlowFinishResult, targets: [String], before: [String], line: UInt = #line
    ) async throws {
        let executor = GitUndoExecutor()
        let after = try targets.map(repository.tip)
        let source = result.plan.sourceBranch

        // Undo must refuse, and keep the tag, when a target moved.
        try repository.git("checkout", targets[0])
        try repository.git("commit", "--allow-empty", "-m", "moved")
        let moved = try targets.map(repository.tip)
        do {
            try await executor.execute(result.undoOperation, in: repository.url)
            XCTFail("Expected undo to be refused", line: line)
        } catch {}
        XCTAssertEqual(try targets.map(repository.tip), moved, line: line)
        if let tag = result.createdTagName { XCTAssertNoThrow(try repository.tip(tag), line: line) }
        try repository.git("reset", "--hard", after[0])

        // Twice, because redo must leave the state undo expects.
        for _ in 0..<2 {
            try await executor.execute(result.undoOperation, in: repository.url)
            XCTAssertEqual(try targets.map(repository.tip), before, line: line)
            XCTAssertEqual(try repository.tip(source), result.sourceTip, line: line)
            XCTAssertEqual(try repository.currentBranch(), source, line: line)
            if let tag = result.createdTagName { XCTAssertThrowsError(try repository.tip(tag), line: line) }

            try await executor.execute(result.redoOperation, in: repository.url)
            XCTAssertEqual(try targets.map(repository.tip), after, line: line)
            if let tag = result.createdTagName { XCTAssertEqual(try repository.tip(tag), after[0], line: line) }
            if !result.didDeleteSourceBranch {
                XCTAssertEqual(try repository.tip(source), result.finalSourceTip, line: line)
            }
        }
    }

    private func assertFinishFails(
        _ plan: GitFlowFinishPlan, with expected: GitFlowFinishError, line: UInt = #line
    ) async {
        do {
            _ = try await service.finish(plan, in: repository.url)
            XCTFail("Expected finish to fail", line: line)
        } catch {
            XCTAssertEqual(error as? GitFlowFinishError, expected, line: line)
        }
    }

    private func assertResumeFails(with expected: GitFlowFinishError, line: UInt = #line) async {
        do {
            _ = try await service.resumeFinish(in: repository.url)
            XCTFail("Expected resume to fail", line: line)
        } catch {
            XCTAssertEqual(error as? GitFlowFinishError, expected, line: line)
        }
    }

    private func assertNoCheckpoint(line: UInt = #line) async {
        let checkpoint = await GitFlowRecoveryStore().checkpoint(in: repository.url)
        XCTAssertNil(checkpoint, line: line)
    }
}
