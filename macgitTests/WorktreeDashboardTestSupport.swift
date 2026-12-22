// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import XCTest
@testable import macgit

/// A temporary repository with a `main` branch for the Worktree Dashboard tests.
final class WorktreeDashboardFixture {
    let root: URL
    let repo: URL

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-worktree-dashboard-\(UUID().uuidString)", isDirectory: true)
        repo = root.appendingPathComponent("main-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(["init", "-b", "main"], in: repo)
        try git(["config", "user.name", "Mac Git Tests"], in: repo)
        try git(["config", "user.email", "tests@example.com"], in: repo)
        try git(["config", "commit.gpgsign", "false"], in: repo)
        try write("base\n", to: "shared.txt", in: repo)
        try write("one\ntwo\nthree\n", to: "lines.txt", in: repo)
        try git(["add", "."], in: repo)
        try git(["commit", "-m", "initial"], in: repo)
    }

    deinit {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    func addWorktree(_ name: String, branch: String? = nil, from base: String = "main") throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try git(["worktree", "add", "-b", branch ?? name, url.path, base], in: repo)
        return url
    }

    func write(_ text: String, to relativePath: String, in directory: URL) throws {
        let url = directory.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func commit(_ message: String, file: String, text: String, in directory: URL) throws {
        try write(text, to: file, in: directory)
        try git(["add", file], in: directory)
        try git(["commit", "-m", message], in: directory)
    }

    func head(in directory: URL) throws -> String {
        try git(["rev-parse", "HEAD"], in: directory)
    }

    func tip(_ branch: String) throws -> String {
        try git(["rev-parse", "refs/heads/\(branch)"], in: repo)
    }

    @discardableResult
    func git(_ arguments: [String], in directory: URL) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        task.environment = environment
        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = stderr
        try task.run()
        let out = stdout.fileHandleForReading.readDataToEndOfFile()
        let err = stderr.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw GitError.commandFailed(String(decoding: err, as: UTF8.self))
        }
        return String(decoding: out, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
