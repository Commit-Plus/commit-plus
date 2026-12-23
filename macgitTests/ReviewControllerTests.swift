// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

@MainActor
final class ReviewControllerTests: XCTestCase {
    private var root: URL!
    private var repo: URL!
    private var savedEnvironment: [String: String?] = [:]
    private var defaultsSuite = ""
    private var undoManager: GitUndoManager!
    private var upgradeRequests = 0

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-review-controller-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let emptyConfig = root.appendingPathComponent("empty-gitconfig")
        try Data().write(to: emptyConfig)
        for (key, value) in ["GIT_CONFIG_GLOBAL": emptyConfig.path, "GIT_CONFIG_NOSYSTEM": "1"] {
            savedEnvironment[key] = ProcessInfo.processInfo.environment[key]
            setenv(key, value, 1)
        }
        repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defaultsSuite = "ReviewControllerTests.\(UUID().uuidString)"
        undoManager = GitUndoManager()
        upgradeRequests = 0
        try initRepo()
    }

    override func tearDown() async throws {
        for (key, value) in savedEnvironment {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = repo
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = root.appendingPathComponent("empty-gitconfig").path
        task.environment = environment
        let out = Pipe()
        task.standardOutput = out
        task.standardError = Pipe()
        try task.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw GitError.commandFailed("git \(arguments.joined(separator: " "))") }
        return String(decoding: data, as: UTF8.self)
    }

    private func initRepo() throws {
        try git(["init", "-b", "main"])
        try git(["config", "user.name", "Review Tests"])
        try git(["config", "user.email", "review@example.com"])
        try git(["config", "commit.gpgsign", "false"])
        try write(lines(40), "multi.txt")
        try write("one\ntwo\nthree\n", "plain.txt")
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
    }

    private func lines(_ count: Int, replacing: [Int: String] = [:]) -> String {
        (1...count).map { replacing[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func write(_ text: String, _ path: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }

    private func threeHunkChange() throws {
        try write(lines(40, replacing: [3: "changed 3", 20: "changed 20", 37: "changed 37"]), "multi.txt")
    }

    private func makeAI(
        availability: AIProviderAvailability = .available, provider: ReviewStubProvider? = nil
    ) async -> (AIProviderController, ReviewStubProvider) {
        let stub = provider ?? ReviewStubProvider(availability: availability)
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let controller = AIProviderController(
            registry: AIProviderRegistry(providers: [stub]),
            snapshotLoader: ReviewStubLoader(),
            defaults: defaults
        )
        await controller.refreshAvailability()
        return (controller, stub)
    }

    private func makeController(
        allowed: Bool = true, ai: AIProviderController? = nil, scope: ReviewScope = .uncommitted,
        authorizeCommit: @escaping () async -> Bool = { true }
    ) async -> ReviewController {
        let aiController: AIProviderController
        if let ai { aiController = ai } else { aiController = await makeAI().0 }
        return ReviewController(
            repositoryURL: repo, scope: scope, undoManager: undoManager, aiProviderController: aiController,
            ruleStore: ReviewRiskRuleStore(defaults: UserDefaults(suiteName: defaultsSuite)!),
            reloadDelay: 0.05, startsWatcher: false,
            isPlanAllowed: { allowed }, authorizeCommit: authorizeCommit, onRequireUpgrade: { [unowned self] in upgradeRequests += 1 }
        )
    }

    private func hunkIDs(_ controller: ReviewController, _ path: String = "multi.txt") -> [String] {
        controller.snapshot?.file(at: path)?.units.map(\.id) ?? []
    }

    // MARK: - Loading

    func testLoadPublishesAndSelectsTheFirstFile() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        XCTAssertEqual(controller.files.map(\.path), ["multi.txt"])
        XCTAssertEqual(controller.selectedFilePath, "multi.txt")
        XCTAssertEqual(controller.selectedUnitID, hunkIDs(controller).first)
        XCTAssertEqual(controller.totalCount, 3)
        XCTAssertEqual(controller.publishCount, 1)
    }

    func testReloadKeepsSelectionAndDoesNotRepublishUnchangedReviews() async throws {
        try threeHunkChange()
        try write("one\nTWO\nthree\n", "plain.txt")
        let controller = await makeController()
        await controller.reload()
        let second = hunkIDs(controller)[1]
        controller.selectUnit(second)
        await controller.reload()
        XCTAssertEqual(controller.publishCount, 1, "an identical review is not published again")

        try write("one\nTWO\nthree\nfour\n", "plain.txt")
        await controller.reload()
        XCTAssertEqual(controller.publishCount, 2)
        XCTAssertEqual(controller.selectedUnitID, second)
        XCTAssertEqual(controller.selectedFilePath, "multi.txt")
    }

    func testSelectionMovesToANeighbourWhenItsFileDisappears() async throws {
        try threeHunkChange()
        try write("one\nTWO\nthree\n", "plain.txt")
        let controller = await makeController()
        await controller.reload()
        controller.selectFile("multi.txt")
        try write(lines(40), "multi.txt")
        await controller.reload()
        XCTAssertEqual(controller.selectedFilePath, "plain.txt")
    }

    func testStaleLoadIsDropped() async throws {
        try threeHunkChange()
        let controller = await makeController()
        let task = Task { await controller.reload() }
        await Task.yield()
        controller.stop()
        await task.value
        XCTAssertNil(controller.snapshot)
        XCTAssertEqual(controller.publishCount, 0)
    }

    func testRepositoryNotificationsReloadOnlyForThisWorktree() async throws {
        let controller = await makeController()
        controller.start()
        defer { controller.stop() }
        for _ in 0..<100 where controller.snapshot == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(controller.snapshot)
        try await Task.sleep(for: .milliseconds(200))
        let before = controller.publishCount

        try threeHunkChange()
        NotificationCenter.default.post(
            name: .repositoryDidChange, object: nil,
            userInfo: ["repositoryURL": URL(fileURLWithPath: "/tmp/other-worktree")]
        )
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(controller.publishCount, before)

        NotificationCenter.default.post(name: .repositoryDidChange, object: nil, userInfo: ["repositoryURL": repo!])
        NotificationCenter.default.post(name: .repositoryLocalStateDidRefresh, object: nil, userInfo: ["repositoryURL": repo!])
        for _ in 0..<60 where controller.publishCount == before { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertEqual(controller.totalCount, 3)
        XCTAssertEqual(controller.publishCount, before + 1, "coalesced into one published reload")
    }

    // MARK: - Actions

    func testAcceptRegistersUndoMarksReviewedAndUpdatesState() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let ids = hunkIDs(controller)
        await controller.accept(unit: ids[1])
        XCTAssertEqual(undoManager.undoStack.count, 1)
        XCTAssertEqual(controller.snapshot?.acceptedUnitIDs, [ids[1]])
        XCTAssertTrue(controller.reviewedIDs.contains(ids[1]))
        XCTAssertNil(controller.banner)
        XCTAssertTrue(try git(["diff", "--cached", "--stat"]).contains("multi.txt"))

        let entry = try XCTUnwrap(undoManager.popForUndo())
        try await GitUndoExecutor().execute(entry.undoOperation, in: repo)
        await controller.reload()
        XCTAssertEqual(controller.snapshot?.acceptedUnitIDs, [])
    }

    func testRejectRemovesTheChangeAndRegistersUndo() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        await controller.reject(unit: hunkIDs(controller)[0])
        XCTAssertEqual(undoManager.undoStack.count, 1)
        XCTAssertEqual(try read("multi.txt"), lines(40, replacing: [20: "changed 20", 37: "changed 37"]))
        XCTAssertEqual(controller.totalCount, 2)

        let entry = try XCTUnwrap(undoManager.popForUndo())
        try await GitUndoExecutor().execute(entry.undoOperation, in: repo)
        XCTAssertEqual(try read("multi.txt"), lines(40, replacing: [3: "changed 3", 20: "changed 20", 37: "changed 37"]))
    }

    func testAFailedActionShowsTheErrorAndRegistersNoUndo() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let unit = hunkIDs(controller)[0]
        try write(lines(40, replacing: [3: "someone else", 20: "changed 20", 37: "changed 37"]), "multi.txt")
        await controller.reject(unit: unit)
        XCTAssertEqual(undoManager.undoStack.count, 0)
        guard case .error = controller.banner else { return XCTFail("expected an error banner") }
    }

    func testPlanGateBlocksMutationsAndAsksToUpgrade() async throws {
        try threeHunkChange()
        let controller = await makeController(allowed: false)
        await controller.reload()
        await controller.accept(unit: hunkIDs(controller)[0])
        await controller.reject(unit: hunkIDs(controller)[0])
        _ = await controller.createCommits()
        XCTAssertEqual(upgradeRequests, 3)
        XCTAssertEqual(undoManager.undoStack.count, 0)
        XCTAssertEqual(try git(["diff", "--cached", "--stat"]), "")
    }

    func testBranchScopeIsReadOnly() async throws {
        try git(["checkout", "-q", "-b", "topic"])
        try threeHunkChange()
        try git(["commit", "-qam", "topic change"])
        let controller = await makeController(scope: .branch(base: "main"))
        await controller.reload()
        XCTAssertEqual(controller.totalCount, 3)
        await controller.accept(unit: hunkIDs(controller)[0])
        XCTAssertEqual(undoManager.undoStack.count, 0)
        guard case .error = controller.banner else { return XCTFail("expected a read-only error") }
    }

    // MARK: - Reviewed marks

    func testReviewedMarksPersistAndAreRestoredByANewController() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let ids = hunkIDs(controller)
        await controller.setReviewed([ids[0], ids[2]], reviewed: true)
        XCTAssertEqual(controller.reviewedCount, 2)

        let again = await makeController()
        await again.reload()
        XCTAssertEqual(again.reviewedIDs, [ids[0], ids[2]])
    }

    func testReviewedMarksOfVanishedChangesArePruned() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let ids = hunkIDs(controller)
        await controller.setReviewed(Set(ids), reviewed: true)
        try write(lines(40, replacing: [3: "changed 3"]), "multi.txt")
        await controller.reload()
        await controller.flushPersistence()
        XCTAssertEqual(controller.reviewedIDs, [ids[0]])
        let store = ReviewStateStore(gitDirectory: repo.appendingPathComponent(".git"))
        XCTAssertEqual(store.reviewedUnitIDs(scope: .uncommitted), [ids[0]])
    }

    func testNextUnreviewedSkipsReviewedChangesAndWraps() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let ids = hunkIDs(controller)
        await controller.setReviewed([ids[0], ids[1]], reviewed: true)
        controller.selectUnit(ids[0])
        XCTAssertTrue(controller.goToNextUnreviewed())
        XCTAssertEqual(controller.selectedUnitID, ids[2])
        await controller.setReviewed([ids[2]], reviewed: true)
        XCTAssertFalse(controller.goToNextUnreviewed())
    }

    // MARK: - Split plan

    func testPlanStartsWithTheAcceptedUnits() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        XCTAssertTrue(controller.groups.isEmpty)
        XCTAssertEqual(controller.unassignedUnitIDs.count, 3)

        let ids = hunkIDs(controller)
        await controller.accept(unit: ids[0])
        controller.stop()
        let fresh = await makeController()
        await fresh.reload()
        fresh.startPlanIfNeeded()
        XCTAssertEqual(fresh.groups.count, 1)
        XCTAssertEqual(fresh.groups[0].unitIDs, [ids[0]])
        XCTAssertFalse(fresh.planIsEdited)
    }

    func testPlanEditingMovesDeletesAndReorders() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        let ids = hunkIDs(controller)
        let first = controller.addGroup(message: "first")
        let second = controller.addGroup(message: "second")
        XCTAssertTrue(controller.planIsEdited)
        controller.move(units: [ids[0], ids[1]], to: first)
        controller.move(units: [ids[1]], to: second)
        XCTAssertEqual(controller.groups[0].unitIDs, [ids[0]])
        XCTAssertEqual(controller.groups[1].unitIDs, [ids[1]])
        XCTAssertEqual(controller.unassignedUnitIDs, [ids[2]])

        controller.moveGroup(second, by: -1)
        XCTAssertEqual(controller.groups.map(\.id), [second, first])
        controller.moveGroup(second, by: -1)
        XCTAssertEqual(controller.groups.map(\.id), [second, first], "cannot move past the top")

        controller.deleteGroup(first)
        XCTAssertEqual(Set(controller.unassignedUnitIDs), [ids[0], ids[2]])
        controller.move(units: ["missing"], to: second)
        XCTAssertEqual(controller.groups[0].unitIDs, [ids[1]])
        XCTAssertEqual(controller.splitSummary, ReviewController.SplitSummary(commitCount: 1, unassignedCount: 2))
    }

    func testPlanKeepsAssignmentsByIDAndReportsVanishedChanges() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        let ids = hunkIDs(controller)
        let group = controller.addGroup(message: "everything")
        controller.move(units: ids, to: group)

        try write(lines(40, replacing: [3: "changed 3", 37: "changed 37"]), "multi.txt")
        await controller.reload()
        XCTAssertEqual(controller.groups[0].unitIDs, [ids[0], ids[2]])
        guard case .info(let text) = controller.banner else { return XCTFail("expected a notice") }
        XCTAssertTrue(text.contains("1 change"), text)
        XCTAssertEqual(controller.groups[0].message, "everything")
    }

    func testSuccessfulSplitCreatesCommitsRegistersUndoAndClearsThePlan() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        let ids = hunkIDs(controller)
        let a = controller.addGroup(message: "Change the top")
        let b = controller.addGroup(message: "Change the rest")
        controller.move(units: [ids[0]], to: a)
        controller.move(units: [ids[1], ids[2]], to: b)

        let created = await controller.createCommits()
        XCTAssertEqual(created, 2)
        XCTAssertTrue(controller.groups.isEmpty)
        XCTAssertFalse(controller.planIsEdited)
        XCTAssertEqual(undoManager.undoStack.count, 1)
        XCTAssertEqual(try git(["log", "--format=%s", "-2"]), "Change the rest\nChange the top\n")
        XCTAssertEqual(controller.totalCount, 0, "everything was committed")
    }

    func testSplitStopsWhenTheProtectedBranchCheckIsDeclined() async throws {
        try threeHunkChange()
        let controller = await makeController(authorizeCommit: { false })
        await controller.reload()
        let head = try git(["rev-parse", "HEAD"])
        controller.startPlanIfNeeded()
        let group = controller.addGroup(message: "one")
        controller.move(units: hunkIDs(controller), to: group)
        let created = await controller.createCommits()
        XCTAssertEqual(created, 0)
        XCTAssertEqual(try git(["rev-parse", "HEAD"]), head)
        XCTAssertEqual(controller.groups.count, 1)
        XCTAssertFalse(controller.isBusy)
    }

    func testMarksStayWithTheirScopeWhenTheScopeChangesAtOnce() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        let ids = Set(hunkIDs(controller))
        async let marking: Void = controller.setReviewed(ids, reviewed: true)
        await Task.yield()
        controller.setScope(.branch(base: "main"))
        await marking
        await controller.flushPersistence()
        let again = await makeController()
        await again.reload()
        XCTAssertEqual(again.reviewedIDs, ids)
    }

    func testFindingsOfANewFileAreShownWithTheFile() async throws {
        try write("let key = \"AKIAABCDEFGHIJKLMNOP\"\n", "New.swift")
        let controller = await makeController()
        await controller.reload()
        XCTAssertTrue(controller.fileLevelFindings("New.swift").contains { $0.ruleID == "builtin.secrets" })
    }

    func testSplitNeedsMessagesAndAssignedChanges() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        let created0 = await controller.createCommits()
        XCTAssertEqual(created0, 0)
        let group = controller.addGroup()
        controller.move(units: hunkIDs(controller), to: group)
        let created1 = await controller.createCommits()
        XCTAssertEqual(created1, 0)
        guard case .error(let text) = controller.banner else { return XCTFail("expected an error") }
        XCTAssertTrue(text.contains("message"))
        XCTAssertEqual(try git(["rev-list", "--count", "HEAD"]), "1\n")
    }

    func testGroupingReplacesThePlanAndResetsTheEditedFlag() async throws {
        try threeHunkChange()
        try write("one\nTWO\nthree\n", "plain.txt")
        try write("# docs\n", "README.md")
        let controller = await makeController()
        await controller.reload()
        controller.startPlanIfNeeded()
        _ = controller.addGroup(message: "mine")
        XCTAssertTrue(controller.planIsEdited)
        controller.groupByKind()
        XCTAssertFalse(controller.planIsEdited)
        XCTAssertFalse(controller.groups.isEmpty)
        XCTAssertFalse(controller.groups.contains { $0.message == "mine" })
        XCTAssertEqual(Set(controller.groups.flatMap(\.unitIDs)).count, controller.totalCount)
    }

    // MARK: - AI

    func testWithheldSecretsAreNotSentAndAreReported() async throws {
        try write("config = 1\nkey = AKIAABCDEFGHIJKLMNOP\n", "secrets.txt")
        try threeHunkChange()
        let (ai, stub) = await makeAI()
        let controller = await makeController(ai: ai)
        await controller.reload()
        await controller.summarizeChanges()
        let request = try XCTUnwrap(stub.lastRepositoryRequest)
        XCTAssertFalse(request.toolResult.content.contains("AKIAABCDEFGHIJKLMNOP"))
        XCTAssertTrue(request.toolResult.content.contains("changed 20"))
        XCTAssertTrue(try XCTUnwrap(controller.aiPanel?.notice).contains("may contain secrets"))
        XCTAssertEqual(controller.aiPanel?.text, "Stub answer")
        XCTAssertFalse(controller.aiPanel?.isRunning ?? true)
    }

    func testNothingIsSentWhenEverythingIsWithheld() async throws {
        try git(["rm", "-q", "-r", "--cached", "."])
        try git(["commit", "-qm", "empty"])
        try FileManager.default.removeItem(at: repo.appendingPathComponent("multi.txt"))
        try FileManager.default.removeItem(at: repo.appendingPathComponent("plain.txt"))
        try write("key = AKIAABCDEFGHIJKLMNOP\n", "only.txt")
        let (ai, stub) = await makeAI()
        let controller = await makeController(ai: ai)
        await controller.reload()
        await controller.summarizeChanges()
        XCTAssertNil(stub.lastRepositoryRequest)
        XCTAssertNotNil(controller.aiPanel?.error)
    }

    func testNoProviderDisablesAIAndExplainsWhy() async throws {
        try threeHunkChange()
        let (ai, stub) = await makeAI(availability: .unavailable("Sign in to use AI"))
        let controller = await makeController(ai: ai)
        await controller.reload()
        XCTAssertEqual(controller.aiUnavailableReason, "Sign in to use AI")
        await controller.summarizeChanges()
        await controller.suggestGroups()
        await controller.explain(unit: hunkIDs(controller)[0])
        XCTAssertNil(stub.lastRepositoryRequest)
        XCTAssertNil(controller.aiPanel)
        guard case .error(let text) = controller.banner else { return XCTFail("expected an error") }
        XCTAssertEqual(text, "Sign in to use AI")
    }

    func testSuggestedGroupsUseTheGroupingToolAndFillThePlan() async throws {
        try threeHunkChange()
        let stub = ReviewStubProvider(answer: #"{"groups":[{"title":"Top change","units":[1]},{"title":"The rest","units":[2,3]}]}"#)
        let (ai, _) = await makeAI(provider: stub)
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startPlanIfNeeded()
        _ = controller.addGroup(message: "old")
        await controller.suggestGroups()
        XCTAssertEqual(stub.lastRepositoryRequest?.toolResult.toolName, RepositoryAIRequest.groupSuggestionToolName)
        XCTAssertEqual(controller.groups.map(\.message), ["Top change", "The rest"])
        XCTAssertEqual(controller.groups.map { $0.unitIDs.count }, [1, 2])
        XCTAssertFalse(controller.planIsEdited)
    }

    func testSuggestionsDoNotReplaceAPlanChangedWhileWaiting() async throws {
        try threeHunkChange()
        let stub = ReviewStubProvider(
            answer: #"{"groups":[{"title":"From AI","units":[1,2,3]}]}"#, delay: .milliseconds(300)
        )
        let (ai, _) = await makeAI(provider: stub)
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startPlanIfNeeded()
        controller.startAI { await $0.suggestGroups() }
        try await Task.sleep(for: .milliseconds(50))
        let mine = controller.addGroup(message: "Written while waiting")
        await controller.waitForAI()
        XCTAssertEqual(controller.groups.map(\.id), [mine])
        let pending = try XCTUnwrap(controller.pendingSuggestions)

        controller.dismissPendingSuggestions()
        XCTAssertEqual(controller.groups.map(\.message), ["Written while waiting"])
        controller.replacePlan(with: pending)
        XCTAssertEqual(controller.groups.map(\.message), ["From AI"])
        XCTAssertNil(controller.pendingSuggestions)
        XCTAssertEqual(controller.aiPanel?.text, "Suggested 1 commit. Review the plan on the left.")
    }

    func testFailedRefreshIsReportedAndClearedByTheNextLoad() async throws {
        try threeHunkChange()
        let controller = await makeController()
        await controller.reload()
        XCTAssertNil(controller.loadError)
        // A review cannot be read while the index has conflicts.
        try git(["checkout", "-b", "other"])
        try git(["commit", "-am", "other"])
        try git(["checkout", "main"])
        try write(lines(40, replacing: [3: "main 3"]), "multi.txt")
        try git(["commit", "-am", "main"])
        _ = try? git(["merge", "other"])
        await controller.reload()
        XCTAssertNotNil(controller.loadError)
        XCTAssertNotNil(controller.snapshot)
        try git(["merge", "--abort"])
        try write(lines(40, replacing: [3: "again"]), "multi.txt")
        await controller.reload()
        XCTAssertNil(controller.loadError)
    }

    func testRejectingOneOfTwoIdenticalHunksDoesNotMarkTheOther() async throws {
        func text(_ marker: String) -> String {
            let block = ["same a", "same b", "same c", marker, "same d", "same e", "same f"]
            return (block + (1...12).map { "middle \($0)" } + block).joined(separator: "\n") + "\n"
        }
        try write(text("old"), "twins.txt")
        try git(["add", "."])
        try git(["commit", "-m", "twins"])
        try write(text("new"), "twins.txt")
        let controller = await makeController()
        await controller.reload()
        let ids = hunkIDs(controller, "twins.txt")
        XCTAssertEqual(Set(ids).count, 2)
        await controller.setReviewed([ids[0]], reviewed: true)
        controller.startPlanIfNeeded()
        let group = controller.addGroup(message: "first")
        controller.move(units: [ids[0]], to: group)

        await controller.reject(unit: ids[0])
        let left = hunkIDs(controller, "twins.txt")
        XCTAssertEqual(left.count, 1)
        XCTAssertFalse(controller.reviewedIDs.contains(left[0]))
        XCTAssertEqual(controller.unassignedUnitIDs, left)
    }

    func testUnreadableGroupSuggestionsLeaveThePlanAlone() async throws {
        try threeHunkChange()
        let stub = ReviewStubProvider(answer: "I could not do that")
        let (ai, _) = await makeAI(provider: stub)
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startPlanIfNeeded()
        let group = controller.addGroup(message: "mine")
        await controller.suggestGroups()
        XCTAssertEqual(controller.groups.map(\.id), [group])
        XCTAssertNotNil(controller.aiPanel?.error)
    }

    func testWriteMessagesFillsOnlyEmptyOnes() async throws {
        try threeHunkChange()
        let (ai, stub) = await makeAI()
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startPlanIfNeeded()
        let ids = hunkIDs(controller)
        let kept = controller.addGroup(message: "Keep my words")
        let empty = controller.addGroup()
        controller.move(units: [ids[0]], to: kept)
        controller.move(units: [ids[1], ids[2]], to: empty)
        await controller.writeMessages()
        XCTAssertEqual(controller.groups[0].message, "Keep my words")
        XCTAssertEqual(controller.groups[1].message, "Stub subject\n\nStub body")
        XCTAssertEqual(stub.commitMessageRequests, 1)
    }

    func testOnlyOneAITaskRunsAtATime() async throws {
        try threeHunkChange()
        let stub = ReviewStubProvider(delay: .milliseconds(300))
        let (ai, _) = await makeAI(provider: stub)
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startAI { await $0.summarizeChanges() }
        controller.startAI { await $0.summarizeChanges() }
        await controller.waitForAI()
        XCTAssertEqual(stub.repositoryRequests, 1)
    }

    func testStopCancelsTheRunningTask() async throws {
        try threeHunkChange()
        let stub = ReviewStubProvider(delay: .seconds(5))
        let (ai, _) = await makeAI(provider: stub)
        let controller = await makeController(ai: ai)
        await controller.reload()
        controller.startAI { await $0.summarizeChanges() }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(controller.isAIRunning)
        controller.stopAI()
        await controller.waitForAI()
        XCTAssertFalse(controller.isAIRunning)
        XCTAssertEqual(controller.aiPanel?.isRunning, false)
        XCTAssertNil(controller.aiPanel?.error)
    }

    func testRiskRuleChangesReachTheController() async throws {
        try write(lines(40, replacing: [3: "let secret = \"abcdefghijkl\""]), "multi.txt")
        let controller = await makeController()
        await controller.reload()
        let before = controller.findings.count
        var rules = controller.riskRules
        rules.append(ReviewRiskRule(id: "custom.any", name: "Anything", detail: "Everything", severity: .low, trigger: .anyChange))
        try controller.saveRiskRules(rules)
        await controller.reevaluateRisks()
        XCTAssertGreaterThan(controller.findings.count, before)
        XCTAssertTrue(controller.findings.contains { $0.ruleID == "custom.any" })
    }
}

