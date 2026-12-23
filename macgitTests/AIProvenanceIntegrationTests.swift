// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

@MainActor
final class AIProvenanceIntegrationTests: XCTestCase {
    private let claude = "Co-Authored-By: Claude Opus <noreply@anthropic.com>"
    private let codex = "Co-authored-by: Codex <noreply@openai.com>"
    private let defaults = AIProvenanceRuleSet.defaults
    private var service: GitStatusService { GitStatusService.shared }

    private func ai(_ filter: HistoryProvenanceFilter) -> HistoryProvenance {
        HistoryProvenance(filter: filter, ruleSet: defaults)
    }

    // main: base, claude 1, plain 2, codex 3, plain 4 (newest last); feature (from base): feature claude, feature plain
    private func makeRepo() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-provenance-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        try git(["init", "-b", "main"], in: url)
        try commit("base", in: url)
        try commit("claude 1", body: claude, in: url)
        try commit("plain 2", in: url)
        try commit("codex 3", body: codex, in: url)
        try commit("plain 4", in: url)
        try git(["checkout", "-b", "feature", "HEAD~4"], in: url)
        try commit("feature claude", body: claude, in: url)
        try commit("feature plain", in: url)
        try git(["checkout", "main"], in: url)
        return url
    }

    @discardableResult
    private func commit(
        _ subject: String, body: String? = nil, author: String = "Mac Git Tests", in url: URL
    ) throws -> String {
        var arguments = ["commit", "--allow-empty", "-m", subject]
        if let body { arguments += ["-m", body] }
        return try git(arguments, in: url, environment: [
            "GIT_AUTHOR_NAME": author, "GIT_AUTHOR_EMAIL": "tests@example.com",
            "GIT_COMMITTER_NAME": "Mac Git Tests", "GIT_COMMITTER_EMAIL": "tests@example.com"
        ])
    }

    @discardableResult
    private func git(_ arguments: [String], in url: URL, environment: [String: String] = [:]) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = url
        task.environment = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let out = Pipe(), err = Pipe()
        task.standardOutput = out
        task.standardError = err
        try task.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        if task.terminationStatus != 0 {
            XCTFail("git \(arguments.joined(separator: " ")) failed: \(String(decoding: errData, as: UTF8.self))")
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func subjects(_ commits: [Commit]) -> [String] { commits.map(\.message) }

    // MARK: Annotation

    func testAnnotationNamesRulesForMarkedCommitsOnly() async throws {
        let url = try makeRepo()
        let all = await service.commitHistory(allBranches: true, limit: 50, in: url)
        let result = await service.aiProvenance(for: all.map(\.hash), ruleSet: defaults, in: url)

        let byName = Dictionary(uniqueKeysWithValues: all.map { ($0.hash, $0.message) })
        let named = Dictionary(uniqueKeysWithValues: result.map { (byName[$0.key]!, $0.value) })
        XCTAssertEqual(named, ["claude 1": ["Claude"], "codex 3": ["Codex"], "feature claude": ["Claude"]])
    }

    func testAnnotationReturnsNothingWithoutUsablePatternsOrHashes() async throws {
        let url = try makeRepo()
        let all = await service.commitHistory(allBranches: true, limit: 50, in: url)
        let none = await service.aiProvenance(for: all.map(\.hash), ruleSet: AIProvenanceRuleSet(rules: []), in: url)
        XCTAssertTrue(none.isEmpty)
        let zero = await service.aiProvenance(for: [String(repeating: "0", count: 40), "bogus"], ruleSet: defaults, in: url)
        XCTAssertTrue(zero.isEmpty)
        let missing = await service.aiProvenance(for: [String(repeating: "a", count: 40)], ruleSet: defaults, in: url)
        XCTAssertTrue(missing.isEmpty)
    }

    func testAnnotationDeduplicatesHashes() async throws {
        let url = try makeRepo()
        let all = await service.commitHistory(allBranches: true, limit: 50, in: url)
        let hashes = all.map(\.hash)
        let result = await service.aiProvenance(for: hashes + hashes, ruleSet: defaults, in: url)
        XCTAssertEqual(result.count, 3)
    }

    func testPersonNamedClaudeIsNotFlagged() async throws {
        let url = try makeRepo()
        try commit("pair", body: "Co-authored-by: Claude Martin <claude@example.com>", author: "Claude Martin", in: url)
        let flagged = await service.commitHistory(allBranches: true, limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertFalse(subjects(flagged).contains("pair"))
        let unmarked = await service.commitHistory(allBranches: true, limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertTrue(subjects(unmarked).contains("pair"))
    }

    // MARK: Filter

    func testFilterAcrossAllBranchesBranchAndOnlyThisBranch() async throws {
        let url = try makeRepo()
        let allAI = await service.commitHistory(allBranches: true, limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(Set(subjects(allAI)), ["claude 1", "codex 3", "feature claude"])
        let allPlain = await service.commitHistory(allBranches: true, limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertEqual(Set(subjects(allPlain)), ["base", "plain 2", "plain 4", "feature plain"])
        let everything = await service.commitHistory(allBranches: true, limit: 50, provenance: ai(.all), in: url)
        XCTAssertEqual(everything.count, 7)

        let mainAI = await service.commitHistory(branch: "main", limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(subjects(mainAI), ["codex 3", "claude 1"])

        let onlyAI = await service.branchOnlyCommitHistory(
            branch: "feature", base: "main", limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(subjects(onlyAI), ["feature claude"])
        let onlyPlain = await service.branchOnlyCommitHistory(
            branch: "feature", base: "main", limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertEqual(subjects(onlyPlain), ["feature plain"])
    }

    func testFilterPagesThroughFullHistory() async throws {
        let url = try makeRepo()
        let first = await service.commitHistory(branch: "main", limit: 1, skip: 0, provenance: ai(.noMarker), in: url)
        let second = await service.commitHistory(branch: "main", limit: 1, skip: 1, provenance: ai(.noMarker), in: url)
        let third = await service.commitHistory(branch: "main", limit: 1, skip: 2, provenance: ai(.noMarker), in: url)
        let fourth = await service.commitHistory(branch: "main", limit: 1, skip: 3, provenance: ai(.noMarker), in: url)
        XCTAssertEqual(subjects(first + second + third), ["plain 4", "plain 2", "base"])
        XCTAssertTrue(fourth.isEmpty)
        let aiPage = await service.commitHistory(allBranches: true, limit: 1, skip: 2, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(aiPage.count, 1)
    }

    func testFilterWithoutPatterns() async throws {
        let url = try makeRepo()
        let empty = HistoryProvenance(filter: .aiAssisted, ruleSet: AIProvenanceRuleSet(rules: []))
        let none = await service.commitHistory(allBranches: true, limit: 50, provenance: empty, in: url)
        XCTAssertTrue(none.isEmpty)
        let search = await service.searchCommitHistory(allBranches: true, query: "tests", limit: 50, provenance: empty, in: url)
        XCTAssertTrue(search.isEmpty)
        let noMarker = HistoryProvenance(filter: .noMarker, ruleSet: AIProvenanceRuleSet(rules: []))
        let everything = await service.commitHistory(allBranches: true, limit: 50, provenance: noMarker, in: url)
        XCTAssertEqual(everything.count, 7)
    }

    func testSearchCombinesWithFilter() async throws {
        let url = try makeRepo()
        try commit("alice ai", body: claude, author: "Alice Search", in: url)
        try commit("alice plain", author: "Alice Search", in: url)
        try commit("bob ai", body: claude, author: "Bob", in: url)

        let aiAlice = await service.searchCommitHistory(
            allBranches: true, query: "alice search", limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(subjects(aiAlice), ["alice ai"])
        let plainAlice = await service.searchCommitHistory(
            allBranches: true, query: "alice search", limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertEqual(subjects(plainAlice), ["alice plain"])

        let head = try git(["rev-parse", "HEAD"], in: url).trimmingCharacters(in: .whitespacesAndNewlines)
        let aiByHash = await service.searchCommitHistory(
            branch: "main", query: String(head.prefix(8)), limit: 50, provenance: ai(.aiAssisted), in: url)
        XCTAssertEqual(subjects(aiByHash), ["bob ai"])
        let plainByHash = await service.searchCommitHistory(
            branch: "main", query: String(head.prefix(8)), limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertTrue(plainByHash.isEmpty)
    }

    func testAuthorSearchTreatsRegexCharactersLiterally() async throws {
        let url = try makeRepo()
        try commit("by a+b", author: "a+b dev", in: url)
        try commit("by aab", author: "aab dev", in: url)
        try commit("by dotted", author: "thanh.tran", in: url)
        try commit("by dotless", author: "thanhxtran", in: url)
        try commit("by bot", author: "(bot) helper", in: url)
        try commit("by bot ai", body: claude, author: "(bot) helper", in: url)

        for provenance in [HistoryProvenance.none, ai(.all)] {
            let plus = await service.searchCommitHistory(allBranches: true, query: "a+b", limit: 50, provenance: provenance, in: url)
            XCTAssertEqual(subjects(plus), ["by a+b"])
            let dot = await service.searchCommitHistory(allBranches: true, query: "thanh.tran", limit: 50, provenance: provenance, in: url)
            XCTAssertEqual(subjects(dot), ["by dotted"])
            let paren = await service.searchCommitHistory(allBranches: true, query: "(bot)", limit: 50, provenance: provenance, in: url)
            XCTAssertEqual(Set(subjects(paren)), ["by bot", "by bot ai"])
        }
        let parenPlain = await service.searchCommitHistory(allBranches: true, query: "(bot)", limit: 50, provenance: ai(.noMarker), in: url)
        XCTAssertEqual(subjects(parenPlain), ["by bot"])
    }

    // MARK: Git and Swift agree

    func testGitAndSwiftMatchersAgreeOnTrickyCharacters() async throws {
        let url = try makeRepo()
        let cases: [(pattern: String, hit: String, decoys: [String])] = [
            ("a+b", "see a+b here", ["aab", "ab"]),
            ("x.y", "x.y", ["xzy"]),
            ("[tag]", "the [tag] marker", ["t", "a"]),
            ("(grp)", "a (grp) b", ["grp"]),
            ("{2}", "count {2}", ["22"]),
            ("p|q", "p|q", ["p", "q"]),
            ("^start", "^start", ["start"]),
            ("cost$", "cost$", ["cost"]),
            ("opt?", "opt?", ["opt", "op"]),
            (#"back\slash"#, #"back\slash"#, ["backslash", "back/slash"]),
            ("path/to", "path/to", ["pathto"]),
            ("zq*xw", "zq-mid-xw", ["zqxz"])
        ]
        var expectedSubjects: [String: String] = [:]
        for (index, entry) in cases.enumerated() {
            let hit = "hit \(index)"
            try commit(hit, body: entry.hit, in: url)
            expectedSubjects["\(index)"] = hit
            for (decoyIndex, decoy) in entry.decoys.enumerated() {
                try commit("decoy \(index).\(decoyIndex)", body: decoy, in: url)
            }
        }
        let allCommits = await service.commitHistory(allBranches: true, limit: 500, in: url)
        let messages = await withTaskGroup(of: (String, String).self) { group in
            for commit in allCommits {
                group.addTask { (commit.hash, await GitStatusService.shared.fullCommitMessage(for: commit.hash, in: url) ?? "") }
            }
            var result: [String: String] = [:]
            for await (hash, message) in group { result[hash] = message }
            return result
        }

        for (index, entry) in cases.enumerated() {
            let ruleSet = AIProvenanceRuleSet(rules: [AIProvenanceRule(name: "T", patterns: [entry.pattern])])
            let fromGit = await service.commitHistory(
                allBranches: true, limit: 500, provenance: HistoryProvenance(filter: .aiAssisted, ruleSet: ruleSet), in: url)
            let fromSwift = allCommits.filter { !ruleSet.matchingRuleNames(in: messages[$0.hash] ?? "").isEmpty }
            XCTAssertEqual(Set(fromGit.map(\.hash)), Set(fromSwift.map(\.hash)), "engines disagree for \(entry.pattern)")
            XCTAssertEqual(subjects(fromGit), ["hit \(index)"], "unexpected matches for \(entry.pattern): \(subjects(fromGit))")
        }
    }

    // MARK: List model

    func testListModelFiltersAndAnnotatesAfterPublishing() async throws {
        let url = try makeRepo()
        let model = HistoryListModel(repositoryURL: url, branchFilter: .all, provenanceFilter: .all, pageSize: 50)
        await model.load()
        XCTAssertEqual(model.rows.commits.count, 7)
        try await waitForProvenance(model) { $0.count == 3 }

        let versionBefore = model.rows.version
        model.provenanceRules = AIProvenanceRuleSet(rules: [AIProvenanceRule(name: "Only Codex", patterns: ["noreply@openai.com"])])
        XCTAssertTrue(model.provenance.isEmpty)
        try await waitForProvenance(model) { $0.values.allSatisfy { $0 == ["Only Codex"] } && $0.count == 1 }
        XCTAssertEqual(model.rows.version, versionBefore)

        model.provenanceRules = .defaults
        model.provenanceFilter = .aiAssisted
        await model.load()
        XCTAssertEqual(Set(subjects(model.rows.commits)), ["claude 1", "codex 3", "feature claude"])
        try await waitForProvenance(model) { $0.count == 3 }
    }

    private func waitForProvenance(
        _ model: HistoryListModel, timeout: TimeInterval = 10, _ predicate: ([String: [String]]) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !predicate(model.provenance) {
            if Date() > deadline { return XCTFail("timed out waiting for provenance: \(model.provenance)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
