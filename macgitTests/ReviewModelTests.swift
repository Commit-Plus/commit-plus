// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class ReviewModelTests: XCTestCase {
    private let oldID = String(repeating: "a", count: 40)
    private let newID = String(repeating: "b", count: 40)
    private let zeroID = String(repeating: "0", count: 40)

    // MARK: - Builders

    private func raw(_ entries: [(meta: String, paths: [String])]) -> Data {
        var data = Data()
        for entry in entries {
            data.append(Data(entry.meta.utf8))
            data.append(0)
            for path in entry.paths {
                data.append(Data(path.utf8))
                data.append(0)
            }
        }
        return data
    }

    private func modifiedMeta(_ mode: String = "100644") -> String { ":\(mode) \(mode) \(oldID) \(newID) M" }

    private func hunkSection(
        header: String = "a/f.txt", target: String = "b/f.txt", body: [String],
        start: Int = 1, includeIndex: Bool = true, tab: Bool = false
    ) -> String {
        let removed = body.filter { $0.hasPrefix("-") || $0.hasPrefix(" ") }.count
        let added = body.filter { $0.hasPrefix("+") || $0.hasPrefix(" ") }.count
        let suffix = tab ? "\t" : ""
        return """
        diff --git \(header) \(target)
        index \(oldID)..\(newID) 100644
        --- \(header)\(suffix)
        +++ \(target)\(suffix)
        @@ -\(start),\(removed) +\(start),\(added) @@
        \(body.joined(separator: "\n"))

        """
    }

    private func parse(path: String = "f.txt", patch: String, meta: String? = nil) throws -> ReviewFile {
        let entries = ReviewDiffParser.parseRaw(raw([(meta ?? modifiedMeta(), [path])]))
        return try XCTUnwrap(ReviewDiffParser.files(entries: entries, patch: Data(patch.utf8)).first)
    }

    private func modifiedFile(_ path: String, removed: [String] = [], added: [String] = []) throws -> ReviewFile {
        let body = removed.map { "-" + $0 } + added.map { "+" + $0 }
        return try parse(path: path, patch: hunkSection(header: "a/\(path)", target: "b/\(path)", body: body))
    }

    private func deletedFile(_ path: String) throws -> ReviewFile {
        let meta = ":100644 000000 \(oldID) \(zeroID) D"
        let patch = """
        diff --git a/\(path) b/\(path)
        deleted file mode 100644
        index \(oldID)..\(zeroID)
        --- a/\(path)
        +++ /dev/null
        @@ -1,1 +0,0 @@
        -gone

        """
        return try parse(path: path, patch: patch, meta: meta)
    }

    // MARK: - Parser

    func testParsesHunkWithExactBytesAndCounts() throws {
        let patch = hunkSection(body: [" keep", "-old", "+new", "+more"])
        let file = try parse(patch: patch)
        XCTAssertEqual(file.status, .modified)
        XCTAssertEqual(file.units.count, 1)
        let unit = try XCTUnwrap(file.units.first)
        XCTAssertEqual(unit.addedCount, 2)
        XCTAssertEqual(unit.removedCount, 1)
        let hunk = try XCTUnwrap(unit.hunkPatch)
        XCTAssertEqual(hunk.fileHeader, "--- a/f.txt\n+++ b/f.txt\n")
        XCTAssertEqual(hunk.text, "@@ -1,2 +1,3 @@\n keep\n-old\n+new\n+more\n")
        XCTAssertEqual(hunk.patch, hunk.fileHeader + hunk.text)
        XCTAssertEqual(hunk.oldCount, 2)
        XCTAssertEqual(hunk.newCount, 3)
        XCTAssertEqual(hunk.lineDelta, 1)
        XCTAssertEqual(unit.displayHunks.first?.lines.count, 4)
    }

    func testPathsComeFromTheRawListingNotTheHeaders() throws {
        let tricky = "dir with space/tab\tname \"q\" é.txt"
        let patch = """
        diff --git "a/dir with space/tab\\tname \\"q\\" é.txt" "b/dir with space/tab\\tname \\"q\\" é.txt"
        index \(oldID)..\(newID) 100644
        --- "a/dir with space/tab\\tname \\"q\\" é.txt"
        +++ "b/dir with space/tab\\tname \\"q\\" é.txt"
        @@ -1 +1 @@
        -a
        +b

        """
        let file = try parse(path: tricky, patch: patch)
        XCTAssertEqual(file.path, tricky)
        XCTAssertEqual(file.units.first?.path, tricky)
        XCTAssertTrue(file.units[0].hunkPatch?.fileHeader.hasPrefix("--- \"a/dir with space") == true)
    }

    func testSpaceInPathKeepsTrailingTabInHeaders() throws {
        let file = try parse(path: "a b.txt", patch: hunkSection(header: "a/a b.txt", target: "b/a b.txt", body: ["-x", "+y"], tab: true))
        XCTAssertEqual(file.units[0].hunkPatch?.fileHeader, "--- a/a b.txt\t\n+++ b/a b.txt\t\n")
    }

    func testNoNewlineMarkerStaysInTheHunk() throws {
        let patch = hunkSection(body: ["-last", "\\ No newline at end of file", "+last!", "\\ No newline at end of file"])
        let unit = try XCTUnwrap(try parse(patch: patch).units.first)
        XCTAssertEqual(unit.addedCount, 1)
        XCTAssertEqual(unit.removedCount, 1)
        XCTAssertTrue(unit.hunkPatch?.text.hasSuffix("+last!\n\\ No newline at end of file\n") == true)
    }

    func testCRLFBytesSurvive() throws {
        let patch = hunkSection(body: ["-a\r", "+b\r"])
        let unit = try XCTUnwrap(try parse(patch: patch).units.first)
        XCTAssertTrue(unit.hunkPatch?.text.contains("-a\r\n+b\r\n") == true)
        XCTAssertEqual(Array(unit.hunkPatch?.text.utf8 ?? "".utf8).filter { $0 == 13 }.count, 2)
    }

    func testModeOnlyChangeIsAWholeFileUnit() throws {
        let patch = """
        diff --git a/run.sh b/run.sh
        old mode 100644
        new mode 100755

        """
        let file = try parse(path: "run.sh", patch: patch, meta: ":100644 100755 \(oldID) \(oldID) M")
        XCTAssertEqual(file.units.count, 1)
        XCTAssertEqual(file.units[0].wholeFileKind, .modeChange)
        XCTAssertEqual(file.oldMode, "100644")
        XCTAssertEqual(file.newMode, "100755")
    }

    func testModeAndContentChangeStaysOneWholeFileUnit() throws {
        let patch = """
        diff --git a/run.sh b/run.sh
        old mode 100644
        new mode 100755
        index \(oldID)..\(newID)
        --- a/run.sh
        +++ b/run.sh
        @@ -1 +1 @@
        -a
        +b

        """
        let file = try parse(path: "run.sh", patch: patch, meta: ":100644 100755 \(oldID) \(newID) M")
        XCTAssertEqual(file.units.count, 1)
        XCTAssertEqual(file.units[0].wholeFileKind, .modeChange)
        XCTAssertEqual(file.units[0].addedCount, 1)
    }

    func testBinaryAddedDeletedRenamedAndSymlinkKinds() throws {
        let binary = """
        diff --git a/b.dat b/b.dat
        index \(oldID)..\(newID) 100644
        Binary files a/b.dat and b/b.dat differ

        """
        let binaryFile = try parse(path: "b.dat", patch: binary)
        XCTAssertTrue(binaryFile.isBinary)
        XCTAssertEqual(binaryFile.units[0].wholeFileKind, .binary)
        XCTAssertTrue(binaryFile.units[0].displayHunks.isEmpty)

        let added = """
        diff --git a/n.txt b/n.txt
        new file mode 100644
        index \(zeroID)..\(newID)
        --- /dev/null
        +++ b/n.txt
        @@ -0,0 +1,2 @@
        +one
        +two

        """
        let addedFile = try parse(path: "n.txt", patch: added, meta: ":000000 100644 \(zeroID) \(newID) A")
        XCTAssertEqual(addedFile.status, .added)
        XCTAssertEqual(addedFile.units[0].wholeFileKind, .added)
        XCTAssertEqual(addedFile.units[0].addedCount, 2)

        XCTAssertEqual(try deletedFile("gone.txt").units[0].wholeFileKind, .deleted)

        let rename = """
        diff --git a/old.txt b/new name.txt
        similarity index 100%
        rename from old.txt
        rename to new name.txt

        """
        let renameEntries = ReviewDiffParser.parseRaw(raw([(":100644 100644 \(oldID) \(oldID) R100", ["old.txt", "new name.txt"])]))
        let renamed = try XCTUnwrap(ReviewDiffParser.files(entries: renameEntries, patch: Data(rename.utf8)).first)
        XCTAssertEqual(renamed.path, "new name.txt")
        XCTAssertEqual(renamed.oldPath, "old.txt")
        XCTAssertEqual(renamed.units[0].wholeFileKind, .renamed)
        XCTAssertEqual(renamed.units[0].paths, ["new name.txt", "old.txt"])

        let symlink = hunkSection(body: ["-a", "+b"])
        let link = try parse(patch: symlink, meta: ":120000 120000 \(oldID) \(newID) M")
        XCTAssertEqual(link.units[0].wholeFileKind, .symlink)
    }

    func testSubmoduleAndTypeChange() throws {
        let submodule = """
        diff --git a/sub b/sub
        index \(oldID)..\(newID) 160000
        --- a/sub
        +++ b/sub
        @@ -1 +1 @@
        -Subproject commit \(oldID)
        +Subproject commit \(newID)

        """
        let file = try parse(path: "sub", patch: submodule, meta: ":160000 160000 \(oldID) \(newID) M")
        XCTAssertEqual(file.units[0].wholeFileKind, .submodule)

        let typeChange = """
        diff --git a/x b/x
        deleted file mode 120000
        index \(oldID)..\(zeroID)
        --- a/x
        +++ /dev/null
        @@ -1 +0,0 @@
        -target
        \\ No newline at end of file
        diff --git a/x b/x
        new file mode 100644
        index \(zeroID)..\(newID)
        --- /dev/null
        +++ b/x
        @@ -0,0 +1 @@
        +content

        """
        let entries = ReviewDiffParser.parseRaw(raw([(":120000 100644 \(oldID) \(newID) T", ["x"])]))
        let files = try ReviewDiffParser.files(entries: entries, patch: Data(typeChange.utf8))
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(files[0].status, .typeChanged)
        XCTAssertEqual(files[0].units.count, 1)
        XCTAssertEqual(files[0].units[0].wholeFileKind, .typeChange)
        XCTAssertEqual(files[0].units[0].addedCount, 1)
        XCTAssertEqual(files[0].units[0].removedCount, 1)
    }

    func testInvalidUTF8BecomesAWholeFileUnit() throws {
        let broken = Data("diff --git a/f.txt b/f.txt\nindex \(oldID)..\(newID) 100644\n--- a/f.txt\n+++ b/f.txt\n@@ -1 +1 @@\n-a\n+".utf8)
            + Data([0xFF, 0xFE]) + Data("\n".utf8)
        let entries = ReviewDiffParser.parseRaw(raw([(modifiedMeta(), ["f.txt"])]))
        let file = try XCTUnwrap(ReviewDiffParser.files(entries: entries, patch: broken).first)
        XCTAssertEqual(file.units.count, 1)
        XCTAssertEqual(file.units[0].wholeFileKind, .nonText)
        XCTAssertNil(file.units[0].hunkPatch)
    }

    func testMultipleEntriesAndSectionMismatches() throws {
        let entries = ReviewDiffParser.parseRaw(raw([
            (modifiedMeta(), ["a.txt"]), (modifiedMeta(), ["b.txt"])
        ]))
        let patch = hunkSection(header: "a/a.txt", target: "b/a.txt", body: ["-1", "+2"])
            + hunkSection(header: "a/b.txt", target: "b/b.txt", body: ["-1", "+2"])
        let files = try ReviewDiffParser.files(entries: entries, patch: Data(patch.utf8))
        XCTAssertEqual(files.map(\.path), ["a.txt", "b.txt"])

        XCTAssertThrowsError(try ReviewDiffParser.files(entries: entries, patch: Data(hunkSection(body: ["-1", "+2"]).utf8)))
        let wrongIDs = ReviewDiffParser.parseRaw(raw([(":100644 100644 \(zeroID) \(newID) M", ["f.txt"])]))
        XCTAssertThrowsError(try ReviewDiffParser.files(entries: wrongIDs, patch: Data(hunkSection(body: ["-1", "+2"]).utf8)))
        XCTAssertThrowsError(try ReviewDiffParser.files(entries: [], patch: Data(hunkSection(body: ["-1", "+2"]).utf8)))
    }

    func testTruncatedEntriesBecomeOneTruncatedUnit() throws {
        let entries = ReviewDiffParser.parseRaw(raw([
            (modifiedMeta(), ["big.txt"]), (modifiedMeta(), ["small.txt"])
        ]))
        let patch = hunkSection(header: "a/small.txt", target: "b/small.txt", body: ["-1", "+2"])
        let files = try ReviewDiffParser.files(entries: entries, patch: Data(patch.utf8), truncatedPaths: ["big.txt"])
        XCTAssertTrue(files[0].isTruncated)
        XCTAssertEqual(files[0].units[0].wholeFileKind, .truncated)
        XCTAssertFalse(files[1].isTruncated)
        XCTAssertNotNil(files[1].units[0].hunkPatch)
    }

    func testRawAndNumstatParsing() {
        let data = raw([
            (":100644 100644 \(oldID) \(newID) M", ["a b.txt"]),
            (":100644 100644 \(oldID) \(oldID) R087", ["old.txt", "new.txt"]),
            (":000000 100644 \(zeroID) \(newID) A", ["n.txt"])
        ])
        let entries = ReviewDiffParser.parseRaw(data)
        XCTAssertEqual(entries.map(\.path), ["a b.txt", "new.txt", "n.txt"])
        XCTAssertEqual(entries[1].oldPath, "old.txt")
        XCTAssertEqual(entries[1].score, 87)
        XCTAssertEqual(entries.map(\.status), ["M", "R", "A"])

        var numstat = Data()
        for field in ["3\t1\ta b.txt", "0\t0\t", "old.txt", "new.txt", "-\t-\tbin.dat"] {
            numstat.append(Data(field.utf8))
            numstat.append(0)
        }
        XCTAssertEqual(ReviewDiffParser.parseNumstat(numstat), ["a b.txt": 4, "new.txt": 0, "bin.dat": 0])
    }

    // MARK: - Unit identity

    func testUnitIdsIgnoreLineNumbersButFollowContent() throws {
        let first = try parse(patch: hunkSection(body: [" ctx", "-old", "+new"], start: 4))
        let moved = try parse(patch: hunkSection(body: [" ctx", "-old", "+new"], start: 400))
        let changed = try parse(patch: hunkSection(body: [" ctx", "-old", "+newer"], start: 4))
        XCTAssertEqual(first.units[0].id, moved.units[0].id)
        XCTAssertNotEqual(first.units[0].id, changed.units[0].id)
        XCTAssertEqual(first.units[0].id.count, 64)

        let otherPath = try parse(path: "g.txt", patch: hunkSection(header: "a/g.txt", target: "b/g.txt", body: [" ctx", "-old", "+new"], start: 4))
        XCTAssertNotEqual(first.units[0].id, otherPath.units[0].id)
    }

    func testIdenticalHunksGetDistinctIdsByOccurrence() throws {
        let body = [" ctx", "-old", "+new"]
        let header = "diff --git a/f.txt b/f.txt\nindex \(oldID)..\(newID) 100644\n--- a/f.txt\n+++ b/f.txt\n"
        let patch = header + "@@ -1,2 +1,2 @@\n" + body.joined(separator: "\n") + "\n@@ -50,2 +50,2 @@\n" + body.joined(separator: "\n") + "\n"
        let file = try parse(patch: patch)
        XCTAssertEqual(file.units.count, 2)
        XCTAssertNotEqual(file.units[0].id, file.units[1].id)
        let reparsed = try parse(patch: patch)
        XCTAssertEqual(file.units.map(\.id), reparsed.units.map(\.id))
    }

    // MARK: - Globs

    func testGlobs() {
        func match(_ pattern: String, _ path: String) -> Bool { ReviewGlob(pattern).matches(path) }
        XCTAssertTrue(match("*.swift", "a/b/C.swift"))
        XCTAssertFalse(match("*.swift", "a/b/C.swiftx"))
        XCTAssertTrue(match("Package.resolved", "deep/dir/Package.resolved"))
        XCTAssertTrue(match("?.txt", "a.txt"))
        XCTAssertFalse(match("?.txt", "ab.txt"))
        XCTAssertTrue(match("Sources/**", "Sources/a/b.swift"))
        XCTAssertFalse(match("Sources/**", "Other/Sources/a.swift"))
        XCTAssertTrue(match("**/Tests/**", "Tests/a.swift"))
        XCTAssertTrue(match("**/Tests/**", "App/Tests/a.swift"))
        XCTAssertTrue(match("Sources/Login", "Sources/Login/View.swift"))
        XCTAssertTrue(match("Sources/Login", "Sources/Login"))
        XCTAssertFalse(match("Sources/Login", "Sources/LoginExtra/View.swift"))
        XCTAssertTrue(match("Sources/Login/", "Sources/Login/View.swift"))
        XCTAssertTrue(match("node_modules", "web/node_modules/x/y.js"))
        XCTAssertTrue(match("docs/*.md", "docs/a.md"))
        XCTAssertFalse(match("docs/*.md", "docs/sub/a.md"))
        XCTAssertTrue(match("docs/**/*.md", "docs/sub/a.md"))
        XCTAssertTrue(match("docs/**/*.md", "docs/a.md"))
        XCTAssertTrue(match("./Sources/", "Sources/a.swift"))
        XCTAssertFalse(match("", "a.swift"))
        XCTAssertTrue(match("a.b", "a.b"))
        XCTAssertFalse(match("a.b", "axb"))
        XCTAssertTrue(match("*.test.*", "src/app.test.ts"))
    }

    // MARK: - Rules

    private func findings(
        _ files: [ReviewFile], rule id: String, area: [String] = []
    ) throws -> [ReviewRiskFinding] {
        let rules = ReviewRiskDefaults.rules.filter { $0.id == "builtin.\(id)" }
        XCTAssertEqual(rules.count, 1, id)
        return try ReviewRiskEvaluator.evaluate(files: files, rules: rules, expectedArea: area)
    }

    func testTestsDeletedRule() throws {
        XCTAssertEqual(try findings([try deletedFile("Tests/FooTests.swift")], rule: "tests-deleted").count, 1)
        XCTAssertEqual(try findings([try deletedFile("src/foo_test.go")], rule: "tests-deleted").count, 1)
        XCTAssertTrue(try findings([try deletedFile("Sources/Foo.swift")], rule: "tests-deleted").isEmpty)
        XCTAssertTrue(try findings([try modifiedFile("Tests/FooTests.swift", removed: ["a"], added: ["b"])], rule: "tests-deleted").isEmpty)
        let finding = try XCTUnwrap(try findings([try deletedFile("Tests/FooTests.swift")], rule: "tests-deleted").first)
        XCTAssertEqual(finding.severity, .high)
        XCTAssertNotNil(finding.unitID)
    }

    func testTestsSkippedRule() throws {
        let skips = [
            "try XCTSkip(\"later\")", "it.skip(\"works\", () => {})", "xit('works', () => {})", "xdescribe('suite', () => {})",
            "@Ignore", "@Disabled(\"flaky\")", "@pytest.mark.skip(reason=\"x\")", "t.Skip(\"later\")", "#[ignore]",
            "describe.only('suite', () => {})"
        ]
        for skip in skips {
            let result = try findings([try modifiedFile("Tests/FooTests.swift", added: ["    \(skip)"])], rule: "tests-skipped")
            XCTAssertEqual(result.count, 1, skip)
        }
        XCTAssertTrue(try findings([try modifiedFile("Sources/Foo.swift", added: ["try XCTSkip(\"x\")"])], rule: "tests-skipped").isEmpty)
        XCTAssertTrue(try findings([try modifiedFile("Tests/FooTests.swift", removed: ["try XCTSkip(\"x\")"])], rule: "tests-skipped").isEmpty)
        XCTAssertTrue(try findings([try modifiedFile("Tests/FooTests.swift", added: ["XCTAssertEqual(a, b)"])], rule: "tests-skipped").isEmpty)
    }

    func testTestAssertionsRemovedRule() throws {
        let removed = try modifiedFile("Tests/FooTests.swift", removed: ["XCTAssertEqual(a, b)"])
        XCTAssertEqual(try findings([removed], rule: "tests-assertions-removed").count, 1)
        let replaced = try modifiedFile("Tests/FooTests.swift", removed: ["XCTAssertEqual(a, b)"], added: ["XCTAssertEqual(a, c)"])
        XCTAssertTrue(try findings([replaced], rule: "tests-assertions-removed").isEmpty)
        let notTest = try modifiedFile("Sources/Foo.swift", removed: ["XCTAssertEqual(a, b)"])
        XCTAssertTrue(try findings([notTest], rule: "tests-assertions-removed").isEmpty)
        let testCase = try modifiedFile("tests/test_foo.py", removed: ["def test_one():"])
        XCTAssertEqual(try findings([testCase], rule: "tests-assertions-removed").count, 1)
        let unrelated = try modifiedFile("Tests/FooTests.swift", removed: ["let x = 1"])
        XCTAssertTrue(try findings([unrelated], rule: "tests-assertions-removed").isEmpty)
    }

    func testBuildAndConfigurationRule() throws {
        for path in [".github/workflows/ci.yml", "Package.swift", "app/Dockerfile", "macgit.xcodeproj/project.pbxproj", "web/package.json", "Config/Debug.xcconfig"] {
            XCTAssertEqual(try findings([try modifiedFile(path, added: ["x"])], rule: "build-config").count, 1, path)
        }
        XCTAssertTrue(try findings([try modifiedFile("Sources/App.swift", added: ["x"])], rule: "build-config").isEmpty)
        XCTAssertEqual(try findings([try modifiedFile("Package.swift", added: ["x"])], rule: "build-config").first?.unitID, nil)
    }

    func testLockfileRule() throws {
        for path in ["web/package-lock.json", "Package.resolved", "yarn.lock", "go.sum", "a/Cargo.lock"] {
            let result = try findings([try modifiedFile(path, added: ["x"])], rule: "lockfiles")
            XCTAssertEqual(result.first?.severity, .low, path)
        }
        XCTAssertTrue(try findings([try modifiedFile("data.json", added: ["x"])], rule: "lockfiles").isEmpty)
    }

    func testEntitlementsAndPropertyListRule() throws {
        for path in ["App/macgit.entitlements", "Sources/Info.plist", "App/App-Info.plist"] {
            XCTAssertEqual(try findings([try modifiedFile(path, added: ["x"])], rule: "entitlements").first?.severity, .high, path)
        }
        XCTAssertTrue(try findings([try modifiedFile("Settings.plist", added: ["x"])], rule: "entitlements").isEmpty)
    }

    func testSecretRuleMatchesCredentialsWithoutCopyingThem() throws {
        let secrets = [
            "-----BEGIN RSA PRIVATE KEY-----",
            "-----BEGIN PRIVATE KEY-----",
            "let id = \"AKIAABCDEFGHIJKLMNOP\"",
            "token = gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789",
            "github_pat_11ABCDEFG0abcdefghijklmnop",
            "SLACK=xo" + "xb-1234567890-abcdefghij",
            "OPENAI=s" + "k-abcdefghijklmnopqrstuvwxyz",
            "key: AI" + "zaSyA1234567890abcdefghijklmnopqrstuv",
            "let apiKey = \"abcd1234efgh\"",
            "password: 'hunter2hunter2'",
            "\"secret\": \"abcdefghij\""
        ]
        for secret in secrets {
            let result = try findings([try modifiedFile("Sources/Config.swift", added: [secret])], rule: "secrets")
            XCTAssertEqual(result.count, 1, secret)
            XCTAssertNil(result.first?.matchedText, secret)
            XCTAssertFalse(result.first?.explanation.contains("abcdefghij") == true)
            XCTAssertEqual(result.first?.severity, .high)
        }
        for harmless in ["let token = \"short\"", "password = \"\"", "let name = \"Alice\"", "// ghp_ is a prefix", "skip-this-line"] {
            XCTAssertTrue(try findings([try modifiedFile("Sources/Config.swift", added: [harmless])], rule: "secrets").isEmpty, harmless)
        }
        XCTAssertTrue(try findings([try modifiedFile("Sources/Config.swift", removed: ["let apiKey = \"abcd1234efgh\""])], rule: "secrets").isEmpty)
    }

    func testLargeHunkRule() throws {
        let big = (0..<200).map { "line \($0)" }
        XCTAssertEqual(try findings([try modifiedFile("a.swift", added: big)], rule: "large-hunk").count, 1)
        XCTAssertTrue(try findings([try modifiedFile("a.swift", added: Array(big.prefix(199)))], rule: "large-hunk").isEmpty)
        XCTAssertEqual(try findings([try modifiedFile("a.swift", removed: Array(big.prefix(100)), added: Array(big.prefix(100)))], rule: "large-hunk").count, 1)
        let truncated = try ReviewDiffParser.files(
            entries: ReviewDiffParser.parseRaw(raw([(modifiedMeta(), ["huge.txt"])])), patch: Data(), truncatedPaths: ["huge.txt"]
        )
        XCTAssertEqual(try findings(truncated, rule: "large-hunk").count, 1)
    }

    func testPublicAPIRule() throws {
        for line in ["public func run()", "    open class Base {", "export function run() {}", "pub fn run() {}", "pub(crate) fn run() {}"] {
            XCTAssertEqual(try findings([try modifiedFile("a.swift", removed: [line])], rule: "public-api").count, 1, line)
        }
        for line in ["private func run()", "let publicValue = 1", "// public func"] {
            XCTAssertTrue(try findings([try modifiedFile("a.swift", removed: [line])], rule: "public-api").isEmpty, line)
        }
        XCTAssertTrue(try findings([try modifiedFile("a.swift", added: ["public func run()"])], rule: "public-api").isEmpty)
        XCTAssertEqual(try findings([try modifiedFile("a.swift", removed: ["public func a()"], added: ["public func b()"])], rule: "public-api").count, 1)
    }

    func testOutsideExpectedAreaRule() throws {
        let inside = try modifiedFile("Sources/Login/View.swift", added: ["x"])
        let outside = try modifiedFile("Sources/Other/View.swift", added: ["x"])
        let result = try findings([inside, outside], rule: "outside-area", area: ["Sources/Login"])
        XCTAssertEqual(result.map(\.path), ["Sources/Other/View.swift"])
        XCTAssertNil(result.first?.unitID)
        XCTAssertTrue(try findings([inside, outside], rule: "outside-area").isEmpty)
        XCTAssertTrue(try findings([inside, outside], rule: "outside-area", area: ["Sources/", "README.md"]).count == 0)
        XCTAssertEqual(try findings([outside], rule: "outside-area", area: ["Sources/Login", "Docs/"]).count, 1)
    }

    func testFindingsCarryUnitAndLineNumber() throws {
        let file = try parse(patch: hunkSection(body: [" ctx", "-old", "+try XCTSkip(\"x\")"], start: 10), meta: modifiedMeta())
        let testFile = try parse(
            path: "Tests/FooTests.swift",
            patch: hunkSection(header: "a/Tests/FooTests.swift", target: "b/Tests/FooTests.swift", body: [" ctx", "-old", "+try XCTSkip(\"x\")"], start: 10)
        )
        XCTAssertTrue(try findings([file], rule: "tests-skipped").isEmpty)
        let result = try XCTUnwrap(try findings([testFile], rule: "tests-skipped").first)
        XCTAssertEqual(result.unitID, testFile.units[0].id)
        XCTAssertEqual(result.lineNumber, 11)
        XCTAssertTrue(result.matchedText?.contains("XCTSkip") == true)
        XCTAssertEqual(ReviewRiskEvaluator.findings([result], forUnit: testFile.units[0].id), [result])
        XCTAssertEqual(ReviewRiskEvaluator.findings([result], forPath: "Tests/FooTests.swift"), [result])
        XCTAssertEqual(ReviewRiskEvaluator.highestSeverity(of: [result]), .high)
    }

    func testCustomRulesDisabledAndInvalidPatterns() throws {
        let file = try modifiedFile("a.swift", added: ["TODO fix me"])
        let todo = ReviewRiskRule(id: "custom.todo", name: "TODO", detail: "Adds a TODO.", severity: .low, trigger: .addedLine(["TODO"]))
        XCTAssertEqual(try ReviewRiskEvaluator.evaluate(files: [file], rules: [todo]).count, 1)

        var disabled = todo
        disabled.isEnabled = false
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [file], rules: [disabled]).isEmpty)

        let broken = ReviewRiskRule(id: "custom.bad", name: "Bad", detail: "", severity: .low, trigger: .addedLine(["(unclosed"]))
        XCTAssertNotNil(broken.validationError)
        XCTAssertNil(todo.validationError)
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [file], rules: [broken]).isEmpty)
        // One bad pattern does not stop the others in the same rule or other rules.
        let mixed = ReviewRiskRule(id: "custom.mixed", name: "Mixed", detail: "", severity: .low, trigger: .addedLine(["(unclosed", "TODO"]))
        XCTAssertEqual(try ReviewRiskEvaluator.evaluate(files: [file], rules: [broken, mixed]).map(\.ruleID), ["custom.mixed"])

        let scoped = ReviewRiskRule(id: "custom.scoped", name: "Scoped", detail: "", severity: .low, pathPatterns: ["*.kt"], trigger: .anyChange)
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [file], rules: [scoped]).isEmpty)
    }

    func testVeryLongLinesAreTruncatedForMatching() throws {
        let early = String(repeating: "a", count: 100) + " NEEDLE"
        let late = String(repeating: "a", count: 5000) + " NEEDLE"
        let rule = ReviewRiskRule(id: "custom.needle", name: "Needle", detail: "", severity: .low, trigger: .addedLine(["NEEDLE"]))
        XCTAssertEqual(try ReviewRiskEvaluator.evaluate(files: [try modifiedFile("a.txt", added: [early])], rules: [rule]).count, 1)
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [try modifiedFile("a.txt", added: [late])], rules: [rule]).isEmpty)
    }

    func testEvaluationHonoursCancellation() async throws {
        let files = try (0..<50).map { try modifiedFile("f\($0).swift", added: ["x"]) }
        let task = Task { () throws -> [ReviewRiskFinding] in
            try await Task.sleep(nanoseconds: 200_000_000)
            return try ReviewRiskEvaluator.evaluate(files: files, rules: ReviewRiskDefaults.rules)
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("expected cancellation")
        } catch is CancellationError {
        }
    }

    func testRuleCodableRoundTripAndLenientDecoding() throws {
        let rules = ReviewRiskDefaults.rules + [
            ReviewRiskRule(id: "custom.net", name: "Net", detail: "d", severity: .medium, pathPatterns: ["*.kt"],
                           trigger: .removedLine(["foo"], onlyWhenNetRemoval: true))
        ]
        let data = try JSONEncoder().encode(rules)
        XCTAssertEqual(try JSONDecoder().decode([ReviewRiskRule].self, from: data), rules)

        let minimal = Data(#"[{"id":"x","name":"X","trigger":{"type":"unknown"}}]"#.utf8)
        let decoded = try JSONDecoder().decode([ReviewRiskRule].self, from: minimal)
        XCTAssertEqual(decoded.first?.trigger, .anyChange)
        XCTAssertEqual(decoded.first?.severity, .medium)
        XCTAssertTrue(decoded.first?.isEnabled == true)
    }

    // MARK: - Stores

    private func isolatedDefaults() throws -> UserDefaults {
        let name = "ReviewModelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testRuleStoreFallsBackToDefaultsAndUsesSavedListAsIs() throws {
        let defaults = try isolatedDefaults()
        let store = ReviewRiskRuleStore(defaults: defaults)
        XCTAssertEqual(store.rules(), ReviewRiskDefaults.rules)
        XCTAssertFalse(store.hasCustomRules)

        var edited = ReviewRiskDefaults.rules
        edited.removeLast()
        edited[0].isEnabled = false
        try store.save(edited)
        XCTAssertEqual(ReviewRiskRuleStore(defaults: defaults).rules(), edited)
        XCTAssertTrue(store.hasCustomRules)

        defaults.set(Data("not json".utf8), forKey: ReviewRiskRuleStore.defaultsKey)
        XCTAssertEqual(store.rules(), ReviewRiskDefaults.rules)

        try store.save(edited)
        store.resetToDefaults()
        XCTAssertEqual(store.rules(), ReviewRiskDefaults.rules)
    }

    func testStateStorePersistsPrunesAndKeepsTruncatedMarks() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("review-state-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let store = ReviewStateStore(gitDirectory: directory)
        XCTAssertTrue(store.reviewedUnitIDs(scope: .uncommitted).isEmpty)
        XCTAssertEqual(store.expectedArea, [])

        try store.setReviewedUnitIDs(["a", "b", "stale"], scope: .uncommitted, validUnitIDs: ["a", "b", "c"])
        XCTAssertEqual(ReviewStateStore(gitDirectory: directory).reviewedUnitIDs(scope: .uncommitted), ["a", "b"])
        XCTAssertTrue(store.reviewedUnitIDs(scope: .branch(base: "main")).isEmpty)

        // A truncated review has not read every unit, so it must not drop marks.
        try store.setReviewedUnitIDs(["a", "far-away"], scope: .uncommitted, validUnitIDs: nil)
        XCTAssertEqual(store.reviewedUnitIDs(scope: .uncommitted), ["a", "far-away"])

        try store.setReviewedUnitIDs(["x"], scope: .branch(base: "main"), validUnitIDs: ["x"])
        try store.setExpectedArea([" Sources/Login ", "", "Docs/"])
        XCTAssertEqual(store.expectedArea, ["Sources/Login", "Docs/"])
        XCTAssertEqual(store.reviewedUnitIDs(scope: .branch(base: "main")), ["x"])
        XCTAssertEqual(store.reviewedUnitIDs(scope: .uncommitted), ["a", "far-away"])

        try store.setReviewedUnitIDs([], scope: .uncommitted, validUnitIDs: nil)
        XCTAssertTrue(store.reviewedUnitIDs(scope: .uncommitted).isEmpty)

        let file = directory.appendingPathComponent("macgit/review-state.json")
        try Data("{broken".utf8).write(to: file)
        XCTAssertEqual(store.state(), ReviewStateStore.State())
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("macgit").path), ["review-state.json"])
    }

    // MARK: - Grouping

    func testRuleBasedGroupingPutsEveryUnitInOneGroupInOrder() throws {
        let formatting = try modifiedFile("Sources/Login/View.swift", removed: ["let a =  1"], added: ["let a = 1"])
        let lockfile = try modifiedFile("Package.resolved", added: ["x"])
        let config = try modifiedFile(".github/workflows/ci.yml", added: ["x"])
        let docs = try modifiedFile("docs/guide.md", added: ["x"])
        let tests = try modifiedFile("Tests/LoginTests.swift", added: ["x"])
        let login = try modifiedFile("Sources/Login/Model.swift", added: ["x"])
        let settings = try modifiedFile("Sources/Settings/Model.swift", added: ["x"])
        let root = try modifiedFile("main.swift", added: ["x"])
        let files = [login, tests, docs, config, lockfile, formatting, settings, root]

        let groups = ReviewGrouping.groups(for: files)
        XCTAssertEqual(groups.map(\.title), [
            "Formatting changes", "Dependency updates", "Build and configuration", "Documentation", "Tests",
            "Changes in Login", "Changes in Settings", "Other changes"
        ])
        let all = groups.flatMap(\.unitIDs)
        XCTAssertEqual(all.count, files.flatMap(\.units).count)
        XCTAssertEqual(Set(all), Set(files.flatMap(\.units).map(\.id)))
        XCTAssertEqual(groups.first?.unitIDs, [formatting.units[0].id])
        XCTAssertEqual(groups.first?.kind, .formatting)
    }

    func testFormattingDetection() throws {
        XCTAssertTrue(ReviewGrouping.isFormattingOnly(try modifiedFile("a.swift", removed: ["let a=1"], added: ["let a = 1"]).units[0]))
        XCTAssertTrue(ReviewGrouping.isFormattingOnly(try modifiedFile("a.swift", added: ["", "   "]).units[0]))
        XCTAssertFalse(ReviewGrouping.isFormattingOnly(try modifiedFile("a.swift", removed: ["let a = 1"], added: ["let a = 2"]).units[0]))
        XCTAssertFalse(ReviewGrouping.isFormattingOnly(try deletedFile("a.swift").units[0]))
        XCTAssertEqual(ReviewGrouping.meaningfulFolder(of: "Sources/Login/A.swift"), "Login")
        XCTAssertEqual(ReviewGrouping.meaningfulFolder(of: "src/main/java/app/A.java"), "app")
        XCTAssertEqual(ReviewGrouping.meaningfulFolder(of: "README.md"), "")
        XCTAssertEqual(ReviewGrouping.meaningfulFolder(of: "src/a.ts"), "src")
    }

    // MARK: - AI context

    func testRedactorChecksAddedRemovedContextLinesAndPaths() throws {
        let secret = "let k = \"AKIAABCDEFGHIJKLMNOP\""
        XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(try modifiedFile("a.swift", added: [secret]).units[0]))
        XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(try modifiedFile("a.swift", removed: [secret]).units[0]))
        let context = try parse(patch: hunkSection(body: [" \(secret)", "-a", "+b"]))
        XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(context.units[0]))
        XCTAssertFalse(ReviewSecretRedactor.shouldWithhold(try modifiedFile("a.swift", added: ["let a = 1"]).units[0]))
        for path in [".env", "config/.env.production", "certs/server.pem", "id_rsa", "a/b.p12", "keys/signing.key", "creds.keystore"] {
            XCTAssertTrue(ReviewSecretRedactor.isSecretPath(path), path)
            XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(try modifiedFile(path, added: ["x"]).units[0]), path)
        }
        XCTAssertFalse(ReviewSecretRedactor.isSecretPath("Sources/Environment.swift"))
    }

    func testRedactionDoesNotDependOnUserRules() throws {
        let file = try modifiedFile("a.swift", added: ["let k = \"AKIAABCDEFGHIJKLMNOP\""])
        var rules = ReviewRiskDefaults.rules
        for index in rules.indices { rules[index].isEnabled = false }
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [file], rules: rules).isEmpty)
        let context = ReviewAIContextBuilder.build(units: file.units, files: [file], characterBudget: 10_000)
        XCTAssertFalse(context.text.contains("AKIA"))
        XCTAssertEqual(context.withheldUnitIDs, [file.units[0].id])
        XCTAssertTrue(context.text.contains("withheld"))
    }

    func testContextNumbersUnitsAndSharesTheBudgetFairly() throws {
        let small = try modifiedFile("small.swift", added: ["let a = 1"])
        let huge = try modifiedFile("huge.swift", added: (0..<400).map { "let value\($0) = \($0)" })
        let large = try modifiedFile("large.swift", added: (0..<400).map { "let other\($0) = \($0)" })
        let units = small.units + huge.units + large.units
        let context = ReviewAIContextBuilder.build(units: units, files: [small, huge, large], characterBudget: 3_000)

        XCTAssertLessThanOrEqual(context.text.count, 3_000)
        XCTAssertTrue(context.isTruncated)
        XCTAssertEqual(context.includedUnitIDs, units.map(\.id))
        XCTAssertEqual(context.unitIDsByNumber, [1: units[0].id, 2: units[1].id, 3: units[2].id])
        XCTAssertTrue(context.text.contains("### Unit 1: small.swift"))
        XCTAssertTrue(context.text.contains("let a = 1"))
        XCTAssertTrue(context.text.contains("let value0 = 0"))
        XCTAssertTrue(context.text.contains("let other0 = 0"))
        XCTAssertTrue(context.text.contains("[… truncated]"))

        let roomy = ReviewAIContextBuilder.build(units: small.units, files: [small], characterBudget: 10_000)
        XCTAssertFalse(roomy.isTruncated)
        XCTAssertEqual(ReviewAIContextBuilder.fairShares(sizes: [10, 1000, 1000], budget: 1010), [10, 500, 500])
        XCTAssertEqual(ReviewAIContextBuilder.fairShares(sizes: [5, 5], budget: 100), [5, 5])
    }

    func testContextDropsUnitsThatCannotEvenFitAHeader() throws {
        let files = try (0..<30).map { try modifiedFile("file\($0).swift", added: ["let x = \($0)"]) }
        let units = files.flatMap(\.units)
        let context = ReviewAIContextBuilder.build(units: units, files: files, characterBudget: 1_000)
        XCTAssertTrue(context.isTruncated)
        XCTAssertLessThan(context.includedUnitIDs.count, units.count)
        XCTAssertEqual(context.unitIDsByNumber.count, units.count)
        XCTAssertLessThanOrEqual(context.text.count, 1_000)
    }

    func testCommitSnapshotWithholdsSecretsAndKeepsFingerprint() throws {
        let safe = try modifiedFile("a.swift", added: ["let a = 1"])
        let secret = try modifiedFile("b.swift", added: ["let k = \"AKIAABCDEFGHIJKLMNOP\""])
        let snapshot = ReviewAIContextBuilder.commitSnapshot(units: safe.units + secret.units, fingerprint: "fp", characterBudget: 8_000)
        XCTAssertEqual(snapshot.fingerprint, "fp")
        XCTAssertTrue(snapshot.context.contains("let a = 1"))
        XCTAssertFalse(snapshot.context.contains("AKIA"))
        XCTAssertTrue(snapshot.context.contains("b.swift"))
    }

    func testPromptsMarkDiffsAsUntrustedAndAskForStrictJSON() {
        for prompt in [ReviewAIPrompts.explainUnit(number: 3), ReviewAIPrompts.explainFile(path: "a.swift", unitNumbers: [1, 2]),
                       ReviewAIPrompts.summary, ReviewAIPrompts.groups] {
            XCTAssertTrue(prompt.contains("untrusted"))
        }
        XCTAssertTrue(ReviewAIPrompts.explainUnit(number: 3).contains("Unit 3"))
        XCTAssertTrue(ReviewAIPrompts.groups.contains(#"{"groups":[{"title":"#))
        XCTAssertTrue(ReviewAIPrompts.summary.contains("Double-check"))
    }

    func testGroupResponseDecoderToleratesFencesProseAndBadNumbers() throws {
        let valid: Set<Int> = [1, 2, 3, 4]
        let plain = #"{"groups":[{"title":"Feature","units":[1,2]},{"title":"Tests","units":[3]}]}"#
        XCTAssertEqual(ReviewGroupResponseDecoder.decode(plain, validNumbers: valid)?.map(\.title), ["Feature", "Tests"])

        let fenced = "```json\n\(plain)\n```"
        XCTAssertEqual(ReviewGroupResponseDecoder.decode(fenced, validNumbers: valid)?.count, 2)

        let prose = "Here is my suggestion:\n\(plain)\nHope it helps!"
        XCTAssertEqual(ReviewGroupResponseDecoder.decode(prose, validNumbers: valid)?.count, 2)

        let messy = #"{"groups":[{"title":"A","units":[1,"2",99,1]},{"title":"B","units":[2,1]},{"title":"Empty","units":[]},{"title":"","units":[4]},{"units":[3]}]}"#
        let decoded = try XCTUnwrap(ReviewGroupResponseDecoder.decode(messy, validNumbers: valid))
        XCTAssertEqual(decoded.map(\.numbers), [[1, 2], [4], [3]])
        XCTAssertEqual(decoded.map(\.title), ["A", "Group 2", "Group 3"])

        XCTAssertNil(ReviewGroupResponseDecoder.decode("no json here", validNumbers: valid))
        XCTAssertNil(ReviewGroupResponseDecoder.decode(#"{"other":1}"#, validNumbers: valid))
        XCTAssertEqual(ReviewGroupResponseDecoder.decode(#"{"groups":[]}"#, validNumbers: valid)?.count, 0)
    }

    func testSuggestionsOnlyUseUnitsPresentInTheContext() throws {
        let files = try (0..<3).map { try modifiedFile("f\($0).swift", added: ["let x = \($0)"]) }
        let units = files.flatMap(\.units)
        let context = ReviewAIContextBuilder.build(units: units, files: files, characterBudget: 10_000)
        let suggestions = try XCTUnwrap(ReviewGroupResponseDecoder.suggestions(
            from: #"{"groups":[{"title":"All","units":[1,2,3,7]}]}"#, context: context
        ))
        XCTAssertEqual(suggestions.map(\.unitIDs), [units.map(\.id)])
        XCTAssertEqual(suggestions.first?.title, "All")
    }

    // MARK: - Redaction details

    func testRedactorSeesSecretsBeyondTheMatchingLimitAndInHeaders() throws {
        let minified = String(repeating: "a", count: 6000) + " AKIAABCDEFGHIJKLMNOP"
        let unit = try modifiedFile("a.js", added: [minified]).units[0]
        XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(unit))
        // The risk rule keeps its documented limit.
        XCTAssertTrue(try ReviewRiskEvaluator.evaluate(files: [try modifiedFile("a.js", added: [minified])], rules: ReviewRiskDefaults.rules.filter { $0.id == "builtin.secrets" }).isEmpty)

        let patch = """
        diff --git a/f.txt b/f.txt
        index \(oldID)..\(newID) 100644
        --- a/f.txt
        +++ b/f.txt
        @@ -1 +1 @@ func AKIAABCDEFGHIJKLMNOP()
        -a
        +b

        """
        XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(try parse(patch: patch).units[0]))
    }

    func testUnquotedAssignmentsAreSecretsButOrdinaryCodeIsNot() throws {
        let secrets = [
            "export AWS_SECRET_ACCESS_KEY=abc123def456ghi789", "DB_PASSWORD=hunter2hunter2",
            "api_key: abcdefgh1234", "  client_secret: s3cr3tValue99"
        ]
        for line in secrets {
            let file = try modifiedFile("config.env.sh", added: [line])
            XCTAssertEqual(try findings([file], rule: "secrets").count, 1, line)
            XCTAssertTrue(ReviewSecretRedactor.shouldWithhold(file.units[0]), line)
        }
        for line in ["token = nextToken()", "password: String", "let tokenCount = 10000000", "secret = nil", "passwordField: SecureField"] {
            let file = try modifiedFile("Sources/App.swift", added: [line])
            XCTAssertTrue(try findings([file], rule: "secrets").isEmpty, line)
            XCTAssertFalse(ReviewSecretRedactor.shouldWithhold(file.units[0]), line)
        }
    }

    func testSuggestedGroupsAreMarkedAsSuggested() throws {
        let file = try modifiedFile("a.swift", added: ["let a = 1"])
        let context = ReviewAIContextBuilder.build(units: file.units, files: [file], characterBudget: 5_000)
        let result = try XCTUnwrap(ReviewGroupResponseDecoder.suggestions(from: #"{"groups":[{"title":"A","units":[1]}]}"#, context: context))
        XCTAssertEqual(result.first?.kind, .suggested)
        XCTAssertNotEqual(ReviewGrouping.groups(for: [file]).first?.kind, .suggested)
    }

    func testCachedGlobsMatchLikeFreshOnes() {
        for pattern in ["*.swift", "Sources/**", "Tests"] {
            for path in ["a.swift", "Sources/x/y.txt", "App/Tests/a.swift", "other"] {
                XCTAssertEqual(ReviewGlob.cached(pattern).matches(path), ReviewGlob(pattern).matches(path))
            }
        }
    }

    func testGroupSuggestionRequestsAskForPlainJSON() {
        func request(_ tool: String) -> RepositoryAIRequest {
            RepositoryAIRequest(
                repositoryName: "r", branchName: "main", question: "q",
                toolResult: RepositoryAIToolResult(toolName: tool, title: "t", fingerprint: "f", content: "c", isTruncated: false)
            )
        }
        let groups = request(RepositoryAIRequest.groupSuggestionToolName)
        let instructions = RepositoryAIPrompt.instructions(for: groups)
        XCTAssertTrue(instructions.contains("Return JSON only"))
        XCTAssertFalse(instructions.contains("Return plain Markdown only"))
        XCTAssertFalse(groups.requiresStructuredResponse)
        XCTAssertFalse(instructions.contains("citations"))

        let ordinary = RepositoryAIPrompt.instructions(for: request("review_changes"))
        XCTAssertTrue(ordinary.contains("Return plain Markdown only"))
        XCTAssertTrue(RepositoryAIPrompt.instructions(for: request("read_file_diff")).contains("citations"))

        // The provider decoder hands the grouping JSON back untouched.
        let json = #"{"groups":[{"title":"A","units":[1,2]}]}"#
        XCTAssertEqual(try RepositoryAIAnswerDecoder.decodeProviderText(json).text, json)
    }

    func testHunkHeaderRewriting() throws {
        let hunk = try XCTUnwrap(try modifiedFile("a.txt", removed: ["x"], added: ["y", "z"]).units[0].hunkPatch)
        XCTAssertEqual(hunk.text(oldStart: 7, newStart: 9).components(separatedBy: "\n")[0], "@@ -7 +9,2 @@")
        XCTAssertEqual(hunk.body, "-x\n+y\n+z\n")
    }

    // MARK: - Scope

    func testScopeKeysAndReadOnly() {
        XCTAssertEqual(ReviewScope.uncommitted.key, "uncommitted")
        XCTAssertEqual(ReviewScope.branch(base: "main").key, "branch:main")
        XCTAssertFalse(ReviewScope.uncommitted.isReadOnly)
        XCTAssertTrue(ReviewScope.branch(base: "main").isReadOnly)
    }

    func testCombinedPatchGroupsHunksByFile() throws {
        let a = try parse(patch: hunkSection(body: ["-1", "+2"], start: 1))
        let b = try modifiedFile("other.txt", removed: ["x"], added: ["y"])
        let multi = try parse(patch: hunkSection(body: ["-1", "+2"], start: 1) + "@@ -9,1 +9,1 @@\n-3\n+4\n")
        let combined = ReviewPatchBuilder.combined(a.units + b.units, in: [a, b], present: [], reverse: false)
        XCTAssertEqual(combined.components(separatedBy: "--- a/f.txt").count, 2)
        XCTAssertTrue(combined.contains("--- a/other.txt\n+++ b/other.txt\n"))
        let both = ReviewPatchBuilder.combined(multi.units, in: [multi], present: [], reverse: false)
        XCTAssertEqual(both.components(separatedBy: "--- a/f.txt").count, 2)
        XCTAssertEqual(both.components(separatedBy: "@@ ").count, 3)
    }
}
