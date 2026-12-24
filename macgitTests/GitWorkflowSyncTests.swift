// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

/// Workflow sync with an in-memory cloud. Nothing here uses Firebase.
@MainActor
final class GitWorkflowSyncTests: XCTestCase {
    private var repository: WorkflowTestRepository!
    private var fixture: LocalDataStoreTestFixture!
    private var cloud: InMemoryWorkflowCloud!
    private var isSyncAllowed = true
    private var identity: RepositoryBookmarkIdentity!

    override func setUp() async throws {
        repository = try WorkflowTestRepository()
        fixture = try LocalDataStoreTestFixture()
        try await fixture.store.prepare()
        cloud = InMemoryWorkflowCloud()
        isSyncAllowed = true
        identity = try XCTUnwrap(
            RepositoryBookmarkIdentity.resolve(remoteURLString: "https://github.com/openai/codex.git")
        )
    }

    override func tearDown() async throws {
        repository.remove()
        fixture.cleanup()
    }

    // MARK: - Document

    func testDocumentHasExactKeysAndRoundTrips() throws {
        let document = try GitFlowCloudConfigurationDocument.encode(cloudCopy(custom()), updatedAt: "now")
        XCTAssertEqual(
            Set(document.keys),
            ["schemaVersion", "canonicalKey", "isEnabled", "roleDisplayMode", "definition", "updatedAt"]
        )
        XCTAssertEqual(try GitFlowCloudConfigurationDocument.decode(document), cloudCopy(custom()))
    }

    func testMalformedAndNewerDocumentsAreRejected() throws {
        let valid = try GitFlowCloudConfigurationDocument.encode(cloudCopy(custom()), updatedAt: "now")
        let changes: [(String, Any?)] = [
            ("definition", "{"), ("definition", String(repeating: " ", count: 32_769)),
            ("roleDisplayMode", "invalid"), ("canonicalKey", ""), ("isEnabled", nil),
            ("defaultStartDestination", "newWorktree")
        ]
        for (key, value) in changes {
            var document = valid
            document[key] = value
            XCTAssertThrowsError(try GitFlowCloudConfigurationDocument.decode(document), key) {
                XCTAssertEqual($0 as? GitFlowCloudConfigurationDocumentError, .invalidDocument)
            }
        }
        var newer = valid
        newer["schemaVersion"] = 2
        newer["unknown"] = true
        XCTAssertThrowsError(try GitFlowCloudConfigurationDocument.decode(newer)) {
            XCTAssertEqual($0 as? GitFlowCloudConfigurationDocumentError, .unsupportedVersion(2))
        }
    }

    func testOversizedDefinitionIsNotEncoded() {
        var configuration = custom()
        configuration.baseBranches[0].name = String(repeating: "a", count: 32_768)
        XCTAssertThrowsError(
            try GitFlowCloudConfigurationDocument.encode(cloudCopy(configuration), updatedAt: "now")
        ) { XCTAssertEqual($0 as? GitFlowCloudConfigurationDocumentError, .tooLarge) }
    }

    func testLargestValidWorkflowFitsTheDocument() throws {
        let branch = String(repeating: "\u{1}", count: 254)
        var configuration = GitFlowConfiguration(isEnabled: true)
        configuration.baseBranches = (0..<10).map { GitFlowBaseBranch(id: .custom(), name: branch + "\($0)") }
        let ids = configuration.baseBranches.map(\.id)
        configuration.topicTypes = (0..<12).map { index in
            GitFlowTopicType(
                id: .custom(), name: String(repeating: "n", count: 20) + "\(index)",
                prefix: String(repeating: "p", count: 240) + "\(100 + index)/", color: .purple,
                startBranchID: ids[0], finishTargetIDs: Array(ids.prefix(5)),
                strategy: .mergeNoFastForward, createsTag: true
            )
        }
        try GitFlowPlanner().validate(configuration)
        XCTAssertNoThrow(try GitFlowCloudConfigurationDocument.encode(cloudCopy(configuration), updatedAt: "now"))
    }

    func testLegacyDocumentDecodes() throws {
        var document: [String: Any] = [
            "schemaVersion": 1, "canonicalKey": "key", "isEnabled": true, "mainBranch": "trunk",
            "developBranch": "next", "featurePrefix": "feat/", "bugfixPrefix": "fix/", "releasePrefix": "ship/",
            "hotfixPrefix": "urgent/", "topicFinishStrategy": "rebaseFastForward",
            "createReleaseTagOnFinish": false, "createHotfixTagOnFinish": true, "updatedAt": "now"
        ]
        let decoded = try LegacyGitFlowCloudConfigurationDocument.decode(document)
        XCTAssertEqual(decoded.baseBranches.map(\.name), ["trunk", "next"])
        XCTAssertEqual(decoded.topicTypes.map(\.prefix), ["feat/", "fix/", "ship/", "urgent/"])
        XCTAssertEqual(decoded.topicTypes.map(\.createsTag), [false, false, false, true])
        XCTAssertEqual(decoded.roleDisplayMode, .full)
        document["roleDisplayMode"] = "invalid"
        XCTAssertThrowsError(try LegacyGitFlowCloudConfigurationDocument.decode(document))
    }

