// SPDX-License-Identifier: AGPL-3.0-or-later
import Darwin
import XCTest
@testable import macgit

@MainActor
final class AgentRequestCoordinatorIntegrationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []
    private var suiteNames: [String] = []

    override func tearDownWithError() throws {
        for dir in temporaryDirectories {
            try? FileManager.default.removeItem(at: dir)
        }
        temporaryDirectories.removeAll()
        for suite in suiteNames {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        suiteNames.removeAll()
    }

    // MARK: - Commit & Undo by same session

    func testCommitAndUndoBySameSessionWithAttribution() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let syncState = SyncState()
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)

        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: syncState,
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .allowed }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        try "staged change\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)

        let session = AgentSessionIdentity(id: "sess-1", displayName: "Claude Code", label: "Claude Code session 14:05")
        let commitResponse = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .commit,
            message: "Agent commit"
        ))

        XCTAssertTrue(commitResponse.ok, commitResponse.error ?? "")
        let headAfter = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        XCTAssertNotEqual(headAfter, headBefore)
        XCTAssertEqual(commitResponse.structured?["commit_hash"]?.stringValue, headAfter)
        XCTAssertEqual(undoManager.undoTitle, "Undo Claude Code: Commit")

        // Verify audit entry recorded with agent origin and session label.
        let auditSummaries = await RepositoryActionAuditStore.shared.summaries(repositoryPath: repoURL.standardizedFileURL.path)
        let commitAudit = try XCTUnwrap(auditSummaries.first { $0.title == "Commit" })
        XCTAssertEqual(commitAudit.origin, .agent)
        XCTAssertEqual(commitAudit.actorName, "Claude Code session 14:05")

        // Undo by the same session succeeds and restores HEAD.
        let undoResponse = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .undoLast
        ))
        XCTAssertTrue(undoResponse.ok, undoResponse.error ?? "")
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), headBefore)
        XCTAssertEqual(undoManager.redoTitle, "Redo Claude Code: Commit")
    }

    func testCommitAllStagesAndCommitsUnstagedAndUntrackedFiles() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let syncState = SyncState()
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)

        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: syncState,
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .allowed }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        try "modified\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try "brand new\n".write(to: repoURL.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)

        let session = AgentSessionIdentity(id: "sess-all", displayName: "Codex", label: "Codex session 10:00")
        let response = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .commit,
            message: "Commit all",
            commitAll: true
        ))
        XCTAssertTrue(response.ok, response.error ?? "")
        let statusAfter = try runGitOutput(["status", "--porcelain"], in: repoURL)
        XCTAssertTrue(statusAfter.isEmpty)
    }

    func testCommitAllRestoresIndexWhenCommitFails() async throws {
        let repoURL = try makeTempRepo()
        let coordinator = AgentRequestCoordinator(userDefaults: makeDefaults())
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)
        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: GitUndoManager(),
            syncState: SyncState(),
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .allowed }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        let hook = repoURL.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try "brand new\n".write(to: repoURL.appendingPathComponent("added.txt"), atomically: true, encoding: .utf8)

        let response = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: AgentSessionIdentity(id: "sess-fail", displayName: "Codex", label: "Codex session"),
            tool: .commit,
            message: "Will fail",
            commitAll: true
        ))
        XCTAssertFalse(response.ok)
        XCTAssertEqual(try runGitOutput(["status", "--porcelain"], in: repoURL).trimmingCharacters(in: .whitespacesAndNewlines), "?? added.txt")
    }

    // MARK: - Commit Refusals

    func testCommitRefusedOnProtectedBranch() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let syncState = SyncState()
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)

        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: syncState,
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .protected(branch: "main", remoteBranch: "origin/main") }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        try "edit\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)

        let session = AgentSessionIdentity(id: "sess-prot", displayName: "Claude Code", label: "Claude Code session 14:05")
        let response = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .commit,
            message: "Should fail"
        ))
        XCTAssertFalse(response.ok)
        XCTAssertTrue(response.text.lowercased().contains("protected"))
        XCTAssertTrue(response.text.lowercased().contains("new branch"))
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), headBefore)
    }

    func testCommitRefusedOnDetachedHeadUnbornHeadAndDuringRebase() async throws {
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let session = AgentSessionIdentity(id: "sess-refuse", displayName: "Claude Code", label: "Claude Code session 14:05")

        // 1. Detached HEAD
        let detachedRepo = try makeTempRepo()
        try runGit(["checkout", "--detach", "HEAD"], in: detachedRepo)
        try "detached change\n".write(to: detachedRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: detachedRepo)

        let detachedUndo = GitUndoManager()
        let detachedHandler = AgentWindowMutationHandler(
            repositoryURL: detachedRepo,
            undoManager: detachedUndo,
            syncState: SyncState(),
            checkpointControllerProvider: { RepositoryCheckpointController(repositoryURL: detachedRepo, startsWatcher: false) },
            checkProtectedBranch: { .allowed }
        )
        let t1 = coordinator.register(repositoryURL: detachedRepo) { await detachedHandler.handle($0) }
        defer { coordinator.unregister(repositoryURL: detachedRepo, token: t1) }

        let detachedHeadBefore = try runGitOutput(["rev-parse", "HEAD"], in: detachedRepo)
        let detachedResp = await coordinator.handle(AgentRequest(
            repositoryPath: detachedRepo.path,
            session: session,
            tool: .commit,
            message: "Detached commit"
        ))
        XCTAssertFalse(detachedResp.ok)
        XCTAssertTrue(detachedResp.text.lowercased().contains("detached"))
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: detachedRepo), detachedHeadBefore)

        // 2. Unborn HEAD
        let unbornRepo = try makeEmptyTempRepo()
        try "first\n".write(to: unbornRepo.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "a.txt"], in: unbornRepo)

        let unbornHandler = AgentWindowMutationHandler(
            repositoryURL: unbornRepo,
            undoManager: GitUndoManager(),
            syncState: SyncState(),
            checkpointControllerProvider: { RepositoryCheckpointController(repositoryURL: unbornRepo, startsWatcher: false) },
            checkProtectedBranch: { .allowed }
        )
        let t2 = coordinator.register(repositoryURL: unbornRepo) { await unbornHandler.handle($0) }
        defer { coordinator.unregister(repositoryURL: unbornRepo, token: t2) }

        let unbornResp = await coordinator.handle(AgentRequest(
            repositoryPath: unbornRepo.path,
            session: session,
            tool: .commit,
            message: "Unborn commit"
        ))
        XCTAssertFalse(unbornResp.ok)
        XCTAssertTrue(unbornResp.text.lowercased().contains("unborn"))

        // 3. Rebase in progress
        let rebaseRepo = try makeTempRepo()
        let rebaseMergeDir = rebaseRepo.appendingPathComponent(".git/rebase-merge", isDirectory: true)
        try FileManager.default.createDirectory(at: rebaseMergeDir, withIntermediateDirectories: true)
        try "rebase change\n".write(to: rebaseRepo.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: rebaseRepo)

        let rebaseHandler = AgentWindowMutationHandler(
            repositoryURL: rebaseRepo,
            undoManager: GitUndoManager(),
            syncState: SyncState(),
            checkpointControllerProvider: { RepositoryCheckpointController(repositoryURL: rebaseRepo, startsWatcher: false) },
            checkProtectedBranch: { .allowed }
        )
        let t3 = coordinator.register(repositoryURL: rebaseRepo) { await rebaseHandler.handle($0) }
        defer { coordinator.unregister(repositoryURL: rebaseRepo, token: t3) }

        let rebaseHeadBefore = try runGitOutput(["rev-parse", "HEAD"], in: rebaseRepo)
        let rebaseResp = await coordinator.handle(AgentRequest(
            repositoryPath: rebaseRepo.path,
            session: session,
            tool: .commit,
            message: "During rebase"
        ))
        XCTAssertFalse(rebaseResp.ok)
        XCTAssertTrue(rebaseResp.text.lowercased().contains("rebase"))
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: rebaseRepo), rebaseHeadBefore)
    }

    // MARK: - Undo Ownership

    func testUndoRefusedForUserEntryAndOtherSessionEntry() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let syncState = SyncState()

        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: syncState,
            checkpointControllerProvider: { RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false) },
            checkProtectedBranch: { .allowed }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        // User-created entry on top -> agent undo refused.
        let headBefore = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        try "user change\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)
        try runGit(["commit", "-m", "User commit"], in: repoURL)
        let userHead = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)
        undoManager.register(GitUndoEntryFactory.commit(
            repositoryURL: repoURL,
            oldHead: headBefore,
            newHead: userHead,
            message: "User commit",
            noVerify: false,
            signOff: false,
            actor: nil
        ))

        let sessionA = AgentSessionIdentity(id: "sess-A", displayName: "Claude Code", label: "Claude Code session 14:05")
        let sessionB = AgentSessionIdentity(id: "sess-B", displayName: "Codex", label: "Codex session 14:10")

        let userUndoResp = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: sessionA,
            tool: .undoLast
        ))
        XCTAssertFalse(userUndoResp.ok)
        XCTAssertTrue(userUndoResp.text.lowercased().contains("user"))
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), userHead)

        // Session A commits -> Session B cannot undo it.
        try "agent A change\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)
        let commitA = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: sessionA,
            tool: .commit,
            message: "Agent A commit"
        ))
        XCTAssertTrue(commitA.ok)
        let headAfterA = try runGitOutput(["rev-parse", "HEAD"], in: repoURL)

        let crossUndoResp = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: sessionB,
            tool: .undoLast
        ))
        XCTAssertFalse(crossUndoResp.ok)
        XCTAssertTrue(crossUndoResp.text.lowercased().contains("different agent session"))
        XCTAssertEqual(try runGitOutput(["rev-parse", "HEAD"], in: repoURL), headAfterA)
    }

    // MARK: - Restore Checkpoint & Undo & Banner

    func testRestoreCheckpointCreatesBeforeRestoreUndoAndBanner() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let syncState = SyncState()
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)

        var receivedBanner: AgentRestoreNotice?
        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: syncState,
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .allowed },
            onRestoredCheckpoint: { receivedBanner = $0 }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        // Capture a checkpoint with state "v1".
        let fileURL = repoURL.appendingPathComponent("tracked.txt")
        try "v1\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let cpOpt = try await GitStatusService.shared.captureCheckpoint(
            in: repoURL,
            trigger: .agent,
            label: "Before refactor",
            sessionLabel: "Claude Code session 14:05",
            deduplicate: false
        )
        let cp = try XCTUnwrap(cpOpt)

        // Mutate file to "v2".
        try "v2\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let session = AgentSessionIdentity(id: "sess-restore", displayName: "Claude Code", label: "Claude Code session 14:05")
        let restoreResp = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .restoreCheckpoint,
            checkpointID: cp.id
        ))
        XCTAssertTrue(restoreResp.ok, restoreResp.error ?? "")
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "v1\n")
        XCTAssertEqual(receivedBanner?.agentName, "Claude Code")
        XCTAssertEqual(receivedBanner?.checkpointTitle, "Before refactor")
        XCTAssertEqual(undoManager.undoTitle, "Undo Claude Code: Restore Checkpoint")

        // Undo the restore via undo_last brings back "v2".
        let undoResp = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .undoLast
        ))
        XCTAssertTrue(undoResp.ok, undoResp.error ?? "")
        XCTAssertEqual(try String(contentsOf: fileURL, encoding: .utf8), "v2\n")
    }

    // MARK: - Agent Changes Allowed Setting

    func testMutationsRefusedWhenAgentChangesSettingIsOff() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        AgentSettings.setAgentChangesAllowed(false, in: defaults)
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let undoManager = GitUndoManager()
        let checkpointController = RepositoryCheckpointController(repositoryURL: repoURL, startsWatcher: false)

        let handler = AgentWindowMutationHandler(
            repositoryURL: repoURL,
            undoManager: undoManager,
            syncState: SyncState(),
            checkpointControllerProvider: { checkpointController },
            checkProtectedBranch: { .allowed }
        )
        let token = coordinator.register(repositoryURL: repoURL) { await handler.handle($0) }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        let session = AgentSessionIdentity(id: "sess-off", displayName: "Codex", label: "Codex session 12:00")
        for tool in [AgentToolKind.commit, .restoreCheckpoint, .undoLast] {
            let response = await coordinator.handle(AgentRequest(
                repositoryPath: repoURL.path,
                session: session,
                tool: tool,
                message: "nope",
                checkpointID: "123"
            ))
            XCTAssertFalse(response.ok, "Expected refusal for \(tool.rawValue)")
            XCTAssertTrue(response.text.contains("Settings → MCP"), response.text)
        }

        // checkpointsChanged still succeeds when mutations are off.
        let notifyResp = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .checkpointsChanged
        ))
        XCTAssertTrue(notifyResp.ok)

        // Turning off mcpServerEnabled also refuses all mutating tools with a message naming the setting.
        AgentSettings.setAgentChangesAllowed(true, in: defaults)
        AgentSettings.setMCPServerEnabled(false, in: defaults)
        for tool in [AgentToolKind.commit, .restoreCheckpoint, .undoLast] {
            let response = await coordinator.handle(AgentRequest(
                repositoryPath: repoURL.path,
                session: session,
                tool: tool,
                message: "nope",
                checkpointID: "123"
            ))
            XCTAssertFalse(response.ok, "Expected mcpServerEnabled refusal for \(tool.rawValue)")
            XCTAssertTrue(response.text.contains("MCP server") && response.text.contains("Settings → MCP"), response.text)
        }
    }

    // MARK: - Window Open Wait & Unix Socket Server

    func testCoordinatorOpensRepositoryAndWaitsForRegistration() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults, registrationTimeout: .seconds(5))
        let session = AgentSessionIdentity(id: "sess-open", displayName: "Claude Code", label: "Claude Code session 14:05")

        var openerCalled = false
        var token: UUID?
        coordinator.installRepositoryOpener { openedURL in
            openerCalled = true
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                token = coordinator.register(repositoryURL: openedURL) { _ in
                    .success(text: "handled after open")
                }
            }
        }
        defer {
            if let token { coordinator.unregister(repositoryURL: repoURL, token: token) }
        }

        let response = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .undoLast
        ))
        XCTAssertTrue(openerCalled)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.text, "handled after open")
    }

    func testAgentRequestServerUnixSocketPermissionsAndRoundTrip() async throws {
        let shortDir = URL(fileURLWithPath: "/tmp/cg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        temporaryDirectories.append(shortDir)
        let socketURL = shortDir.appendingPathComponent("agent.sock")

        let server = AgentRequestServer(socketURL: socketURL) { request in
            .success(text: "echo:\(request.tool.rawValue):\(request.session.displayName)")
        }
        try server.start()
        defer { server.stop() }

        let dirAttrs = try FileManager.default.attributesOfItem(atPath: shortDir.path)
        let sockAttrs = try FileManager.default.attributesOfItem(atPath: socketURL.path)
        XCTAssertEqual((dirAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o700)
        XCTAssertEqual((sockAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let session = AgentSessionIdentity(id: "sock-1", displayName: "Codex", label: "Codex session 11:00")
        let req = AgentRequest(repositoryPath: "/tmp/repo", session: session, tool: .undoLast)
        let response = try await sendUnixSocketRequest(req, to: socketURL.path)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.text, "echo:undo_last:Codex")

        server.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))
    }

    func testTwoRequestsDuringPendingOpenCallOpenerOnce() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults, registrationTimeout: .seconds(5))
        let session = AgentSessionIdentity(id: "sess-dedupe", displayName: "Claude Code", label: "Claude Code session 14:05")

        var openerCount = 0
        var token: UUID?
        coordinator.installRepositoryOpener { openedURL in
            openerCount += 1
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(80))
                token = coordinator.register(repositoryURL: openedURL) { req in
                    .success(text: "handled:\(req.message ?? "")")
                }
            }
        }
        defer {
            if let token { coordinator.unregister(repositoryURL: repoURL, token: token) }
            RepositoryWindowContext.releaseOpeningReservation(for: repoURL)
        }

        let req1 = AgentRequest(repositoryPath: repoURL.path, session: session, tool: .commit, message: "one")
        let req2 = AgentRequest(repositoryPath: repoURL.path, session: session, tool: .commit, message: "two")

        async let r1 = coordinator.handle(req1)
        async let r2 = coordinator.handle(req2)
        let (res1, res2) = await (r1, r2)

        XCTAssertEqual(openerCount, 1)
        XCTAssertTrue(res1.ok)
        XCTAssertTrue(res2.ok)
        XCTAssertEqual(res1.text, "handled:one")
        XCTAssertEqual(res2.text, "handled:two")
    }

    func testColdLaunchAlreadyReservedOpeningSkipsOpenerAndWaitsForRegistration() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults, registrationTimeout: .seconds(5))
        let session = AgentSessionIdentity(id: "sess-cold", displayName: "Claude Code", label: "Claude Code session 14:05")

        // Simulate handleExternalURL having reserved the opening during cold launch.
        XCTAssertTrue(RepositoryWindowContext.reserveOpening(repoURL))
        defer { RepositoryWindowContext.releaseOpeningReservation(for: repoURL) }

        var openerCount = 0
        coordinator.installRepositoryOpener { _ in
            openerCount += 1
        }

        var token: UUID?
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            token = coordinator.register(repositoryURL: repoURL) { _ in
                .success(text: "registered-via-url")
            }
        }
        defer {
            if let token { coordinator.unregister(repositoryURL: repoURL, token: token) }
        }

        let response = await coordinator.handle(AgentRequest(
            repositoryPath: repoURL.path,
            session: session,
            tool: .undoLast
        ))
        XCTAssertEqual(openerCount, 0)
        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.text, "registered-via-url")
    }

    func testAgentRequestServerLiveInstanceProtectionStaleCleanupAndInodeSafeStop() async throws {
        let shortDir = URL(fileURLWithPath: "/tmp/cg-own-\(UUID().uuidString.prefix(8))", isDirectory: true)
        temporaryDirectories.append(shortDir)
        let socketURL = shortDir.appendingPathComponent("agent.sock")
        let session = AgentSessionIdentity(id: "sock-own", displayName: "Codex", label: "Codex session 11:00")
        let req = AgentRequest(repositoryPath: "/tmp/repo", session: session, tool: .undoLast)

        // 1. Live instance owns the socket; second instance must not steal or unlink it.
        let server1 = AgentRequestServer(socketURL: socketURL) { _ in .success(text: "from-server-1") }
        try server1.start()
        defer { server1.stop() }
        XCTAssertTrue(server1.isListening)

        let server2 = AgentRequestServer(socketURL: socketURL) { _ in .success(text: "from-server-2") }
        try server2.start()
        XCTAssertFalse(server2.isListening)

        // Stopping server2 must not remove server1's socket.
        server2.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))
        let reply1 = try await sendUnixSocketRequest(req, to: socketURL.path)
        XCTAssertTrue(reply1.ok)
        XCTAssertEqual(reply1.text, "from-server-1")

        server1.stop()
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketURL.path))

        // 2. Stale socket (bound then closed, returning ECONNREFUSED) is unlinked and replaced.
        let staleFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(staleFD, 0)
        var staleAddr = sockaddr_un()
        staleAddr.sun_family = sa_family_t(AF_UNIX)
        let staleBytes = socketURL.path.utf8CString
        let maxLen = MemoryLayout.size(ofValue: staleAddr.sun_path)
        withUnsafeMutablePointer(to: &staleAddr.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxLen) { dest in
                for (i, b) in staleBytes.enumerated() { dest[i] = b }
            }
        }
        let bindRC = withUnsafePointer(to: &staleAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(staleFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        Darwin.close(staleFD)
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))

        let server3 = AgentRequestServer(socketURL: socketURL) { _ in .success(text: "from-server-3") }
        try server3.start()
        defer { server3.stop() }
        XCTAssertTrue(server3.isListening)
        let reply3 = try await sendUnixSocketRequest(req, to: socketURL.path)
        XCTAssertTrue(reply3.ok)
        XCTAssertEqual(reply3.text, "from-server-3")

        // 3. stop() must not unlink a different inode at the same path.
        _ = Darwin.unlink(socketURL.path)
        try Data("replacement".utf8).write(to: socketURL)
        server3.stop()
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketURL.path))
        XCTAssertEqual(try String(contentsOf: socketURL, encoding: .utf8), "replacement")
    }

    func testConcurrentMutationsForSameRepositoryAreSerializedInArrivalOrder() async throws {
        let repoURL = try makeTempRepo()
        let defaults = makeDefaults()
        let coordinator = AgentRequestCoordinator(userDefaults: defaults)
        let session = AgentSessionIdentity(id: "sess-serial", displayName: "Claude Code", label: "Claude Code session 14:05")

        var activeMutations = 0
        var maxConcurrentMutations = 0
        var events: [String] = []
        var checkpointsChangedRanWhileMutating = false

        let token = coordinator.register(repositoryURL: repoURL) { request in
            if request.tool == .checkpointsChanged {
                if activeMutations > 0 {
                    checkpointsChangedRanWhileMutating = true
                }
                return .success(text: "refreshed")
            }
            let tag = request.message ?? request.tool.rawValue
            activeMutations += 1
            maxConcurrentMutations = max(maxConcurrentMutations, activeMutations)
            events.append("start:\(tag)")
            if tag == "first" {
                try? await Task.sleep(for: .milliseconds(80))
            } else {
                try? await Task.sleep(for: .milliseconds(20))
            }
            events.append("end:\(tag)")
            activeMutations -= 1
            return .success(text: "done:\(tag)")
        }
        defer { coordinator.unregister(repositoryURL: repoURL, token: token) }

        let t1 = Task { @MainActor in
            await coordinator.handle(AgentRequest(repositoryPath: repoURL.path, session: session, tool: .commit, message: "first"))
        }
        await Task.yield()
        let t2 = Task { @MainActor in
            await coordinator.handle(AgentRequest(repositoryPath: repoURL.path, session: session, tool: .restoreCheckpoint, message: "second", checkpointID: "cp1"))
        }
        await Task.yield()
        let t3 = Task { @MainActor in
            await coordinator.handle(AgentRequest(repositoryPath: repoURL.path, session: session, tool: .undoLast, message: "third"))
        }
        await Task.yield()
        let tNotify = Task { @MainActor in
            await coordinator.handle(AgentRequest(repositoryPath: repoURL.path, session: session, tool: .checkpointsChanged))
        }

        let r1 = await t1.value
        let r2 = await t2.value
        let r3 = await t3.value
        let rNotify = await tNotify.value

        XCTAssertTrue(r1.ok && r2.ok && r3.ok && rNotify.ok)
        XCTAssertEqual(maxConcurrentMutations, 1)
        XCTAssertEqual(events, ["start:first", "end:first", "start:second", "end:second", "start:third", "end:third"])
        XCTAssertTrue(checkpointsChangedRanWhileMutating)
    }

    // MARK: - Helpers

    private func sendUnixSocketRequest(_ request: AgentRequest, to socketPath: String) async throws -> AgentResponse {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
                guard fd >= 0 else {
                    continuation.resume(throwing: POSIXError(.EIO))
                    return
                }
                defer { Darwin.close(fd) }

                var addr = sockaddr_un()
                addr.sun_family = sa_family_t(AF_UNIX)
                let pathBytes = socketPath.utf8CString
                let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
                withUnsafeMutablePointer(to: &addr.sun_path) { ptr in
                    ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dest in
                        for (i, b) in pathBytes.enumerated() { dest[i] = b }
                    }
                }
                let rc = withUnsafePointer(to: &addr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
                    }
                }
                guard rc == 0 else {
                    continuation.resume(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED))
                    return
                }

                do {
                    var payload = try JSONEncoder().encode(request)
                    payload.append(0x0A)
                    _ = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress!, $0.count) }
                    var buf = Data()
                    var chunk = [UInt8](repeating: 0, count: 4096)
                    while true {
                        let n = Darwin.read(fd, &chunk, chunk.count)
                        if n > 0 {
                            buf.append(contentsOf: chunk[0..<n])
                            if let nl = buf.firstIndex(of: 0x0A) {
                                buf = Data(buf[..<nl])
                                break
                            }
                        } else { break }
                    }
                    let decoded = try JSONDecoder().decode(AgentResponse.self, from: buf)
                    continuation.resume(returning: decoded)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func makeDefaults() -> UserDefaults {
        let name = "macgit-agent-tests-\(UUID().uuidString)"
        suiteNames.append(name)
        return UserDefaults(suiteName: name)!
    }

    private func makeEmptyTempRepo() throws -> URL {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-agent-test-\(UUID().uuidString)", isDirectory: true)
        temporaryDirectories.append(repoURL)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: repoURL)
        try runGit(["config", "user.name", "Mac Git Agent Tests"], in: repoURL)
        try runGit(["config", "user.email", "agent-tests@example.com"], in: repoURL)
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
