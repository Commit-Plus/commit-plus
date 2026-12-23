// SPDX-License-Identifier: AGPL-3.0-or-later
import CryptoKit
import XCTest
@testable import macgit

@MainActor
final class ReviewIntegrationTests: XCTestCase {
    private var service: GitStatusService { GitStatusService.shared }
    private var savedEnvironment: [String: String?] = [:]
    private var repo: URL!
    private var root: URL!

    override func setUp() async throws {
        try await super.setUp()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-review-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let emptyConfig = root.appendingPathComponent("empty-gitconfig")
        try Data().write(to: emptyConfig)
        for (key, value) in ["GIT_CONFIG_GLOBAL": emptyConfig.path, "GIT_CONFIG_NOSYSTEM": "1"] {
            savedEnvironment[key] = ProcessInfo.processInfo.environment[key]
            setenv(key, value, 1)
        }
        repo = root.appendingPathComponent("repo", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        for (key, value) in savedEnvironment {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(at: root)
        try await super.tearDown()
    }

    // MARK: - Helpers

    @discardableResult
    private func git(_ arguments: [String], in directory: URL? = nil) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = directory ?? repo
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = root.appendingPathComponent("empty-gitconfig").path
        task.environment = environment
        let out = Pipe()
        let err = Pipe()
        task.standardOutput = out
        task.standardError = err
        try task.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else {
            throw GitError.commandFailed("git \(arguments.joined(separator: " ")): \(String(decoding: errData, as: UTF8.self))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func initRepo(commit: Bool = true) throws {
        try git(["init", "-b", "main"])
        try git(["config", "user.name", "Review Tests"])
        try git(["config", "user.email", "review@example.com"])
        try git(["config", "commit.gpgsign", "false"])
        if commit {
            try write(lines(40), "multi.txt")
            try write("one\ntwo\nthree\n", "plain.txt")
            try git(["add", "."])
            try git(["commit", "-m", "initial"])
        }
    }

    private func lines(_ count: Int, replacing: [Int: String] = [:]) -> String {
        (1...count).map { replacing[$0] ?? "line \($0)" }.joined(separator: "\n") + "\n"
    }

    private func write(_ text: String, _ path: String) throws {
        try writeData(Data(text.utf8), path)
    }

    private func writeData(_ data: Data, _ path: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: repo.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: repo.appendingPathComponent(path).path)
    }

    /// A digest of every file outside `.git`, with its permissions.
    private func worktreeDigest() throws -> String {
        var hasher = SHA256()
        let base = repo.standardizedFileURL.path
        let enumerator = FileManager.default.enumerator(atPath: base)!
        var paths: [String] = []
        for case let path as String in enumerator {
            if path == ".git" || path.hasPrefix(".git/") { continue }
            paths.append(path)
        }
        for path in paths.sorted() {
            let url = repo.appendingPathComponent(path)
            var isDirectory: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            hasher.update(data: Data(path.utf8))
            if isDirectory.boolValue { continue }
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            hasher.update(data: Data("\(attributes[.posixPermissions] ?? 0)".utf8))
            hasher.update(data: try Data(contentsOf: url))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func load(_ scope: ReviewScope = .uncommitted, in url: URL? = nil) async throws -> ReviewSnapshot {
        try await service.loadReview(scope: scope, in: url ?? repo)
    }

    private func units(_ snapshot: ReviewSnapshot, _ path: String) throws -> [ReviewUnit] {
        try XCTUnwrap(snapshot.file(at: path), "missing \(path)").units
    }

    private func undo(_ entry: GitUndoEntry) async throws {
        try await GitUndoExecutor().execute(entry.undoOperation, in: repo)
    }

    private func redo(_ entry: GitUndoEntry) async throws {
        try await GitUndoExecutor().execute(entry.redoOperation, in: repo)
    }

    private func threeHunkChange() throws {
        try write(lines(40, replacing: [3: "changed 3", 20: "changed 20", 37: "changed 37"]), "multi.txt")
    }

    // MARK: - Loading

    func testLoadClassifiesEveryKindOfChange() async throws {
        try initRepo(commit: false)
        try write(lines(40), "multi.txt")
        try write("keep\ndelete\nme\nplease\nand\nthanks\nfor\nall\nthe\nfish\n", "del.txt")
        try write((1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n", "ren.txt")
        try writeData(Data([0, 1, 2, 3, 4, 5]), "bin.dat")
        try write("#!/bin/sh\necho hi\n", "exec.sh")
        try write("staged one\nstaged two\nstaged three\n", "staged.txt")
        try git(["add", "."])
        try git(["commit", "-m", "initial"])

        try threeHunkChange()
        try write("staged one\nstaged CHANGED\nstaged three\n", "staged.txt")
        try git(["add", "staged.txt"])
        try write("brand new\n", "new.txt")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("del.txt"))
        try FileManager.default.moveItem(
            at: repo.appendingPathComponent("ren.txt"), to: repo.appendingPathComponent("renamed.txt")
        )
        try writeData(Data([0, 1, 2, 9, 4, 5]), "bin.dat")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appendingPathComponent("exec.sh").path)

        let snapshot = try await load()
        XCTAssertEqual(snapshot.scope, .uncommitted)
        XCTAssertFalse(snapshot.isTruncated)

        let multi = try units(snapshot, "multi.txt")
        XCTAssertEqual(multi.count, 3)
        XCTAssertTrue(multi.allSatisfy { $0.hunkPatch != nil })
        XCTAssertEqual(snapshot.file(at: "new.txt")?.units.first?.wholeFileKind, .added)
        XCTAssertEqual(snapshot.file(at: "del.txt")?.units.first?.wholeFileKind, .deleted)
        let renamed = try XCTUnwrap(snapshot.file(at: "renamed.txt"))
        XCTAssertEqual(renamed.status, .renamed)
        XCTAssertEqual(renamed.oldPath, "ren.txt")
        XCTAssertEqual(renamed.units.first?.wholeFileKind, .renamed)
        XCTAssertEqual(renamed.units.first?.paths, ["renamed.txt", "ren.txt"])
        XCTAssertEqual(snapshot.file(at: "bin.dat")?.units.first?.wholeFileKind, .binary)
        XCTAssertTrue(snapshot.file(at: "bin.dat")?.isBinary == true)
        XCTAssertEqual(snapshot.file(at: "exec.sh")?.units.first?.wholeFileKind, .modeChange)

        let stagedUnit = try XCTUnwrap(units(snapshot, "staged.txt").first)
        XCTAssertTrue(snapshot.acceptedUnitIDs.contains(stagedUnit.id))
        XCTAssertFalse(snapshot.file(at: "staged.txt")?.isPartlyStaged == true)
        XCTAssertTrue(multi.allSatisfy { !snapshot.acceptedUnitIDs.contains($0.id) })
    }

    func testPathsWithSpacesUnicodeQuotesAndTabs() async throws {
        try initRepo(commit: false)
        let names = ["dir with space/héllo wörld.txt", "quote\"name.txt", "tab\tname.txt", "日本語.txt"]
        for name in names { try write(lines(40), name) }
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
        for name in names { try write(lines(40, replacing: [3: "edited 3", 30: "edited 30"]), name) }

        let snapshot = try await load()
        for name in names {
            let fileUnits = try units(snapshot, name)
            XCTAssertEqual(fileUnits.count, 2, name)
            let entry = try await service.acceptReviewUnit(fileUnits[0], in: snapshot, repositoryURL: repo)
            XCTAssertNotNil(entry)
        }
        for name in names {
            let staged = try git(["show", ":\(name)"])
            XCTAssertTrue(staged.contains("edited 3"), name)
            XCTAssertFalse(staged.contains("edited 30"), name)
        }
    }

    func testNoNewlineAtEndOfFileAndCRLFApplyByteForByte() async throws {
        try initRepo(commit: false)
        try writeData(Data("a\nb\nc\nlast".utf8), "noeol.txt")
        try writeData(Data("x\r\ny\r\nz\r\n".utf8), "crlf.txt")
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
        try writeData(Data("a\nb\nc\nlast changed".utf8), "noeol.txt")
        try writeData(Data("x\r\nY\r\nz\r\n".utf8), "crlf.txt")

        let snapshot = try await load()
        for path in ["noeol.txt", "crlf.txt"] {
            for unit in try units(snapshot, path) {
                _ = try await service.acceptReviewUnit(unit, in: snapshot, repositoryURL: repo)
            }
        }
        XCTAssertEqual(try git(["diff", "--stat"]), "")
        XCTAssertEqual(Data(try git(["show", ":crlf.txt"]).utf8), Data("x\r\nY\r\nz\r\n".utf8))
        XCTAssertEqual(try git(["show", ":noeol.txt"]), "a\nb\nc\nlast changed")
    }

    func testUserDiffConfigurationDoesNotChangeUnits() async throws {
        try initRepo()
        try threeHunkChange()
        let baseline = try await load()

        try git(["config", "diff.noprefix", "true"])
        try git(["config", "diff.mnemonicPrefix", "true"])
        try git(["config", "diff.algorithm", "histogram"])
        try git(["config", "diff.context", "9"])
        try git(["config", "diff.interHunkContext", "20"])
        try git(["config", "diff.external", "/usr/bin/false"])
        try git(["config", "diff.suppressBlankEmpty", "true"])
        try git(["config", "core.quotePath", "true"])
        let configured = try await load()

        XCTAssertEqual(try units(configured, "multi.txt").map(\.id), try units(baseline, "multi.txt").map(\.id))
        let unit = try XCTUnwrap(units(configured, "multi.txt").first)
        _ = try await service.acceptReviewUnit(unit, in: configured, repositoryURL: repo)
        XCTAssertTrue(try git(["diff", "--cached", "--no-ext-diff"]).contains("changed 3"))
    }

    // MARK: - Accept

    func testAcceptOneOfSeveralHunksAndUndoRedo() async throws {
        try initRepo()
        try threeHunkChange()
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        XCTAssertEqual(hunks.count, 3)

        let entry = try await service.acceptReviewUnit(hunks[1], in: snapshot, repositoryURL: repo)
        let cached = try git(["diff", "--cached"])
        XCTAssertTrue(cached.contains("changed 20"))
        XCTAssertFalse(cached.contains("changed 3\n"))
        XCTAssertFalse(cached.contains("changed 37"))

        let reloaded = try await load()
        XCTAssertEqual(reloaded.acceptedUnitIDs, [hunks[1].id])
        XCTAssertFalse(reloaded.file(at: "multi.txt")?.isPartlyStaged == true)

        try await undo(entry)
        XCTAssertEqual(try git(["diff", "--cached"]), "")
        try await redo(entry)
        XCTAssertTrue(try git(["diff", "--cached"]).contains("changed 20"))

        // Accepting the first hunk next to the accepted one still works.
        let second = try await service.acceptReviewUnit(hunks[0], in: reloaded, repositoryURL: repo)
        XCTAssertNotNil(second)
        let both = try await load()
        XCTAssertEqual(both.acceptedUnitIDs, [hunks[0].id, hunks[1].id])
    }

    func testUnacceptHunkAndFileLevelActions() async throws {
        try initRepo()
        try threeHunkChange()
        var snapshot = try await load()
        let fileEntry = try await service.acceptReviewFile(
            try XCTUnwrap(snapshot.file(at: "multi.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertNotNil(fileEntry)
        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs.count, 3)
        XCTAssertEqual(try git(["diff"]), "")

        let hunks = try units(snapshot, "multi.txt")
        let unaccept = try await service.unacceptReviewUnit(hunks[2], in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs, [hunks[0].id, hunks[1].id])
        try await undo(unaccept)
        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs.count, 3)

        let unacceptFile = try await service.unacceptReviewFile(
            try XCTUnwrap(snapshot.file(at: "multi.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertNotNil(unacceptFile)
        XCTAssertEqual(try git(["diff", "--cached"]), "")
        let empty = try await load()
        let nothing = try await service.unacceptReviewFile(
            try XCTUnwrap(empty.file(at: "multi.txt")), in: empty, repositoryURL: repo
        )
        XCTAssertNil(nothing)
    }

    func testWholeFileAcceptAndUnacceptCoverBothPathsOfARename() async throws {
        try initRepo()
        try write((1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n", "ren.txt")
        try git(["add", "."])
        try git(["commit", "-m", "add ren"])
        try FileManager.default.moveItem(
            at: repo.appendingPathComponent("ren.txt"), to: repo.appendingPathComponent("renamed.txt")
        )
        try write("brand new\n", "new.txt")

        var snapshot = try await load()
        let rename = try XCTUnwrap(units(snapshot, "renamed.txt").first)
        let entry = try await service.acceptReviewUnit(rename, in: snapshot, repositoryURL: repo)
        XCTAssertTrue(try git(["diff", "--cached", "--name-status", "-M"]).hasPrefix("R"))
        snapshot = try await load()
        XCTAssertTrue(snapshot.acceptedUnitIDs.contains(rename.id))

        try await undo(entry)
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]), "")
        try await redo(entry)
        XCTAssertTrue(try git(["diff", "--cached", "--name-status", "-M"]).hasPrefix("R"))

        _ = try await service.unacceptReviewUnit(rename, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]), "")
        XCTAssertTrue(exists("renamed.txt"))
    }

    func testPartlyStagedFileRefusesHunkActionsButAllowsFileActions() async throws {
        try initRepo()
        try write(lines(40, replacing: [3: "first edit"]), "multi.txt")
        try git(["add", "multi.txt"])
        try write(lines(40, replacing: [3: "second edit"]), "multi.txt")

        let snapshot = try await load()
        let file = try XCTUnwrap(snapshot.file(at: "multi.txt"))
        XCTAssertTrue(file.isPartlyStaged)
        XCTAssertTrue(snapshot.acceptedUnitIDs.isEmpty)
        let unit = try XCTUnwrap(file.units.first)
        await assertThrowsReview(.partlyStaged("multi.txt")) {
            _ = try await self.service.acceptReviewUnit(unit, in: snapshot, repositoryURL: self.repo)
        }
        await assertThrowsReview(.partlyStaged("multi.txt")) {
            _ = try await self.service.rejectReviewUnit(unit, in: snapshot, repositoryURL: self.repo)
        }
        _ = try await service.acceptReviewFile(file, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["diff"]), "")
    }

    // MARK: - Reject

    func testRejectHunkAndUndo() async throws {
        try initRepo()
        try threeHunkChange()
        let modified = try read("multi.txt")
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")

        let entry = try await service.rejectReviewUnit(hunks[1], in: snapshot, repositoryURL: repo)
        let after = try read("multi.txt")
        XCTAssertTrue(after.contains("changed 3\n"))
        XCTAssertTrue(after.contains("line 20\n"))
        XCTAssertTrue(after.contains("changed 37"))

        try await undo(entry)
        XCTAssertEqual(try read("multi.txt"), modified)
        try await redo(entry)
        XCTAssertEqual(try read("multi.txt"), after)
    }

    func testRejectRefusedForAcceptedUnit() async throws {
        try initRepo()
        try threeHunkChange()
        var snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        _ = try await service.acceptReviewUnit(hunks[0], in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        await assertThrowsReview(.unitIsAccepted) {
            _ = try await self.service.rejectReviewUnit(hunks[0], in: snapshot, repositoryURL: self.repo)
        }

        // Rejecting the file discards only what is not accepted.
        let before = try read("multi.txt")
        let file = try XCTUnwrap(snapshot.file(at: "multi.txt"))
        let entry = try await service.rejectReviewFile(file, in: snapshot, repositoryURL: repo)
        let after = try read("multi.txt")
        XCTAssertTrue(after.contains("changed 3\n"))
        XCTAssertFalse(after.contains("changed 20"))
        XCTAssertFalse(after.contains("changed 37"))
        try await undo(entry)
        XCTAssertEqual(try read("multi.txt"), before)
    }

    func testRejectUntrackedDeletedAndRenamedFilesWithUndo() async throws {
        try initRepo()
        try write((1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n", "ren.txt")
        try git(["add", "."])
        try git(["commit", "-m", "add ren"])
        try write("brand new\n", "new.txt")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("plain.txt"))
        try FileManager.default.moveItem(
            at: repo.appendingPathComponent("ren.txt"), to: repo.appendingPathComponent("renamed.txt")
        )
        let digest = try worktreeDigest()
        let snapshot = try await load()

        let untracked = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "new.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertFalse(exists("new.txt"))
        let deleted = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "plain.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertEqual(try read("plain.txt"), "one\ntwo\nthree\n")
        let renamed = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "renamed.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertFalse(exists("renamed.txt"))
        XCTAssertTrue(exists("ren.txt"))
        XCTAssertEqual(try git(["status", "--porcelain"]), "")

        for entry in [renamed, deleted, untracked] { try await undo(entry) }
        XCTAssertEqual(try worktreeDigest(), digest)

        for entry in [untracked, deleted, renamed] { try await redo(entry) }
        XCTAssertFalse(exists("new.txt"))
        XCTAssertFalse(exists("renamed.txt"))
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
    }

    func testRejectRefusedWhenTheFileChangedAfterTheReview() async throws {
        try initRepo()
        try write("brand new\n", "new.txt")
        try write("one\ntwo\nthree\nfour\n", "plain.txt")
        let snapshot = try await load()

        try write("brand new, edited by an agent\n", "new.txt")
        await assertThrowsReview(.changedSinceReview("new.txt")) {
            _ = try await self.service.rejectReviewFile(
                try XCTUnwrap(snapshot.file(at: "new.txt")), in: snapshot, repositoryURL: self.repo
            )
        }
        XCTAssertEqual(try read("new.txt"), "brand new, edited by an agent\n")

        // A file that did not change can still be rejected.
        _ = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "plain.txt")), in: snapshot, repositoryURL: repo
        )
        XCTAssertEqual(try read("plain.txt"), "one\ntwo\nthree\n")
    }

    func testRedoOfARejectKeepsAFileEditedAfterTheUndo() async throws {
        try initRepo()
        try write("brand new\n", "new.txt")
        let snapshot = try await load()
        let entry = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "new.txt")), in: snapshot, repositoryURL: repo
        )
        try await undo(entry)
        try write("brand new\nmore work\n", "new.txt")
        do {
            try await redo(entry)
            XCTFail("redo should refuse")
        } catch {}
        XCTAssertEqual(try read("new.txt"), "brand new\nmore work\n")
    }

