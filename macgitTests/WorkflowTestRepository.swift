// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
@testable import macgit

/// A temporary repository with one commit on `main`.
struct WorkflowTestRepository {
    let url: URL

    init() throws {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-workflow-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git("init", "-b", "main")
        try git("config", "user.name", "Mac Git Tests")
        try git("config", "user.email", "tests@example.com")
        try git("config", "commit.gpgsign", "false")
        try git("config", "tag.gpgsign", "false")
        try commit("base\n", to: "tracked.txt", message: "initial")
    }

    func remove() {
        try? FileManager.default.removeItem(at: url)
    }

    func write(_ contents: String, to file: String) throws {
        try contents.write(to: url.appendingPathComponent(file), atomically: true, encoding: .utf8)
    }

    func commit(_ contents: String, to file: String, message: String) throws {
        try write(contents, to: file)
        try git("add", file)
        try git("commit", "-m", message)
    }

    func tip(_ ref: String) throws -> String {
        try git("rev-parse", "\(ref)^{commit}")
    }

    func currentBranch() throws -> String {
        try git("branch", "--show-current")
    }

    @discardableResult
    func git(_ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        process.currentDirectoryURL = url
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitError.commandFailed(String(decoding: errorData, as: UTF8.self))
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