    // MARK: - Reconcile

    func testNewCloneAppliesCloudAndKeepsMachinePreferences() async throws {
        cloud.current = cloudCopy(custom())
        let outcome = await reconcile(fallback: GitFlowConfiguration(
            defaultStartDestination: .newWorktree, deleteLocalBranchOnFinish: false
        ))
        let applied = try XCTUnwrap(outcome.configuration)
        XCTAssertEqual(applied.topicTypes, custom().topicTypes)
        XCTAssertEqual(applied.defaultStartDestination, .newWorktree)
        XCTAssertFalse(applied.deleteLocalBranchOnFinish)
        let stored = await localConfiguration()
        XCTAssertEqual(stored, applied)
        XCTAssertNil(cloud.saved)
    }

    func testEditWhileSyncIsOffWinsOverCloud() async throws {
        cloud.current = cloudCopy(GitFlowConfiguration(isEnabled: true))
        isSyncAllowed = false
        let controller = makeController()
        let warning = try await controller.save(custom(), repositoryURL: repository.url, uid: "user")
        XCTAssertNil(warning)
        XCTAssertNil(cloud.saved)

        isSyncAllowed = true
        let outcome = await controller.reconcile(
            repositoryURL: repository.url, fallbackConfiguration: GitFlowConfiguration(), uid: "user"
        )
        XCTAssertNil(outcome.configuration)
        XCTAssertEqual(cloud.saved, cloudCopy(custom()))
    }

    func testFailedUploadStaysLocalAndIsRetried() async throws {
        cloud.saveError = InMemoryWorkflowCloud.Failure()
        let controller = makeController()
        let warning = try await controller.save(custom(), repositoryURL: repository.url, uid: "user")
        XCTAssertNotNil(warning)
        let stored = await localConfiguration()
        XCTAssertEqual(stored, custom())

        cloud.saveError = nil
        await controller.uploadPendingChange(repositoryURL: repository.url, uid: "user")
        XCTAssertEqual(cloud.saved, cloudCopy(custom()))
    }

    func testLegacyCloudCopyIsImportedOnce() async throws {
        try await writeLegacyLocalFile()
        cloud.legacy = cloudCopy(GitFlowConfiguration(isEnabled: true, featurePrefix: "synced/"))
        let controller = makeController()

        let outcome = await controller.reconcile(
            repositoryURL: repository.url, fallbackConfiguration: GitFlowConfiguration(), uid: "user"
        )
        XCTAssertEqual(outcome.configuration?.topicType(.feature)?.prefix, "synced/")
        XCTAssertEqual(outcome.configuration?.defaultStartDestination, .newWorktree)
        XCTAssertNil(outcome.warningMessage)
        XCTAssertEqual(cloud.saved, cloud.legacy)

        // An older app keeps editing its own copy; it no longer reaches this version.
        cloud.legacy = cloudCopy(GitFlowConfiguration(isEnabled: true, featurePrefix: "older/"))
        let second = await controller.reconcile(
            repositoryURL: repository.url, fallbackConfiguration: GitFlowConfiguration(), uid: "user"
        )
        XCTAssertEqual(second.configuration?.topicType(.feature)?.prefix, "synced/")
        XCTAssertEqual(cloud.legacyRequestCount, 1)
    }

    func testFailedImportUploadIsRetriedFromTheLocalCopy() async throws {
        cloud.legacy = cloudCopy(GitFlowConfiguration(isEnabled: true, featurePrefix: "synced/"))
        cloud.saveError = InMemoryWorkflowCloud.Failure()
        let first = await reconcile()
        XCTAssertEqual(first.configuration?.topicType(.feature)?.prefix, "synced/")
        XCTAssertNotNil(first.warningMessage)

        cloud.saveError = nil
        _ = await reconcile()
        XCTAssertEqual(cloud.saved, cloud.legacy)
        XCTAssertEqual(cloud.legacyRequestCount, 1)
    }