    func testRejectingADanglingSymbolicLinkCanBeUndone() async throws {
        try initRepo()
        let link = repo.appendingPathComponent("config")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../missing/config")
        let snapshot = try await load()
        let entry = try await service.rejectReviewFile(
            try XCTUnwrap(snapshot.file(at: "config")), in: snapshot, repositoryURL: repo
        )
        XCTAssertThrowsError(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        try await undo(entry)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), "../missing/config")
        try await redo(entry)
        XCTAssertThrowsError(try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
    }

    func testAcceptRefusesAWholeFileThatChangedAfterTheReview() async throws {
        try initRepo()
        try write("brand new\n", "new.txt")
        let snapshot = try await load()
        let file = try XCTUnwrap(snapshot.file(at: "new.txt"))
        try write("rewritten by an agent\n", "new.txt")
        await assertThrowsReview(.changedSinceReview("new.txt")) {
            _ = try await self.service.acceptReviewUnit(file.units[0], in: snapshot, repositoryURL: self.repo)
        }
        await assertThrowsReview(.changedSinceReview("new.txt")) {
            _ = try await self.service.acceptReviewFile(file, in: snapshot, repositoryURL: self.repo)
        }
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]), "")
    }

    func testAcceptAFileRenamedWithGitAndThenEdited() async throws {
        try initRepo()
        let source = (1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n"
        try write(source, "old.txt")
        try git(["add", "."])
        try git(["commit", "-m", "add old"])
        try git(["mv", "old.txt", "new.txt"])
        try write(source + "edited\n", "new.txt")
        let snapshot = try await load()
        let file = try XCTUnwrap(snapshot.file(at: "new.txt"))
        _ = try await service.acceptReviewFile(file, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["show", ":new.txt"]), source + "edited\n")
        XCTAssertEqual(try git(["ls-files", "old.txt"]), "")
        let after = try await load()
        XCTAssertEqual(after.acceptedUnitIDs, Set(after.units.map(\.id)))
    }

    func testFilesCutByTheTotalLimitCanBeAcceptedAndUnaccepted() async throws {
        try initRepo()
        for index in 1...5 { try write("line a\nline b\nline c \(index)\n", "f\(index).txt") }
        let limit = 7
        func reload() async throws -> ReviewSnapshot {
            try await service.loadReview(scope: .uncommitted, maxTotalChangedLines: limit, in: repo)
        }
        var snapshot = try await reload()
        XCTAssertTrue(snapshot.isTruncated)
        XCTAssertEqual(snapshot.files.map(\.path), (1...5).map { "f\($0).txt" })
        XCTAssertEqual(snapshot.files.map(\.isTruncated), [false, false, true, true, true])
        let last = try XCTUnwrap(snapshot.file(at: "f5.txt"))
        _ = try await service.acceptReviewFile(last, in: snapshot, repositoryURL: repo)

        snapshot = try await reload()
        let accepted = try XCTUnwrap(snapshot.file(at: "f5.txt"))
        XCTAssertFalse(accepted.isPartlyStaged)
        XCTAssertTrue(snapshot.acceptedUnitIDs.contains(accepted.units[0].id))
        _ = try await service.unacceptReviewFile(accepted, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]), "")
    }

    func testLargeReviewsAreReadInBatches() {
        func entry(_ path: String, from oldPath: String? = nil) -> ReviewRawEntry {
            ReviewRawEntry(status: oldPath == nil ? "M" : "R", score: nil, oldMode: "100644", newMode: "100644",
                           oldID: "a", newID: "b", path: path, oldPath: oldPath)
        }
        let entries = (0..<50).map { entry(String(repeating: "p", count: 84) + "\($0)") } + [entry("new", from: "old")]
        let batches = GitStatusService.reviewBatches(entries, maxBytes: 1_100)
        XCTAssertEqual(batches.flatMap { $0 }.map(\.path), entries.map(\.path))
        XCTAssertGreaterThan(batches.count, 4)
        XCTAssertTrue(batches.allSatisfy { batch in Set(batch.map { $0.oldPath != nil }).count == 1 })
    }

    // MARK: - Split

    private func prepareRichSplit() throws {
        try write((1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n", "ren.txt")
        try write("#!/bin/sh\necho hi\n", "exec.sh")
        try writeData(Data([0, 1, 2, 3, 4, 5]), "bin.dat")
        try write("remove me\nplease\nnow\n", "gone.txt")
        try git(["add", "."])
        try git(["commit", "-m", "add more files"])

        try threeHunkChange()
        try write("fresh file\n", "fresh.txt")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("gone.txt"))
        try FileManager.default.moveItem(
            at: repo.appendingPathComponent("ren.txt"), to: repo.appendingPathComponent("moved/ren.txt").prepareParent()
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.appendingPathComponent("exec.sh").path)
        try writeData(Data([0, 1, 2, 9, 4, 5]), "bin.dat")
    }

    func testSplitHunksOfOneFileAndWholeFilesIntoCommits() async throws {
        try initRepo()
        try prepareRichSplit()
        let digest = try worktreeDigest()
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        func id(_ path: String) throws -> String { try XCTUnwrap(units(snapshot, path).first).id }

        let result = try await service.splitReview(snapshot, groups: [
            ReviewSplitGroup(message: "First hunk and new file", unitIDs: [hunks[0].id, try id("fresh.txt")]),
            ReviewSplitGroup(message: "Second hunk, rename, delete", unitIDs: [hunks[1].id, try id("moved/ren.txt"), try id("gone.txt")]),
            ReviewSplitGroup(message: "Binary and mode", unitIDs: [try id("bin.dat"), try id("exec.sh")])
        ], in: repo)

        XCTAssertEqual(result.commits.count, 3)
        XCTAssertEqual(try git(["rev-list", "--count", "\(result.oldHead)..HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), "3")
        XCTAssertEqual(try worktreeDigest(), digest)

        let first = try git(["show", "HEAD~2:multi.txt"])
        XCTAssertTrue(first.contains("changed 3\n"))
        XCTAssertFalse(first.contains("changed 20"))
        XCTAssertFalse(first.contains("changed 37"))
        XCTAssertEqual(try git(["show", "HEAD~2:fresh.txt"]), "fresh file\n")
        XCTAssertEqual(try git(["ls-tree", "-r", "--name-only", "HEAD~2"]).contains("gone.txt"), true)

        let second = try git(["show", "HEAD~1:multi.txt"])
        XCTAssertTrue(second.contains("changed 20"))
        XCTAssertFalse(second.contains("changed 37"))
        let secondTree = try git(["ls-tree", "-r", "--name-only", "HEAD~1"])
        XCTAssertFalse(secondTree.contains("gone.txt"))
        XCTAssertTrue(secondTree.contains("moved/ren.txt"))
        XCTAssertFalse(secondTree.contains("\nren.txt"))
        XCTAssertTrue(try git(["ls-tree", "HEAD~1", "exec.sh"]).hasPrefix("100644"))

        XCTAssertTrue(try git(["ls-tree", "HEAD", "exec.sh"]).hasPrefix("100755"))
        XCTAssertEqual(try git(["cat-file", "-p", "HEAD:bin.dat"]).utf8.count, try Data(contentsOf: repo.appendingPathComponent("bin.dat")).count)

        // The third hunk was not assigned: it is still an unstaged change.
        XCTAssertEqual(result.unassignedUnitIDs, [hunks[2].id])
        XCTAssertEqual(try git(["diff", "--cached"]), "")
        XCTAssertTrue(try git(["diff"]).contains("changed 37"))
        XCTAssertEqual(try git(["status", "--porcelain"]).trimmingCharacters(in: .whitespacesAndNewlines), "M multi.txt")
        XCTAssertEqual(try git(["log", "--format=%s", "-3"]), "Binary and mode\nSecond hunk, rename, delete\nFirst hunk and new file\n")
    }

    func testSplitSkipsEmptyGroupsAndRefusesInvalidInput() async throws {
        try initRepo()
        try threeHunkChange()
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")

        await assertThrowsReview(.splitRefused("Assign at least one change to a commit.")) {
            _ = try await self.service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "Empty", unitIDs: [])], in: self.repo)
        }
        await assertThrowsReview(.splitRefused("Every commit needs a message.")) {
            _ = try await self.service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "  ", unitIDs: [hunks[0].id])], in: self.repo)
        }
        await assertThrowsReview(.splitRefused("A change is assigned to more than one commit.")) {
            _ = try await self.service.splitReview(snapshot, groups: [
                ReviewSplitGroup(message: "A", unitIDs: [hunks[0].id]),
                ReviewSplitGroup(message: "B", unitIDs: [hunks[0].id])
            ], in: self.repo)
        }
        await assertThrowsReview(.unknownUnit) {
            _ = try await self.service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "A", unitIDs: ["nope"])], in: self.repo)
        }

        let result = try await service.splitReview(snapshot, groups: [
            ReviewSplitGroup(message: "Empty first", unitIDs: []),
            ReviewSplitGroup(message: "Only commit", unitIDs: [hunks[2].id])
        ], in: repo)
        XCTAssertEqual(result.commits.count, 1)
        XCTAssertEqual(try git(["log", "--format=%s", "-1"]), "Only commit\n")
    }

    func testSplitRefusedWhenFilesChangedAfterTheReview() async throws {
        try initRepo()
        try threeHunkChange()
        let snapshot = try await load()
        try write(lines(40, replacing: [3: "changed 3", 20: "changed 20", 37: "changed 37", 10: "late edit"]), "multi.txt")
        let head = try git(["rev-parse", "HEAD"])
        await assertThrowsReview(.splitRefused("The files changed after the review was loaded. Reload the review.")) {
            _ = try await self.service.splitReview(
                snapshot, groups: [ReviewSplitGroup(message: "A", unitIDs: [try XCTUnwrap(snapshot.units.first).id])], in: self.repo
            )
        }
        XCTAssertEqual(try git(["rev-parse", "HEAD"]), head)
    }

    func testPreCommitFailureOnSecondCommitRestoresHeadAndIndex() async throws {
        try initRepo()
        try threeHunkChange()
        try write("pre-staged\n", "staged-before.txt")
        try git(["add", "staged-before.txt"])
        let hook = repo.appendingPathComponent(".git/hooks/pre-commit")
        try """
        #!/bin/sh
        marker="$(git rev-parse --git-dir)/hook-ran"
        if [ -f "$marker" ]; then echo "hook says no" >&2; exit 1; fi
        touch "$marker"
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        let indexURL = repo.appendingPathComponent(".git/index")
        let indexBytes = try Data(contentsOf: indexURL)
        let head = try git(["rev-parse", "HEAD"])
        let stage = try git(["ls-files", "--stage"])
        let status = try git(["status", "--porcelain"])
        let digest = try worktreeDigest()

        do {
            _ = try await service.splitReview(snapshot, groups: [
                ReviewSplitGroup(message: "one", unitIDs: [hunks[0].id]),
                ReviewSplitGroup(message: "two", unitIDs: [hunks[1].id])
            ], in: repo)
            XCTFail("expected the hook to stop the split")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("hook says no"), error.localizedDescription)
        }

        XCTAssertEqual(try git(["rev-parse", "HEAD"]), head)
        XCTAssertEqual(try git(["ls-files", "--stage"]), stage)
        XCTAssertEqual(try git(["status", "--porcelain"]), status)
        XCTAssertEqual(try Data(contentsOf: indexURL), indexBytes)
        XCTAssertEqual(try worktreeDigest(), digest)
        XCTAssertEqual(try git(["rev-list", "--count", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), "1")
    }

    func testHookThatChangesTheIndexRollsTheSplitBack() async throws {
        try initRepo()
        try write("hooked\n", "hooked.txt")
        try git(["add", "hooked.txt"])
        try git(["commit", "-m", "add hooked"])
        try threeHunkChange()
        let hook = repo.appendingPathComponent(".git/hooks/pre-commit")
        try """
        #!/bin/sh
        echo "formatted" >> hooked.txt
        git add hooked.txt
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        let head = try git(["rev-parse", "HEAD"])
        let stage = try git(["ls-files", "--stage"])

        do {
            _ = try await service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "one", unitIDs: [hunks[0].id])], in: repo)
            XCTFail("expected the split to be rolled back")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("changed commit 1"), error.localizedDescription)
        }
        XCTAssertEqual(try git(["rev-parse", "HEAD"]), head)
        XCTAssertEqual(try git(["ls-files", "--stage"]), stage)
    }

    func testSplitUndoAndRedo() async throws {
        try initRepo()
        try threeHunkChange()
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")
        let result = try await service.splitReview(snapshot, groups: [
            ReviewSplitGroup(message: "one", unitIDs: [hunks[0].id]),
            ReviewSplitGroup(message: "two", unitIDs: [hunks[1].id, hunks[2].id])
        ], in: repo)
        let digest = try worktreeDigest()

        try await undo(result.undoEntry)
        XCTAssertEqual(try git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), result.oldHead)
        let staged = try git(["diff", "--cached"])
        XCTAssertTrue(staged.contains("changed 3") && staged.contains("changed 20") && staged.contains("changed 37"))
        XCTAssertEqual(try worktreeDigest(), digest)

        try await redo(result.undoEntry)
        XCTAssertEqual(try git(["rev-parse", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), result.newHead)
        XCTAssertEqual(try git(["status", "--porcelain"]), "")
        XCTAssertEqual(try worktreeDigest(), digest)
    }

    func testSplitRefusedDuringAMerge() async throws {
        try initRepo()
        try git(["checkout", "-b", "other"])
        try write("other\n", "other.txt")
        try git(["add", "."])
        try git(["commit", "-m", "other"])
        try git(["checkout", "main"])
        try git(["merge", "--no-commit", "--no-ff", "other"])
        try threeHunkChange()

        let snapshot = try await load()
        let hunk = try XCTUnwrap(units(snapshot, "multi.txt").first)
        do {
            _ = try await service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "x", unitIDs: [hunk.id])], in: repo)
            XCTFail("expected a refusal")
        } catch let error as ReviewError {
            guard case .splitRefused(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("merge"))
        }
    }

    func testConflictsRefuseLoadingTheReview() async throws {
        try initRepo()
        try git(["checkout", "-b", "other"])
        try write(lines(40, replacing: [3: "theirs"]), "multi.txt")
        try git(["commit", "-am", "theirs"])
        try git(["checkout", "main"])
        try write(lines(40, replacing: [3: "ours"]), "multi.txt")
        try git(["commit", "-am", "ours"])
        _ = try? git(["merge", "other"])
        await assertThrowsReview(.conflicts) { _ = try await self.load() }
    }

    func testSplitWithNoVerifySkipsHooks() async throws {
        try initRepo()
        let hook = repo.appendingPathComponent(".git/hooks/pre-commit")
        try "#!/bin/sh\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try threeHunkChange()
        let snapshot = try await load()
        let hunk = try XCTUnwrap(units(snapshot, "multi.txt").first)
        let result = try await service.splitReview(
            snapshot, groups: [ReviewSplitGroup(message: "skip hooks", unitIDs: [hunk.id])], noVerify: true, in: repo
        )
        XCTAssertEqual(result.commits.count, 1)
    }

    // MARK: - Scopes

    func testBranchScopeShowsCommittedAndUncommittedChangesAndIsReadOnly() async throws {
        try initRepo()
        try git(["checkout", "-b", "agent"])
        try write("committed on branch\n", "branch.txt")
        try git(["add", "."])
        try git(["commit", "-m", "branch work"])
        try git(["checkout", "main"])
        try write("main moves\n", "main-only.txt")
        try git(["add", "."])
        try git(["commit", "-m", "main moves"])
        try git(["checkout", "agent"])
        try threeHunkChange()

        let snapshot = try await load(.branch(base: "main"))
        XCTAssertEqual(snapshot.scope, .branch(base: "main"))
        XCTAssertEqual(snapshot.baseCommit, try git(["merge-base", "main", "agent"]).trimmingCharacters(in: .whitespacesAndNewlines))
        XCTAssertNotNil(snapshot.file(at: "branch.txt"))
        XCTAssertEqual(try units(snapshot, "multi.txt").count, 3)
        XCTAssertNil(snapshot.file(at: "main-only.txt"))
        XCTAssertTrue(snapshot.acceptedUnitIDs.isEmpty)

        let unit = try XCTUnwrap(snapshot.units.first)
        await assertThrowsReview(.readOnly) { _ = try await self.service.acceptReviewUnit(unit, in: snapshot, repositoryURL: self.repo) }
        await assertThrowsReview(.readOnly) { _ = try await self.service.rejectReviewUnit(unit, in: snapshot, repositoryURL: self.repo) }
        await assertThrowsReview(.readOnly) {
            _ = try await self.service.splitReview(snapshot, groups: [ReviewSplitGroup(message: "x", unitIDs: [unit.id])], in: self.repo)
        }

        await assertThrowsReview(.noCommonAncestor("missing")) { _ = try await self.load(.branch(base: "missing")) }
    }

    func testReviewInsideALinkedWorktree() async throws {
        try initRepo()
        let linked = root.appendingPathComponent("linked", isDirectory: true)
        try git(["worktree", "add", "-b", "feature", linked.path])
        try Data(lines(40, replacing: [3: "in linked"]).utf8).write(to: linked.appendingPathComponent("multi.txt"))

        let snapshot = try await load(.branch(base: "main"), in: linked)
        XCTAssertEqual(snapshot.file(at: "multi.txt")?.units.count, 1)
        let uncommitted = try await load(in: linked)
        XCTAssertEqual(uncommitted.file(at: "multi.txt")?.units.count, 1)
    }

    func testUnbornHeadReviewsAcceptsRejectsAndRefusesSplit() async throws {
        try initRepo(commit: false)
        try write("first\n", "a.txt")
        try write("second\n", "b.txt")

        var snapshot = try await load()
        XCTAssertTrue(snapshot.isUnborn)
        XCTAssertEqual(snapshot.files.count, 2)
        XCTAssertTrue(snapshot.units.allSatisfy { $0.wholeFileKind == .added })

        let a = try XCTUnwrap(units(snapshot, "a.txt").first)
        _ = try await service.acceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]).trimmingCharacters(in: .whitespacesAndNewlines), "a.txt")
        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs, [a.id])

        _ = try await service.unacceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try git(["diff", "--cached", "--name-only"]), "")

        snapshot = try await load()
        let b = try XCTUnwrap(snapshot.file(at: "b.txt"))
        let entry = try await service.rejectReviewFile(b, in: snapshot, repositoryURL: repo)
        XCTAssertFalse(exists("b.txt"))
        try await undo(entry)
        XCTAssertEqual(try read("b.txt"), "second\n")

        snapshot = try await load()
        await assertThrowsReview(.splitRefused("Create a first commit before splitting changes.")) {
            _ = try await self.service.splitReview(
                snapshot, groups: [ReviewSplitGroup(message: "x", unitIDs: [a.id])], in: self.repo
            )
        }
    }

    func testStateStoreLivesInTheWorktreeGitDirectory() async throws {
        try initRepo()
        let store = try await service.reviewStateStore(in: repo)
        try store.setReviewedUnitIDs(["a", "b"], scope: .uncommitted, validUnitIDs: nil)
        XCTAssertTrue(FileManager.default.fileExists(atPath: repo.appendingPathComponent(".git/macgit/review-state.json").path))
        let again = try await service.reviewStateStore(in: repo)
        XCTAssertEqual(again.reviewedUnitIDs(scope: .uncommitted), ["a", "b"])
    }

    // MARK: - Hunk positions with repeated code

    private func dupFile(top: Bool, fn3: Bool) -> String {
        var result = (1...10).map { "unique \($0)" }
        if top { result.insert(contentsOf: (1...14).map { "inserted \($0)" }, at: 2) }
        for index in 1...6 {
            result += ["func same() {", "  a", "  b", index == 3 && fn3 ? "  CHANGED" : "  c", "  d", "  e", "}"]
        }
        return result.joined(separator: "\n") + "\n"
    }

    private func loadDup() async throws -> (snapshot: ReviewSnapshot, a: ReviewUnit, b: ReviewUnit) {
        let snapshot = try await load()
        let hunks = try units(snapshot, "dup.txt")
        XCTAssertEqual(hunks.count, 2)
        return (snapshot, hunks[0], hunks[1])
    }

    private func setUpDup() async throws -> (snapshot: ReviewSnapshot, a: ReviewUnit, b: ReviewUnit) {
        try initRepo(commit: false)
        try write(dupFile(top: false, fn3: false), "dup.txt")
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
        try write(dupFile(top: true, fn3: true), "dup.txt")
        return try await loadDup()
    }

    private func staged(_ path: String = "dup.txt") throws -> String { try git(["show", ":\(path)"]) }

    func testAcceptingTheLaterHunkEditsTheRightIdenticalFunction() async throws {
        let (snapshot, _, b) = try await setUpDup()
        let entry = try await service.acceptReviewUnit(b, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged(), dupFile(top: false, fn3: true))
        try await undo(entry)
        XCTAssertEqual(try staged(), dupFile(top: false, fn3: false))
        try await redo(entry)
        XCTAssertEqual(try staged(), dupFile(top: false, fn3: true))
    }

    func testAcceptInEitherOrderAndUnacceptKeepExactContent() async throws {
        var (snapshot, a, b) = try await setUpDup()
        let first = try await service.acceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: false))
        snapshot = try await load()
        let second = try await service.acceptReviewUnit(b, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))
        try await undo(second)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: false))
        try await redo(second)
        try await undo(second)
        try await undo(first)
        XCTAssertEqual(try staged(), dupFile(top: false, fn3: false))

        // The later hunk first, then the earlier one.
        snapshot = try await load()
        _ = try await service.acceptReviewUnit(b, in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        _ = try await service.acceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))

        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs, [a.id, b.id])
        let unaccept = try await service.unacceptReviewUnit(b, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: false))
        try await undo(unaccept)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))
        try await redo(unaccept)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: false))
    }

    func testRejectingTheLaterHunkEditsTheRightIdenticalFunction() async throws {
        let (snapshot, _, b) = try await setUpDup()
        let entry = try await service.rejectReviewUnit(b, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: false))
        try await undo(entry)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: true))
        try await redo(entry)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: false))
    }

    func testFileLevelActionsWithSomeHunksAccepted() async throws {
        var (snapshot, a, _) = try await setUpDup()
        _ = try await service.acceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        let file = try XCTUnwrap(snapshot.file(at: "dup.txt"))

        let reject = try await service.rejectReviewFile(file, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: false))
        try await undo(reject)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: true))
        try await redo(reject)
        XCTAssertEqual(try read("dup.txt"), dupFile(top: true, fn3: false))
        try await undo(reject)

        let acceptResult = try await service.acceptReviewFile(file, in: snapshot, repositoryURL: repo)
        let accept = try XCTUnwrap(acceptResult)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))
        try await undo(accept)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: false))
        try await redo(accept)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))

        snapshot = try await load()
        let dupFile2 = try XCTUnwrap(snapshot.file(at: "dup.txt"))
        let unacceptResult = try await service.unacceptReviewFile(dupFile2, in: snapshot, repositoryURL: repo)
        let unaccept = try XCTUnwrap(unacceptResult)
        XCTAssertEqual(try staged(), dupFile(top: false, fn3: false))
        try await undo(unaccept)
        XCTAssertEqual(try staged(), dupFile(top: true, fn3: true))
    }

    func testHunkRejectRefusesWhenTheFileChangedSinceTheReview() async throws {
        let (snapshot, _, b) = try await setUpDup()
        let edited = dupFile(top: true, fn3: true) + "appended\n"
        try write(edited, "dup.txt")
        await assertThrowsReview(.changedSinceReview("dup.txt")) {
            _ = try await service.rejectReviewUnit(b, in: snapshot, repositoryURL: repo)
        }
        XCTAssertEqual(try read("dup.txt"), edited)
    }

    func testHunkAcceptAndUnacceptRefuseWhenTheIndexMoved() async throws {
        var (snapshot, a, b) = try await setUpDup()
        _ = try await service.acceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        // Someone stages the same file differently after the review loaded.
        try write(dupFile(top: true, fn3: true), "dup.txt")
        try git(["add", "dup.txt"])
        let stagedNow = try staged()
        await assertThrowsReview(.stagedChanged("dup.txt")) {
            _ = try await service.acceptReviewUnit(b, in: snapshot, repositoryURL: repo)
        }
        await assertThrowsReview(.stagedChanged("dup.txt")) {
            _ = try await service.unacceptReviewUnit(a, in: snapshot, repositoryURL: repo)
        }
        XCTAssertEqual(try staged(), stagedNow)
    }

    func testSplitPutsEachHunkInTheRightIdenticalFunction() async throws {
        let (snapshot, a, b) = try await setUpDup()
        _ = try await service.splitReview(snapshot, groups: [
            ReviewSplitGroup(message: "later hunk first", unitIDs: [b.id]),
            ReviewSplitGroup(message: "earlier hunk", unitIDs: [a.id])
        ], in: repo)
        XCTAssertEqual(try git(["show", "HEAD~1:dup.txt"]), dupFile(top: false, fn3: true))
        XCTAssertEqual(try git(["show", "HEAD:dup.txt"]), dupFile(top: true, fn3: true))
    }

    func testZeroLengthRangesInAnEmptyFile() async throws {
        try initRepo()
        try write("", "empty.txt")
        try git(["add", "."])
        try git(["commit", "-m", "empty"])
        try write("one\ntwo\n", "empty.txt")
        var snapshot = try await load()
        let unit = try XCTUnwrap(units(snapshot, "empty.txt").first)
        let entry = try await service.acceptReviewUnit(unit, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try staged("empty.txt"), "one\ntwo\n")
        try await undo(entry)
        XCTAssertEqual(try staged("empty.txt"), "")
        snapshot = try await load()
        let reject = try await service.rejectReviewUnit(unit, in: snapshot, repositoryURL: repo)
        XCTAssertEqual(try read("empty.txt"), "")
        try await undo(reject)
        XCTAssertEqual(try read("empty.txt"), "one\ntwo\n")
    }

    // MARK: - Accepted detection with duplicate hunks

    func testStagingOnlyTheSecondOfTwoIdenticalHunksMarksOnlyTheSecond() async throws {
        try initRepo(commit: false)
        let region = ["c1", "c2", "c3", "old", "c4", "c5", "c6"]
        func text(_ marker: String) -> String {
            (region.map { $0 == "old" ? marker : $0 } + (1...12).map { "filler \($0)" }
                + region.map { $0 == "old" ? marker : $0 }).joined(separator: "\n") + "\n"
        }
        try write(text("old"), "twice.txt")
        try git(["add", "."])
        try git(["commit", "-m", "initial"])
        try write(text("new"), "twice.txt")

        var snapshot = try await load()
        let hunks = try units(snapshot, "twice.txt")
        XCTAssertEqual(hunks.count, 2)
        _ = try await service.acceptReviewUnit(hunks[1], in: snapshot, repositoryURL: repo)
        snapshot = try await load()
        XCTAssertEqual(snapshot.acceptedUnitIDs, [hunks[1].id])
        XCTAssertFalse(snapshot.file(at: "twice.txt")?.isPartlyStaged == true)
    }

    // MARK: - Reject failures keep the files

    func testFailedRejectRestoresTheFilesAndDeletesItsBackup() async throws {
        try initRepo()
        try write("brand new\n", "new.txt")
        try write("one\ntwo\nthree\nchanged\n", "plain.txt")
        let snapshot = try await load()
        let digest = try worktreeDigest()
        // A held index lock makes the checkout fail after the backup was taken.
        try Data().write(to: repo.appendingPathComponent(".git/index.lock"))
        do {
            _ = try await service.rejectReviewFile(
                try XCTUnwrap(snapshot.file(at: "plain.txt")), in: snapshot, repositoryURL: repo
            )
            XCTFail("expected the checkout to fail")
        } catch {}
        XCTAssertEqual(try worktreeDigest(), digest)
        let undoRoot = repo.appendingPathComponent(".git/macgit/undo")
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: undoRoot.path)) ?? [], [])
    }

    func testBackupIsKeptWhenTheRestoreAlsoFails() async throws {
        try initRepo()
        try write((1...30).map { "rename source line \($0)" }.joined(separator: "\n") + "\n", "ren.txt")
        try git(["add", "."])
        try git(["commit", "-m", "add ren"])
        let moved = repo.appendingPathComponent("moved", isDirectory: true)
        try FileManager.default.createDirectory(at: moved, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: repo.appendingPathComponent("ren.txt"), to: moved.appendingPathComponent("ren.txt"))
        let snapshot = try await load()
        // The new path cannot be removed, and neither can it be put back.
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: moved.path)
        addTeardownBlock { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: moved.path) }
        do {
            _ = try await service.rejectReviewFile(
                try XCTUnwrap(snapshot.file(at: "moved/ren.txt")), in: snapshot, repositoryURL: repo
            )
            XCTFail("expected the removal to fail")
        } catch {}
        let kept = (try? FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent(".git/macgit/undo").path)) ?? []
        XCTAssertEqual(kept.count, 1)
        XCTAssertTrue(exists("moved/ren.txt"))
    }

    // MARK: - Split safety

    func testSplitDoesNotUndoACommitMadeByAnotherTool() async throws {
        try initRepo()
        try threeHunkChange()
        let hook = repo.appendingPathComponent(".git/hooks/post-commit")
        try """
        #!/bin/sh
        marker="$(git rev-parse --git-dir)/extra-made"
        if [ ! -f "$marker" ]; then
          touch "$marker"
          git commit --allow-empty --no-verify -q -m "agent commit"
        fi
        """.write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        let snapshot = try await load()
        let hunks = try units(snapshot, "multi.txt")

        do {
            _ = try await service.splitReview(snapshot, groups: [
                ReviewSplitGroup(message: "one", unitIDs: [hunks[0].id]),
                ReviewSplitGroup(message: "two", unitIDs: [hunks[1].id])
            ], in: repo)
            XCTFail("expected the split to stop")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Another tool changed the branch"), error.localizedDescription)
        }
        XCTAssertEqual(try git(["log", "--format=%s", "-1"]), "agent commit\n")
        XCTAssertEqual(try git(["rev-list", "--count", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines), "3")
    }

    func testSplitKeepsSkipWorktreeEntriesAndStatInformation() async throws {
        try initRepo()
        try write("hidden\n", "skipme/a.txt")
        try write("kept\n", "keep/b.txt")
        try git(["add", "."])
        try git(["commit", "-m", "dirs"])
        try git(["sparse-checkout", "set", "--cone", "keep"])
        XCTAssertFalse(exists("skipme/a.txt"))
        try threeHunkChange()

        let snapshot = try await load()
        XCTAssertEqual(snapshot.files.map(\.path), ["multi.txt"])
        let hunks = try units(snapshot, "multi.txt")
        _ = try await service.splitReview(snapshot, groups: [
            ReviewSplitGroup(message: "one", unitIDs: [hunks[0].id]),
            ReviewSplitGroup(message: "two", unitIDs: [hunks[1].id])
        ], in: repo)

        XCTAssertTrue(try git(["ls-files", "-v", "skipme/a.txt"]).hasPrefix("S"))
        XCTAssertFalse(exists("skipme/a.txt"))
        XCTAssertEqual(try git(["status", "--porcelain"]).trimmingCharacters(in: .whitespacesAndNewlines), "M multi.txt")
    }

    // MARK: - Test environment

    func testGlobalGitConfigFromTheEnvironmentReachesTheService() async throws {
        try initRepo()
        let globalPath = try XCTUnwrap(ProcessInfo.processInfo.environment["GIT_CONFIG_GLOBAL"])
        try "[user]\n\tname = Global Probe\n\temail = probe@example.com\n".write(toFile: globalPath, atomically: true, encoding: .utf8)
        let global = await service.gitUserConfiguration(in: repo, scope: .global)
        XCTAssertEqual(global?.name, "Global Probe")
    }

    // MARK: - Helpers

    private func assertThrowsReview(
        _ expected: ReviewError, file: StaticString = #filePath, line: UInt = #line,
        _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("expected \(expected)", file: file, line: line)
        } catch let error as ReviewError {
            XCTAssertEqual(error, expected, file: file, line: line)
        } catch {
            XCTFail("unexpected error \(error)", file: file, line: line)
        }
    }
}

private extension URL {
    func prepareParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}
