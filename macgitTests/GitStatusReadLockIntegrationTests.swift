// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

/// Background status reads run on a timer while agents and terminals use the same repository.
/// They must never take `index.lock` to refresh stat data, or those concurrent git commands fail.
final class GitStatusReadLockIntegrationTests: XCTestCase {
    private var temporaryDirectories: [URL] = []

    override func tearDownWithError() throws {
        for directory in temporaryDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        temporaryDirectories.removeAll()
    }

    func testBackgroundStatusReadsLeaveTheIndexAlone() async throws {
        let repoURL = try makeRepoWithStaleIndexStat()
        let indexURL = repoURL.appendingPathComponent(".git/index")
        let indexBefore = try Data(contentsOf: indexURL)

        let count = await GitStatusService.shared.uncommittedChangeCount(in: repoURL)
        let dirty = await GitStatusService.shared.dirtyCount(in: repoURL)

        XCTAssertEqual(count, 0)
        XCTAssertEqual(dirty, 0)
        XCTAssertEqual(try Data(contentsOf: indexURL), indexBefore, "a status read rewrote the index")

        // The stale stat data is real: a plain `git status` does refresh and rewrite the index.
        _ = try runGit(["status", "--porcelain"], in: repoURL)
        XCTAssertNotEqual(try Data(contentsOf: indexURL), indexBefore)
    }

    func testBackgroundStatusReadsSucceedWhileAnotherToolHoldsTheIndexLock() async throws {
        let repoURL = try makeRepoWithStaleIndexStat()
        try "changed\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let lockURL = repoURL.appendingPathComponent(".git/index.lock")
        try Data().write(to: lockURL)
        defer { try? FileManager.default.removeItem(at: lockURL) }

        let count = await GitStatusService.shared.uncommittedChangeCount(in: repoURL)
        let dirty = await GitStatusService.shared.dirtyCount(in: repoURL)

        XCTAssertEqual(count, 1)
        XCTAssertEqual(dirty, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockURL.path))
    }

    // MARK: - Helpers

    private func makeRepoWithStaleIndexStat() throws -> URL {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("status-lock-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        temporaryDirectories.append(repoURL)
        _ = try runGit(["init", "-q", "-b", "main"], in: repoURL)
        _ = try runGit(["config", "user.name", "Test"], in: repoURL)
        _ = try runGit(["config", "user.email", "test@example.com"], in: repoURL)
        let fileURL = repoURL.appendingPathComponent("tracked.txt")
        try "base\n".write(to: fileURL, atomically: true, encoding: .utf8)
        _ = try runGit(["add", "tracked.txt"], in: repoURL)
        _ = try runGit(["commit", "-q", "-m", "initial"], in: repoURL)
        _ = try runGit(["status", "--porcelain"], in: repoURL)

        // Same content, new mtime: the index entry's stat data is now out of date.
        try FileManager.default.setAttributes(
            [.modificationDate: Date().addingTimeInterval(120)],
            ofItemAtPath: fileURL.path
        )
        return repoURL
    }

    @discardableResult
    private func runGit(_ arguments: [String], in repositoryURL: URL) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = repositoryURL
        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = stderr
        try task.run()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let message = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "git failed"
            throw GitError.commandFailed(message)
        }
        return String(data: output, encoding: .utf8) ?? ""
    }
}
