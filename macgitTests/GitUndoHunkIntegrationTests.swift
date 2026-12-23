//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
import XCTest
@testable import macgit

@MainActor
final class GitUndoHunkIntegrationTests: XCTestCase {
    func testPatchOperationStagesAndUnstagesOneHunk() async throws {
        let repoURL = try makeTempRepo()
        let fileURL = repoURL.appendingPathComponent("tracked.txt")
        try "one\nchanged\nthree\n".write(to: fileURL, atomically: true, encoding: .utf8)

        let status = try await GitStatusService.shared.status(for: repoURL)
        let file = try XCTUnwrap(status.unstaged.first { $0.path == "tracked.txt" })
        let hunks = try await GitStatusService.shared.diff(for: file, in: repoURL)
        let hunk = try XCTUnwrap(hunks.first)
        let patch = DiffPatchBuilder.patchString(for: hunk, filePath: file.path)
        let executor = GitUndoExecutor()

        try await executor.execute(.applyPatch(patch: patch, cached: true, reverse: false), in: repoURL)
        var refreshed = try await GitStatusService.shared.status(for: repoURL)
        XCTAssertTrue(refreshed.staged.contains { $0.path == "tracked.txt" })

        try await executor.execute(.applyPatch(patch: patch, cached: true, reverse: true), in: repoURL)
        refreshed = try await GitStatusService.shared.status(for: repoURL)
        XCTAssertFalse(refreshed.staged.contains { $0.path == "tracked.txt" })
        XCTAssertTrue(refreshed.unstaged.contains { $0.path == "tracked.txt" })
    }

    // MARK: - Files with repeated code

    /// Ten unique lines, then six identical functions. The change inserts 14 lines near the top
    /// (exactly two functions long) and edits the third function.
    private static func repeatedCode(inserted: Bool, edited: Bool) -> String {
        var lines = (0..<10).map { "top\($0)" }
        for index in 0..<6 {
            lines += ["func x() {", "  a", "  b", index == 2 && edited ? "  return 2" : "  return 1", "  c", "  d", "}"]
        }
        if inserted { lines.insert(contentsOf: (0..<14).map { "new\($0)" }, at: 2) }
        return lines.joined(separator: "\n") + "\n"
    }