    func testSavedCustomWorkflowIsNotReplacedByLegacyCopy() async throws {
        try await GitFlowConfigurationStore().save(custom(), in: repository.url)
        cloud.legacy = cloudCopy(GitFlowConfiguration(isEnabled: true))
        let outcome = await reconcile()
        XCTAssertNil(outcome.configuration)
        XCTAssertEqual(cloud.saved, cloudCopy(custom()))
        XCTAssertEqual(cloud.legacyRequestCount, 0)
    }

    func testNewerCloudWorkflowIsNeitherAppliedNorReplaced() async throws {
        let error = GitFlowCloudConfigurationDocumentError.unsupportedVersion(2)
        cloud.readError = error
        cloud.saveError = error
        let controller = makeController()

        let warning = try await controller.save(custom(), repositoryURL: repository.url, uid: "user")
        XCTAssertEqual(warning?.contains("Update Commit+"), true)
        let outcome = await controller.reconcile(
            repositoryURL: repository.url, fallbackConfiguration: GitFlowConfiguration(), uid: "user"
        )
        XCTAssertNil(outcome.configuration)
        XCTAssertEqual(outcome.warningMessage?.contains("Update Commit+"), true)
        XCTAssertNil(cloud.saved)
        let stored = await localConfiguration()
        XCTAssertEqual(stored, custom())
    }

    func testInvalidCloudWorkflowIsNotApplied() async throws {
        try await GitFlowConfigurationStore().save(custom(), in: repository.url)
        var invalid = GitFlowConfiguration(isEnabled: true)
        invalid.topicTypes[0].startBranchID = .production
        cloud.current = cloudCopy(invalid)
        let outcome = await reconcile()
        XCTAssertNil(outcome.configuration)
        XCTAssertNotNil(outcome.warningMessage)
        let stored = await localConfiguration()
        XCTAssertEqual(stored, custom())
    }

    // MARK: - Helpers

    private func custom() -> GitFlowConfiguration {
        var configuration = GitFlowConfiguration.detected(branches: ["main"])
        configuration.isEnabled = true
        configuration.topicTypes.append(GitFlowTopicType(
            id: GitFlowTopicID(rawValue: "docs"), name: "Docs", prefix: "docs/", color: .teal,
            startBranchID: .main, finishTargetIDs: [.main], strategy: .squash, createsTag: true
        ))
        return configuration
    }

    private func cloudCopy(_ configuration: GitFlowConfiguration) -> GitFlowCloudConfiguration {
        GitFlowCloudConfiguration(configuration: configuration, canonicalKey: identity.canonicalKey)
    }

    private func makeController() -> GitFlowConfigurationSyncController {
        GitFlowConfigurationSyncController(
            cloudStore: cloud,
            identityResolver: FixedIdentityResolver(value: identity),
            dataStore: fixture.store,
            isCloudSyncAllowed: { [unowned self] _ in isSyncAllowed }
        )
    }

    private func reconcile(
        fallback: GitFlowConfiguration = GitFlowConfiguration()
    ) async -> GitFlowConfigurationSyncOutcome {
        await makeController().reconcile(
            repositoryURL: repository.url, fallbackConfiguration: fallback, uid: "user"
        )
    }

    private func localConfiguration() async -> GitFlowConfiguration? {
        await GitFlowConfigurationStore().configuration(in: repository.url)
    }

    private func writeLegacyLocalFile() async throws {
        let url = try await GitFlowConfigurationStore().configurationURL(in: repository.url)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try GitWorkflowLegacyFixtures.configuration.write(to: url)
    }
}

/// `save` only touches the new copy, like the real store; nothing can write the legacy one.
@MainActor
private final class InMemoryWorkflowCloud: GitFlowConfigurationCloudStore {
    struct Failure: Error {}

    var current: GitFlowCloudConfiguration?
    var legacy: GitFlowCloudConfiguration?
    var saved: GitFlowCloudConfiguration?
    var readError: Error?
    var saveError: Error?
    var legacyRequestCount = 0

    func configuration(repositoryID: String, uid: String) async throws -> GitFlowCloudConfiguration? {
        if let readError { throw readError }
        return current
    }

    func legacyConfiguration(repositoryID: String, uid: String) async throws -> GitFlowCloudConfiguration? {
        legacyRequestCount += 1
        return legacy
    }

    func save(_ configuration: GitFlowCloudConfiguration, repositoryID: String, uid: String) async throws {
        if let saveError { throw saveError }
        saved = configuration
        current = configuration
    }
}

private struct FixedIdentityResolver: RepositoryRemoteIdentityResolving {
    let value: RepositoryBookmarkIdentity
    func identity(in repositoryURL: URL) async -> RepositoryBookmarkIdentity? { value }
}
