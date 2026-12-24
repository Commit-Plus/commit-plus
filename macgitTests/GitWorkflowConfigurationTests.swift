// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class GitWorkflowConfigurationTests: XCTestCase {
    private let planner = GitFlowPlanner()

    // MARK: - Conversion

    func testLegacyConfigurationConvertsToEquivalentWorkflow() throws {
        let configuration = try JSONDecoder().decode(
            GitFlowConfiguration.self,
            from: GitWorkflowLegacyFixtures.configuration
        )

        XCTAssertEqual(configuration.schemaVersion, 1)
        XCTAssertTrue(configuration.isEnabled)
        XCTAssertEqual(configuration.roleDisplayMode, .initial)
        XCTAssertEqual(configuration.defaultStartDestination, .newWorktree)
        XCTAssertFalse(configuration.deleteLocalBranchOnFinish)
        XCTAssertTrue(configuration.removeLocalWorktreeOnFinish)
        XCTAssertEqual(configuration.baseBranchNames, ["trunk", "next"])

        func describe(_ topic: GitFlowTopicType) -> String {
            "\(topic.name) \(topic.prefix) \(configuration.startBranch(for: topic)) > "
                + "\(configuration.finishTargets(for: topic).joined(separator: ",")) "
                + "\(topic.strategy.rawValue) \(topic.createsTag)"
        }
        XCTAssertEqual(configuration.topicTypes.map(describe), [
            "Feature feat/ next > next rebaseFastForward false",
            "Bugfix fix/ next > next rebaseFastForward false",
            "Release ship/ next > trunk,next mergeNoFastForward false",
            "Hotfix urgent/ trunk > trunk,next mergeNoFastForward true"
        ])
        XCTAssertNoThrow(try planner.validate(configuration))
    }

    func testCurrentSchemaRoundTrips() throws {
        var configuration = GitFlowConfiguration.detected(branches: ["main", "production"])
        configuration.isEnabled = true
        configuration.topicTypes.append(docs())
        let data = try JSONEncoder().encode(configuration)
        XCTAssertEqual(try JSONDecoder().decode(GitFlowConfiguration.self, from: data), configuration)

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(object["schemaVersion"] as? Int, 2)
        let baseBranches = try XCTUnwrap(object["baseBranches"] as? [[String: String]])
        XCTAssertEqual(baseBranches.first, ["id": "main", "name": "main"])
    }

    func testStoreConvertsOnReadAndWritesOnlyOnSave() async throws {
        let repository = try WorkflowTestRepository()
        defer { repository.remove() }
        let store = GitFlowConfigurationStore()
        let fileURL = try await store.configurationURL(in: repository.url)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try GitWorkflowLegacyFixtures.configuration.write(to: fileURL)

        let loaded = await store.configuration(in: repository.url)
        let configuration = try XCTUnwrap(loaded)
        XCTAssertEqual(try Data(contentsOf: fileURL), GitWorkflowLegacyFixtures.configuration)

        try await store.save(configuration, in: repository.url)
        let reloaded = await store.configuration(in: repository.url)
        XCTAssertEqual(reloaded?.schemaVersion, 2)
        XCTAssertEqual(reloaded, configuration.normalized())
    }

    func testLegacyCheckpointsDecodeToSteps() throws {
        let decoder = JSONDecoder()
        let primary = try decoder.decode(
            GitFlowFinishCheckpoint.self,
            from: GitWorkflowLegacyFixtures.releaseCheckpoint(sourceTip: "s", phase: "primaryMerge")
        )
        XCTAssertEqual(primary.step, .merge)
        XCTAssertEqual(primary.currentTargetBranch, "main")
        XCTAssertEqual(primary.plan.targetBranches, ["main", "develop"])
        XCTAssertEqual(primary.plan.finishMessage, "Finish release 'release/2.0'")
        XCTAssertEqual(primary.plan.tagMessage(for: "2.0"), "Release 2.0")

        let secondary = try decoder.decode(
            GitFlowFinishCheckpoint.self,
            from: GitWorkflowLegacyFixtures.releaseCheckpoint(
                sourceTip: "s",
                targetResults: GitWorkflowLegacyFixtures.targetResult(branch: "main", before: "a", after: "b"),
                phase: "secondaryMerge"
            )
        )
        XCTAssertEqual(secondary.step, .merge)
        XCTAssertEqual(secondary.currentTargetBranch, "develop")

        for (phase, step) in [("topicRebase", GitFlowFinishCheckpoint.Step.rebase), ("topicFastForward", .fastForward)] {
            let checkpoint = try decoder.decode(
                GitFlowFinishCheckpoint.self,
                from: GitWorkflowLegacyFixtures.featureRebaseCheckpoint(sourceTip: "s", targetTip: "t", phase: phase)
            )
            XCTAssertEqual(checkpoint.step, step)
            XCTAssertEqual(checkpoint.plan.strategy, .rebaseFastForward)
            XCTAssertEqual(checkpoint.targetTipBeforeIntegration, "t")
        }
    }

    // MARK: - Templates

    func testSuggestedTemplates() {
        XCTAssertEqual(GitFlowTemplate.suggested(for: ["main", "develop", "production"]), .gitFlow)
        XCTAssertEqual(GitFlowTemplate.suggested(for: ["main", "production"]), .gitLabFlow)

        let gitHub = GitFlowConfiguration.detected(branches: ["master", "topic"])
        XCTAssertFalse(gitHub.isEnabled)
        XCTAssertEqual(gitHub.baseBranchNames, ["master"])
        XCTAssertEqual(gitHub.topicTypes.map(\.strategy), [.squash, .squash])
        XCTAssertEqual(gitHub.topicTypes.map(gitHub.finishTargets(for:)), [["master"], ["master"]])
    }

    func testApplyingTemplateKeepsPreferences() throws {
        for template in GitFlowTemplate.allCases {
            var configuration = GitFlowConfiguration(
                roleDisplayMode: .hidden, isEnabled: true,
                defaultStartDestination: .newWorktree, deleteLocalBranchOnFinish: false
            )
            template.apply(to: &configuration, mainBranch: "trunk")
            XCTAssertEqual(configuration.baseBranchNames.first, "trunk")
            XCTAssertEqual(configuration.roleDisplayMode, .hidden)
            XCTAssertEqual(configuration.defaultStartDestination, .newWorktree)
            XCTAssertFalse(configuration.deleteLocalBranchOnFinish)
            XCTAssertNoThrow(try planner.validate(configuration), template.displayName)
        }

        var gitLab = GitFlowConfiguration()
        GitFlowTemplate.gitLabFlow.apply(to: &gitLab, mainBranch: "main")
        XCTAssertEqual(gitLab.baseBranchNames, ["main", "production"])
        XCTAssertEqual(gitLab.topicTypes.map(\.strategy), [.mergeNoFastForward, .mergeNoFastForward])
    }

    // MARK: - Validation and lookup

    func testRenamingBaseBranchKeepsReferences() throws {
        var configuration = GitFlowConfiguration(isEnabled: true)
        configuration.baseBranches[1].name = "next"
        let start = try planner.startPlan(topicID: .feature, topicName: "x", configuration: configuration)
        XCTAssertEqual(start.baseBranch, "next")
        let finish = try planner.finishPlan(
            topicID: .hotfix, currentBranch: "hotfix/1", configuration: configuration
        )
        XCTAssertEqual(finish.targetBranches, ["main", "next"])
        XCTAssertEqual(configuration.topicTypes(using: .develop).count, 4)
        XCTAssertEqual(configuration.topicTypes(using: .main).map(\.name), ["Release", "Hotfix"])
    }

    func testInvalidWorkflowsAreRejected() {
        assertInvalid("at least one base branch") { $0.baseBranches = [] }
        assertInvalid("too many base branches") {
            $0.baseBranches += (0..<9).map { GitFlowBaseBranch(id: .custom(), name: "b\($0)") }
        }
        assertInvalid("unselected base branch") { $0.baseBranches.append(GitFlowBaseBranch(id: .custom(), name: " ")) }
        assertInvalid("duplicate base branch", mentions: "main") {
            $0.baseBranches.append(GitFlowBaseBranch(id: .custom(), name: "main"))
        }
        assertInvalid("no topic types") { $0.topicTypes = [] }
        assertInvalid("too many topic types") { configuration in
            configuration.topicTypes = (0..<13).map { self.docs(name: "T\($0)", prefix: "t\($0)/") }
        }
        assertInvalid("empty topic name") { $0.topicTypes[0].name = "" }
        assertInvalid("long topic name") { $0.topicTypes[0].name = String(repeating: "a", count: 25) }
        assertInvalid("duplicate topic name", mentions: "Bugfix") { $0.topicTypes[0].name = "bugfix" }
        assertInvalid("empty prefix", mentions: "prefix") { $0.topicTypes[0].prefix = "" }
        assertInvalid("duplicate prefix", mentions: "unique") { $0.topicTypes[0].prefix = "bugfix" }
        assertInvalid("overlapping prefix", mentions: "overlap") { $0.topicTypes[0].prefix = "bugfix/a/" }
        assertInvalid("unknown start branch", mentions: "Feature") { $0.topicTypes[0].startBranchID = .production }
        assertInvalid("no targets", mentions: "Feature") { $0.topicTypes[0].finishTargetIDs = [] }
        assertInvalid("unknown target", mentions: "Feature") { $0.topicTypes[0].finishTargetIDs = [.production] }
        assertInvalid("repeated target", mentions: "Feature") { $0.topicTypes[0].finishTargetIDs = [.main, .main] }
        for strategy in [GitFlowTopicFinishStrategy.squash, .rebaseFastForward] {
            assertInvalid("several targets", mentions: "Only merge commits") {
                $0.topicTypes[2].strategy = strategy
            }
        }
    }

    func testRepositoryValidationNamesMissingBranchAndBadPrefix() async throws {
        let repository = try WorkflowTestRepository()
        defer { repository.remove() }
        var configuration = GitFlowConfiguration.detected(branches: ["main"])
        configuration.isEnabled = true
        try await planner.validate(configuration, in: repository.url)

        var badPrefix = configuration
        badPrefix.topicTypes[0].prefix = "a..b/"
        await assertRepositoryInvalid(badPrefix, in: repository, mentions: "Feature")

        configuration.baseBranches.append(GitFlowBaseBranch(id: .custom(), name: "missing"))
        await assertRepositoryInvalid(configuration, in: repository, mentions: "missing")
    }

    func testUnknownTopicTypeIsReported() {
        let configuration = GitFlowConfiguration(isEnabled: true)
        XCTAssertThrowsError(
            try planner.startPlan(topicID: .custom(), topicName: "x", configuration: configuration)
        ) { XCTAssertEqual($0 as? GitFlowPlannerError, .unknownTopicType) }
    }

    // MARK: - Helpers

    private func docs(name: String = "Docs", prefix: String = "docs/") -> GitFlowTopicType {
        GitFlowTopicType(
            id: .custom(), name: name, prefix: prefix, color: .teal,
            startBranchID: .main, finishTargetIDs: [.main], strategy: .squash, createsTag: true
        )
    }

    private func assertInvalid(
        _ reason: String,
        mentions text: String = "",
        line: UInt = #line,
        change: (inout GitFlowConfiguration) -> Void
    ) {
        var configuration = GitFlowConfiguration(isEnabled: true)
        change(&configuration)
        XCTAssertThrowsError(try planner.validate(configuration), reason, line: line) { error in
            if !text.isEmpty {
                XCTAssertTrue(error.localizedDescription.contains(text), error.localizedDescription, line: line)
            }
        }
    }

    private func assertRepositoryInvalid(
        _ configuration: GitFlowConfiguration,
        in repository: WorkflowTestRepository,
        mentions text: String,
        line: UInt = #line
    ) async {
        do {
            try await planner.validate(configuration, in: repository.url)
            XCTFail("Expected validation to fail", line: line)
        } catch {
            XCTAssertTrue(error.localizedDescription.contains(text), error.localizedDescription, line: line)
        }
    }
}