// MARK: - Stubs

private final class ReviewStubProvider: CommitMessageAIProvider, @unchecked Sendable {
    let descriptor = AIProviderDescriptor(
        id: .appleIntelligence, displayName: "Stub AI", systemImage: "sparkles", detail: "Test",
        dataProcessing: .onDevice, billing: .none, requiresProToConfigureAPIKey: false,
        defaultModel: nil, inputCharacterBudget: 20_000, isImplemented: true
    )

    private let lock = NSLock()
    private let state: AIProviderAvailability
    private let answer: String
    private let delay: Duration?
    private var _lastRequest: RepositoryAIRequest?
    private var _repositoryRequests = 0
    private var _commitMessageRequests = 0

    init(availability: AIProviderAvailability = .available, answer: String = "Stub answer", delay: Duration? = nil) {
        state = availability
        self.answer = answer
        self.delay = delay
    }

    var lastRepositoryRequest: RepositoryAIRequest? { lock.withLock { _lastRequest } }
    var repositoryRequests: Int { lock.withLock { _repositoryRequests } }
    var commitMessageRequests: Int { lock.withLock { _commitMessageRequests } }

    func availability() async -> AIProviderAvailability { state }

    func generateCommitMessage(request: CommitMessageGenerationRequest) async throws -> GeneratedCommitMessage {
        lock.withLock { _commitMessageRequests += 1 }
        return GeneratedCommitMessage(subject: "Stub subject", body: "Stub body")
    }

    func generateRepositoryResponse(request: RepositoryAIRequest) async throws -> RepositoryAIAnswer {
        lock.withLock {
            _lastRequest = request
            _repositoryRequests += 1
        }
        if let delay { try await Task.sleep(for: delay) }
        return RepositoryAIAnswer(text: answer)
    }
}

private actor ReviewStubLoader: CommitChangeSnapshotLoading {
    func commitChangeSnapshot(in repositoryURL: URL, source: CommitChangeSource, characterBudget: Int) async throws -> CommitChangeSnapshot {
        CommitChangeSnapshot(fingerprint: "x", context: "", isTruncated: false)
    }

    func changesFingerprint(in repositoryURL: URL, source: CommitChangeSource) async throws -> String { "x" }
}
