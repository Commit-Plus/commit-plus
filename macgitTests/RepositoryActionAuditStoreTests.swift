// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class RepositoryActionAuditStoreTests: XCTestCase {
    private var databaseURL: URL!

    override func setUp() {
        super.setUp()
        databaseURL = FileManager.default.temporaryDirectory
            .appending(path: "macgit-audit-\(UUID().uuidString)/audit.sqlite")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: databaseURL.deletingLastPathComponent())
        super.tearDown()
    }

    func testSummariesAreNewestFirstAndScopedToRepository() async {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        await store.record(record(repository: "/repo/a", title: "Fetch origin"))
        await store.record(record(repository: "/repo/b", title: "Push origin"))
        await store.record(record(repository: "/repo/a", title: "Commit", origin: .user, status: .failed, output: "error: nope"))

        let summaries = await store.summaries(repositoryPath: "/repo/a")

        XCTAssertEqual(summaries.map(\.title), ["Commit", "Fetch origin"])
        XCTAssertEqual(summaries.first?.status, .failed)
        XCTAssertEqual(summaries.first?.summary, "error: nope")
        XCTAssertEqual(summaries.last?.origin, .system)
        XCTAssertEqual(summaries.last?.summary, "Already up to date")
    }

    func testEntryLoadsOutputAndTruncationFlag() async throws {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        let large = String(repeating: "x", count: RepositoryActionAudit.outputByteLimit + 10)
        await store.record(record(repository: "/repo", title: "Fetch origin", output: large))
        await store.record(record(repository: "/repo", title: "Push origin", output: "To remote"))

        let summaries = await store.summaries(repositoryPath: "/repo")
        let truncatedEntry = await store.entry(id: summaries[1].id)
        let smallEntry = await store.entry(id: summaries[0].id)
        let truncated = try XCTUnwrap(truncatedEntry)
        let small = try XCTUnwrap(smallEntry)

        XCTAssertTrue(truncated.isOutputTruncated)
        XCTAssertEqual(truncated.output.utf8.count, RepositoryActionAudit.outputByteLimit)
        XCTAssertFalse(small.isOutputTruncated)
        XCTAssertEqual(small.output, "To remote")
        XCTAssertEqual(small.command, "fetch origin")
        XCTAssertEqual(small.summary, "To remote")
    }

    func testKeepsOnlyNewestRecordsPerRepository() async {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        for index in 0..<(RepositoryActionAuditStore.maximumRecordsPerRepository + 5) {
            await store.record(record(repository: "/repo", title: "Fetch \(index)"))
        }
        await store.record(record(repository: "/other", title: "Kept"))

        let summaries = await store.summaries(repositoryPath: "/repo", limit: 5_000)

        XCTAssertEqual(summaries.count, RepositoryActionAuditStore.maximumRecordsPerRepository)
        XCTAssertEqual(summaries.first?.title, "Fetch \(RepositoryActionAuditStore.maximumRecordsPerRepository + 4)")
        XCTAssertEqual(summaries.last?.title, "Fetch 5")
        let other = await store.summaries(repositoryPath: "/other")
        XCTAssertEqual(other.count, 1)
    }

    func testNewSessionStartsEmpty() async {
        let first = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        await first.record(record(repository: "/repo", title: "Fetch origin"))
        let firstCount = await first.summaries(repositoryPath: "/repo").count
        XCTAssertEqual(firstCount, 1)

        let next = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        let nextCount = await next.summaries(repositoryPath: "/repo").count
        XCTAssertEqual(nextCount, 0)
    }

    func testRemoveSessionFileDeletesDatabase() async {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        await store.record(record(repository: "/repo", title: "Fetch origin"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))

        RepositoryActionAuditStore.removeSessionFile(at: databaseURL)

        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))
    }

    func testRecordingContinuesAfterAnotherProcessDeletesTheFile() async {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        await store.record(record(repository: "/repo", title: "Fetch origin"))

        // Another Commit+ instance used to remove the shared file, which left this store's
        // connection read-only and silently dropped every later record.
        RepositoryActionAuditStore.removeSessionFile(at: databaseURL)
        await store.record(record(repository: "/repo", title: "Commit"))

        let summaries = await store.summaries(repositoryPath: "/repo")
        XCTAssertEqual(summaries.map(\.title), ["Commit"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: databaseURL.path))
    }

    func testEachProcessHasItsOwnSessionFile() {
        XCTAssertNotEqual(
            RepositoryActionAuditStore.sessionFileName(processID: 100),
            RepositoryActionAuditStore.sessionFileName(processID: 200)
        )
    }

    func testRemovesOnlySessionFilesOfProcessesThatAreGone() throws {
        let directory = databaseURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let names = [
            RepositoryActionAuditStore.sessionFileName(processID: 10),
            RepositoryActionAuditStore.sessionFileName(processID: 10) + "-journal",
            RepositoryActionAuditStore.sessionFileName(processID: 20),
            RepositoryActionAuditStore.sessionFileName(processID: 30),
            "unrelated.sqlite"
        ]
        for name in names {
            try Data().write(to: directory.appending(path: name))
        }

        RepositoryActionAuditStore.removeStaleSessionFiles(
            in: directory,
            currentProcessID: 30,
            isProcessRunning: { $0 == 20 }
        )

        let remaining = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        XCTAssertEqual(remaining, [
            RepositoryActionAuditStore.sessionFileName(processID: 20),
            RepositoryActionAuditStore.sessionFileName(processID: 30),
            "unrelated.sqlite"
        ])
    }

    private func record(
        repository: String,
        title: String,
        origin: RepositoryActionAuditOrigin = .system,
        actorName: String? = nil,
        status: RepositoryActionAuditStatus = .succeeded,
        output: String = ""
    ) -> RepositoryActionAuditRecord {
        RepositoryActionAuditRecord(
            repositoryPath: repository,
            title: title,
            origin: origin,
            actorName: actorName,
            command: "fetch origin",
            output: output,
            status: status,
            finishedAt: .now,
            duration: 0.1
        )
    }

    func testAgentOriginAndActorNamePersistInAuditStoreAndTaskLocal() async throws {
        let store = RepositoryActionAuditStore(url: databaseURL, postsNotifications: false)
        await store.record(record(
            repository: "/repo/agent",
            title: "Commit",
            origin: .agent,
            actorName: "Claude Code session 14:05",
            output: "[main abc1234] Add feature"
        ))
        await store.record(record(
            repository: "/repo/agent",
            title: "Fetch origin",
            origin: .system
        ))

        let summaries = await store.summaries(repositoryPath: "/repo/agent")
        XCTAssertEqual(summaries.count, 2)
        XCTAssertEqual(summaries[0].origin, .system)
        XCTAssertNil(summaries[0].actorName)
        XCTAssertEqual(summaries[1].origin, .agent)
        XCTAssertEqual(summaries[1].actorName, "Claude Code session 14:05")

        let loadedEntry = await store.entry(id: summaries[1].id)
        let entry = try XCTUnwrap(loadedEntry)
        XCTAssertEqual(entry.origin, .agent)
        XCTAssertEqual(entry.actorName, "Claude Code session 14:05")

        // Task-local $agentActor automatically sets origin to .agent and records actorName.
        await RepositoryActionAudit.$agentActor.withValue("Codex session 09:15") {
            await GitStatusService.recordAudit(
                arguments: ["commit", "-m", "Agent change"],
                directory: URL(fileURLWithPath: "/repo/tasklocal"),
                startedAt: .now,
                standardOutput: Data("[main 1234567] Agent change\n".utf8),
                standardError: nil,
                error: nil,
                store: store
            )
        }
        let taskLocalSummaries = await store.summaries(repositoryPath: "/repo/tasklocal")
        XCTAssertEqual(taskLocalSummaries.count, 1)
        XCTAssertEqual(taskLocalSummaries[0].origin, .agent)
        XCTAssertEqual(taskLocalSummaries[0].actorName, "Codex session 09:15")
    }

    @MainActor
    func testGitUndoActorPrefixesUndoAndRedoLabels() {
        let repoURL = URL(fileURLWithPath: "/tmp/undo-actor-test", isDirectory: true)
        let manager = GitUndoManager()
        XCTAssertEqual(manager.undoTitle, "Undo Git Action")
        XCTAssertEqual(manager.redoTitle, "Redo Git Action")

        let userEntry = GitUndoEntryFactory.commit(
            repositoryURL: repoURL,
            oldHead: "aaa",
            newHead: "bbb",
            message: "User commit",
            noVerify: false,
            signOff: false
        )
        manager.register(userEntry)
        XCTAssertEqual(manager.undoTitle, "Undo Commit")

        let agentEntry = GitUndoEntryFactory.commit(
            repositoryURL: repoURL,
            oldHead: "bbb",
            newHead: "ccc",
            message: "Agent commit",
            noVerify: false,
            signOff: false,
            actor: GitUndoActor(sessionID: "s1", displayName: "Claude Code")
        )
        manager.register(agentEntry)
        XCTAssertEqual(manager.undoTitle, "Undo Claude Code: Commit")

        let popped = manager.popForUndo()
        XCTAssertEqual(popped?.actor?.sessionID, "s1")
        if let popped {
            manager.completeUndo(popped)
        }
        XCTAssertEqual(manager.redoTitle, "Redo Claude Code: Commit")
        XCTAssertEqual(manager.undoTitle, "Undo Commit")
    }

    func testRedactedOutputHandlesDigitPrefixedSchemesAndLargeInputs() {
        XCTAssertEqual(
            RepositoryActionAudit.redactedOutput("9abc://u:p@h and x1https://user:tok@host/path"),
            "9abc://<redacted>@h and x1https://<redacted>@host/path"
        )
        XCTAssertEqual(
            RepositoryActionAudit.redactedOutput("123://u:p@h"),
            "123://u:p@h"
        )
    }
}
