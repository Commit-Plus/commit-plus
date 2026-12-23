// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class AIProvenanceTests: XCTestCase {
    private func makeDefaults() -> UserDefaults {
        let suite = "AIProvenanceTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    // MARK: Rules

    func testDefaultsDetectKnownAgentTrailers() {
        let rules = AIProvenanceRuleSet.defaults
        XCTAssertEqual(rules.matchingRuleNames(in: "Fix\n\nCo-Authored-By: Claude Opus <noreply@anthropic.com>"), ["Claude"])
        XCTAssertEqual(rules.matchingRuleNames(in: "x\n\n🤖 Generated with [Claude Code](https://claude.com/claude-code)"), ["Claude"])
        XCTAssertEqual(rules.matchingRuleNames(in: "x\n\nCo-authored-by: Cursor Agent <cursoragent@cursor.com>"), ["Cursor"])
        XCTAssertEqual(rules.matchingRuleNames(in: "x\n\nAssisted-by: Commit+ AI (Claude)"), ["Commit+"])
    }

    func testPersonNamedLikeAnAgentIsNotFlagged() {
        let rules = AIProvenanceRuleSet.defaults
        XCTAssertTrue(rules.matchingRuleNames(in: "x\n\nCo-authored-by: Claude Martin <claude@example.com>").isEmpty)
        XCTAssertTrue(rules.matchingRuleNames(in: "Ask Claude about it").isEmpty)
    }

    func testMatchingIsCaseInsensitiveAndPerLine() {
        let rule = AIProvenanceRule(name: "Bot", patterns: ["foo*bar"])
        let rules = AIProvenanceRuleSet(rules: [rule])
        XCTAssertEqual(rules.matchingRuleNames(in: "FOO and BAR"), ["Bot"])
        XCTAssertTrue(rules.matchingRuleNames(in: "foo\nbar").isEmpty)
    }

    func testDisabledAndEmptyRulesNeverMatch() {
        let rules = AIProvenanceRuleSet(rules: [
            AIProvenanceRule(name: "Off", patterns: ["anything"], isEnabled: false),
            AIProvenanceRule(name: "Blank", patterns: ["", "   ", "***"])
        ])
        XCTAssertTrue(rules.usablePatterns.isEmpty)
        XCTAssertTrue(rules.matchingRuleNames(in: "anything").isEmpty)
        XCTAssertTrue(rules.grepArguments.isEmpty)
    }

    func testPatternsWithNewlinesAreSplit() {
        XCTAssertEqual(AIProvenancePattern.normalized(["a\nb", " c ", "*"]), ["a", "b", "c"])
    }

    func testDefaultRuleIdentifiersAreStableAndUnique() {
        let ids = AIProvenanceRuleSet.defaults.rules.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.contains("default.claude"))
    }

    func testExtendedRegexEscapesEveryMetacharacter() {
        XCTAssertEqual(AIProvenancePattern.extendedRegex(for: "a+b.c"), #"a\+b\.c"#)
        XCTAssertEqual(AIProvenancePattern.extendedRegex(for: "x*y"), "x.*y")
        XCTAssertEqual(AIProvenancePattern.extendedRegex(for: #"[](){}|^$?\"#), #"\[\]\(\)\{\}\|\^\$\?\\"#)
    }

    func testHistoryProvenanceLogArguments() {
        let rules = AIProvenanceRuleSet(rules: [AIProvenanceRule(name: "A", patterns: ["a+b"])])
        XCTAssertEqual(HistoryProvenance.none.logArguments, [])
        XCTAssertEqual(HistoryProvenance(filter: .aiAssisted, ruleSet: rules).logArguments,
                       ["-E", "-i", #"--grep=a\+b"#])
        XCTAssertEqual(HistoryProvenance(filter: .noMarker, ruleSet: rules).logArguments,
                       ["-E", "-i", #"--grep=a\+b"#, "--invert-grep"])
        let empty = AIProvenanceRuleSet(rules: [])
        XCTAssertNil(HistoryProvenance(filter: .aiAssisted, ruleSet: empty).logArguments)
        XCTAssertEqual(HistoryProvenance(filter: .noMarker, ruleSet: empty).logArguments, [])
    }

    func testFilterTitles() {
        XCTAssertEqual(HistoryProvenanceFilter.allCases.map(\.title), ["All Commits", "AI-Assisted", "No AI Marker"])
    }

    // MARK: Store

    func testStoreDefaultsAndRoundTrip() {
        let settings = AIProvenanceSettings(defaults: makeDefaults())
        XCTAssertEqual(settings.ruleSet, .defaults)
        XCTAssertFalse(settings.addsTrailer)

        let custom = AIProvenanceRuleSet(rules: [AIProvenanceRule(name: "Corp", patterns: ["Made by corp-bot"])])
        settings.save(custom)
        settings.addsTrailer = true
        XCTAssertEqual(settings.ruleSet, custom)
        XCTAssertTrue(settings.addsTrailer)

        settings.restoreDefaults()
        XCTAssertEqual(settings.ruleSet, .defaults)
    }

    func testCorruptStoredRulesFallBackToDefaults() {
        let defaults = makeDefaults()
        defaults.set(Data("not json".utf8), forKey: AIProvenanceSettings.rulesKey)
        XCTAssertEqual(AIProvenanceSettings(defaults: defaults).ruleSet, .defaults)
        XCTAssertEqual(AIProvenanceSettings.ruleSet(from: Data()), .defaults)
    }

    // MARK: Trailer

    func testTrailerWithoutBodyIsTheBody() {
        XCTAssertEqual(AIProvenanceTrailer.appending(to: nil, providerName: "Claude"),
                       "Assisted-by: Commit+ AI (Claude)")
        XCTAssertEqual(AIProvenanceTrailer.appending(to: " \n ", providerName: "Claude"),
                       "Assisted-by: Commit+ AI (Claude)")
    }

    func testTrailerStartsNewBlockAfterProse() {
        XCTAssertEqual(
            AIProvenanceTrailer.appending(to: "Explains why.\n", providerName: "GPT"),
            "Explains why.\n\nAssisted-by: Commit+ AI (GPT)"
        )
    }

    func testTrailerJoinsExistingTrailerBlock() {
        XCTAssertEqual(
            AIProvenanceTrailer.appending(to: "Why.\n\nFixes: #12\nReviewed-by: Sam <s@x.com>", providerName: "GPT"),
            "Why.\n\nFixes: #12\nReviewed-by: Sam <s@x.com>\nAssisted-by: Commit+ AI (GPT)"
        )
    }

    func testTrailerIsNeverDuplicated() {
        let body = "Why.\n\nAssisted-by: Commit+ AI (GPT)"
        XCTAssertEqual(AIProvenanceTrailer.appending(to: body, providerName: "GPT"), body)
    }

    func testProseParagraphWithColonIsNotATrailerBlock() {
        XCTAssertEqual(
            AIProvenanceTrailer.appending(to: "Note: this changes things a lot, so be careful.\nSecond line.", providerName: "GPT"),
            "Note: this changes things a lot, so be careful.\nSecond line.\n\nAssisted-by: Commit+ AI (GPT)"
        )
    }

    func testProvenanceLogParsing() {
        let output = "aaaa\u{0}Subject\n\nBody line\n\u{1e}\nbbbb\u{0}Other\n\u{1e}\n"
        let parsed = GitStatusService.parseProvenanceLog(output)
        XCTAssertEqual(parsed.map(\.hash), ["aaaa", "bbbb"])
        XCTAssertTrue(parsed[0].message.contains("Body line"))
        XCTAssertEqual(GitStatusService.provenanceCandidates(["abc123", "0000000000", "zzz", "abc123", ""]), ["abc123"])
    }
}
