// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

final class IssueBranchNameSuggesterTests: XCTestCase {
    private func name(_ summary: String, key: String = "PROJ-123") -> String {
        IssueBranchNameSuggester.name(key: key, summary: summary)
    }

    func testKeyAndSlug() {
        XCTAssertEqual(name("Fix login crash"), "PROJ-123-fix-login-crash")
    }

    func testHostedIssueNumberAsKey() {
        XCTAssertEqual(name("Fix login on Safari", key: "42"), "42-fix-login-on-safari")
    }

    func testPunctuationCollapsesToSingleHyphens() {
        XCTAssertEqual(name("  [iOS] Fix: login -- crash (again)!  "), "PROJ-123-ios-fix-login-crash-again")
    }

    func testDiacriticsAreFoldedToASCII() {
        XCTAssertEqual(name("Sửa lỗi đăng nhập"), "PROJ-123-sua-loi-dang-nhap")
        XCTAssertEqual(name("Crème brûlée façade"), "PROJ-123-creme-brulee-facade")
    }

    func testEmojiAndSymbolsAreDropped() {
        XCTAssertEqual(name("🚀 Launch 🎉 page"), "PROJ-123-launch-page")
    }

    func testEmptyOrSymbolOnlySummaryKeepsKey() {
        XCTAssertEqual(name(""), "PROJ-123")
        XCTAssertEqual(name("🔥!!"), "PROJ-123")
    }

    func testLongSummaryIsCutAtHyphenAndKeepsKey() {
        let result = name("Refactor the repository synchronization pipeline to support incremental background refreshes")
        XCTAssertLessThanOrEqual(result.count, IssueBranchNameSuggester.maxLength)
        XCTAssertTrue(result.hasPrefix("PROJ-123-refactor-the-repository"))
        XCTAssertFalse(result.hasSuffix("-"))
        XCTAssertTrue("Refactor the repository synchronization pipeline to support incremental background refreshes"
            .lowercased().replacingOccurrences(of: " ", with: "-")
            .hasPrefix(String(result.dropFirst("PROJ-123-".count))), "must end on a whole word")
    }

    func testSingleVeryLongWordFallsBackToKey() {
        XCTAssertEqual(name(String(repeating: "a", count: 80)), "PROJ-123")
    }

    func testBugsSuggestBugfixAndOtherTypesSuggestFeature() {
        let topicTypes = GitFlowConfiguration().topicTypes
        let bugfix = IssueBranchTarget.topic(id: .bugfix, name: "Bugfix")
        let feature = IssueBranchTarget.topic(id: .feature, name: "Feature")
        XCTAssertEqual(IssueBranchTarget.suggested(forIssueType: "Bug", topicTypes: topicTypes), bugfix)
        XCTAssertEqual(IssueBranchTarget.suggested(forIssueType: "Defect", topicTypes: topicTypes), bugfix)
        XCTAssertEqual(IssueBranchTarget.suggested(forIssueType: "Story", topicTypes: topicTypes), feature)
        XCTAssertEqual(IssueBranchTarget.suggested(forIssueType: "Task", topicTypes: topicTypes), feature)
    }

    func testWithoutTopicTypesOnlyPlainBranchIsOffered() {
        XCTAssertEqual(IssueBranchTarget.suggested(forIssueType: "Bug", topicTypes: []), .plainBranch)
        XCTAssertEqual(IssueBranchTarget.options(topicTypes: []), [.plainBranch])
    }

    func testOptionsExcludeReleaseAndKeepPlainBranch() {
        let options = IssueBranchTarget.options(topicTypes: GitFlowConfiguration().topicTypes)
        XCTAssertEqual(options.map(\.title), ["Start Feature…", "Start Bugfix…", "Start Hotfix…", "New Branch…"])
    }

    func testCustomTopicTypesSuggestTheFirstOne() {
        let docs = GitFlowTopicType(
            id: .custom(), name: "Docs", prefix: "docs/", color: .teal,
            startBranchID: .main, finishTargetIDs: [.main], strategy: .squash, createsTag: false
        )
        XCTAssertEqual(
            IssueBranchTarget.suggested(forIssueType: "Bug", topicTypes: [docs]),
            .topic(id: docs.id, name: "Docs")
        )
    }

    func testSuggestionSurvivesBranchSanitizerUnchanged() {
        for summary in ["Fix login crash", "Sửa lỗi đăng nhập", "a..b @{x} ~^:?*[\\ end.lock"] {
            let suggested = name(summary)
            XCTAssertEqual(GitBranchNameSanitizer.sanitize(suggested), suggested, summary)
        }
    }
}