    private func makeRepeatedCodeRepo() async throws -> (URL, StatusFile, [DiffHunk]) {
        let repoURL = try makeTempRepo()
        let url = repoURL.appendingPathComponent("tracked.txt")
        try Self.repeatedCode(inserted: false, edited: false).write(to: url, atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "repeated"], in: repoURL)
        try Self.repeatedCode(inserted: true, edited: true).write(to: url, atomically: true, encoding: .utf8)
        let status = try await GitStatusService.shared.status(for: repoURL)
        let file = try XCTUnwrap(status.unstaged.first)
        let hunks = try await GitStatusService.shared.diff(for: file, in: repoURL)
        XCTAssertEqual(hunks.count, 2)
        return (repoURL, file, hunks)
    }

    private func index(_ repoURL: URL) async throws -> String {
        String(decoding: try await GitStatusService.shared.indexFile(at: "tracked.txt", in: repoURL), as: UTF8.self)
    }

    func testStagingALaterHunkChangesTheRightRepeatedFunction() async throws {
        let (repo, file, hunks) = try await makeRepeatedCodeRepo()
        try await GitStatusService.shared.stage(hunk: hunks[1], file: file, in: repo)
        let staged = try await index(repo)
        XCTAssertEqual(staged, Self.repeatedCode(inserted: false, edited: true))
    }

    func testStagingSelectedLinesChangesTheRightRepeatedFunction() async throws {
        let (repo, file, hunks) = try await makeRepeatedCodeRepo()
        let lines = hunks[1].lines.filter { $0.type == .added || $0.type == .removed }
        try await GitStatusService.shared.stage(lines: lines, hunk: hunks[1], file: file, in: repo)
        let staged = try await index(repo)
        XCTAssertEqual(staged, Self.repeatedCode(inserted: false, edited: true))
    }

    func testUnstagingALaterHunkChangesTheRightRepeatedFunction() async throws {
        let (repo, _, _) = try await makeRepeatedCodeRepo()
        try runGit(["add", "tracked.txt"], in: repo)
        let status = try await GitStatusService.shared.status(for: repo)
        let file = try XCTUnwrap(status.staged.first)
        let hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        try await GitStatusService.shared.unstage(hunk: hunks[1], file: file, in: repo)
        let staged = try await index(repo)
        XCTAssertEqual(staged, Self.repeatedCode(inserted: true, edited: false))
    }

    func testDiscardingALaterHunkChangesTheRightRepeatedFunctionAndUndoes() async throws {
        let (repo, file, hunks) = try await makeRepeatedCodeRepo()
        let url = repo.appendingPathComponent("tracked.txt")
        try await GitStatusService.shared.discard(hunk: hunks[1], file: file, in: repo)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Self.repeatedCode(inserted: true, edited: false))
        let patch = DiffPatchBuilder.patchString(for: hunks[1], filePath: file.path, reverse: true)
        try await GitUndoExecutor().execute(.applyPatch(patch: patch, cached: false, reverse: false), in: repo)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), Self.repeatedCode(inserted: true, edited: true))
    }

    /// The edited function ends up identical to its neighbours, so undoing it is what is ambiguous.
    func testUnstageAndDiscardFindTheRightFunctionWhenTheResultRepeats() async throws {
        func text(inserted: Bool, third: String) -> String {
            var lines = (0..<10).map { "top\($0)" }
            for index in 0..<6 {
                lines += ["func x() {", "  a", "  b", index == 2 ? third : "  same", "  c", "  d", "}"]
            }
            if inserted { lines.insert(contentsOf: (0..<14).map { "new\($0)" }, at: 2) }
            return lines.joined(separator: "\n") + "\n"
        }
        let repo = try makeTempRepo()
        let url = repo.appendingPathComponent("tracked.txt")
        try text(inserted: false, third: "  other").write(to: url, atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "base"], in: repo)
        try text(inserted: true, third: "  same").write(to: url, atomically: true, encoding: .utf8)
        try runGit(["add", "."], in: repo)
        var status = try await GitStatusService.shared.status(for: repo)
        var file = try XCTUnwrap(status.staged.first)
        var hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        XCTAssertEqual(hunks.count, 2)
        try await GitStatusService.shared.unstage(hunk: hunks[1], file: file, in: repo)
        let staged = try await index(repo)
        XCTAssertEqual(staged, text(inserted: true, third: "  other"))

        try runGit(["reset", "-q"], in: repo)
        status = try await GitStatusService.shared.status(for: repo)
        file = try XCTUnwrap(status.unstaged.first)
        hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        try await GitStatusService.shared.discard(hunk: hunks[1], file: file, in: repo)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), text(inserted: true, third: "  other"))
    }

    /// Two change blocks in one hunk; only the second is selected, so the first must stay as it is.
    func testSelectedLinesKeepTheUnselectedPartOfTheHunk() async throws {
        let base = "1\n2\n3\n4\n5\n6\n"
        let changed = "1\nTWO\n3\n4\nFIVE\n6\n"
        func selected(_ hunk: DiffHunk) -> [DiffLine] { hunk.lines.filter { $0.text == "5" && $0.type == .removed || $0.text == "FIVE" } }
        let repo = try makeTempRepo()
        let url = repo.appendingPathComponent("tracked.txt")
        try base.write(to: url, atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "base"], in: repo)
        try changed.write(to: url, atomically: true, encoding: .utf8)
        var status = try await GitStatusService.shared.status(for: repo)
        var file = try XCTUnwrap(status.unstaged.first)
        var hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        XCTAssertEqual(hunks.count, 1)
        try await GitStatusService.shared.stage(lines: selected(hunks[0]), hunk: hunks[0], file: file, in: repo)
        var staged = try await index(repo)
        XCTAssertEqual(staged, "1\n2\n3\n4\nFIVE\n6\n")

        try runGit(["add", "tracked.txt"], in: repo)
        status = try await GitStatusService.shared.status(for: repo)
        file = try XCTUnwrap(status.staged.first)
        hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        try await GitStatusService.shared.unstage(lines: selected(hunks[0]), hunk: hunks[0], file: file, in: repo)
        staged = try await index(repo)
        XCTAssertEqual(staged, "1\nTWO\n3\n4\n5\n6\n")

        try runGit(["reset", "-q"], in: repo)
        status = try await GitStatusService.shared.status(for: repo)
        file = try XCTUnwrap(status.unstaged.first)
        hunks = try await GitStatusService.shared.diff(for: file, in: repo)
        try await GitStatusService.shared.discard(lines: selected(hunks[0]), hunk: hunks[0], file: file, in: repo)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "1\nTWO\n3\n4\n5\n6\n")
    }

    /// The parser types these lines as conflict markers, but here they are ordinary changes.
    func testHunksWithLinesThatLookLikeConflictMarkers() async throws {
        let base = "x\nOld\n=======\ny\n"
        let changed = "x\nTitle\n======= \n<<<<<<< note\ny\n"
        let repo = try makeTempRepo()
        let url = repo.appendingPathComponent("tracked.txt")
        try base.write(to: url, atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "base"], in: repo)
        try changed.write(to: url, atomically: true, encoding: .utf8)
        var status = try await GitStatusService.shared.status(for: repo)
        var file = try XCTUnwrap(status.unstaged.first)
        var hunk = try await GitStatusService.shared.diff(for: file, in: repo)[0]
        try await GitStatusService.shared.stage(hunk: hunk, file: file, in: repo)
        var staged = try await index(repo)
        XCTAssertEqual(staged, changed)

        status = try await GitStatusService.shared.status(for: repo)
        file = try XCTUnwrap(status.staged.first)
        hunk = try await GitStatusService.shared.diff(for: file, in: repo)[0]
        try await GitStatusService.shared.unstage(hunk: hunk, file: file, in: repo)
        staged = try await index(repo)
        XCTAssertEqual(staged, base)

        status = try await GitStatusService.shared.status(for: repo)
        file = try XCTUnwrap(status.unstaged.first)
        hunk = try await GitStatusService.shared.diff(for: file, in: repo)[0]
        try await GitStatusService.shared.discard(hunk: hunk, file: file, in: repo)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), base)
    }

    func testSelectedLinesWithoutFinalNewline() async throws {
        let repo = try makeTempRepo()
        let url = repo.appendingPathComponent("tracked.txt")
        try "1\n2\n3\n4".write(to: url, atomically: true, encoding: .utf8)
        try runGit(["commit", "-am", "base"], in: repo)
        try "ONE\n2\n3\nFOUR".write(to: url, atomically: true, encoding: .utf8)
        let status = try await GitStatusService.shared.status(for: repo)
        let file = try XCTUnwrap(status.unstaged.first)
        let hunk = try await GitStatusService.shared.diff(for: file, in: repo)[0]
        let first = hunk.lines.filter { $0.text == "ONE" || $0.text == "1" }
        try await GitStatusService.shared.stage(lines: first, hunk: hunk, file: file, in: repo)
        let staged = try await index(repo)
        XCTAssertEqual(staged, "ONE\n2\n3\n4")
    }

    private func makeTempRepo() throws -> URL {
        let repoURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-undo-hunk-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: repoURL, withIntermediateDirectories: true)
        try runGit(["init", "-b", "main"], in: repoURL)
        try runGit(["config", "user.name", "Mac Git Tests"], in: repoURL)
        try runGit(["config", "user.email", "tests@example.com"], in: repoURL)
        try "one\ntwo\nthree\n".write(to: repoURL.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try runGit(["add", "tracked.txt"], in: repoURL)
        try runGit(["commit", "-m", "initial"], in: repoURL)
        return repoURL
    }

    private func runGit(_ arguments: [String], in repositoryURL: URL) throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = repositoryURL
        let stderr = Pipe()
        task.standardError = stderr
        try task.run()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            let output = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "git failed"
            XCTFail("git \(arguments.joined(separator: " ")) failed: \(output)")
        }
    }
}
