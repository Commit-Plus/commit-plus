// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated struct AIProvenanceRule: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var name: String
    var patterns: [String]
    var isEnabled: Bool

    init(id: String = UUID().uuidString, name: String, patterns: [String], isEnabled: Bool = true) {
        self.id = id
        self.name = name
        self.patterns = patterns
        self.isEnabled = isEnabled
    }

    var usablePatterns: [String] {
        guard isEnabled else { return [] }
        return AIProvenancePattern.normalized(patterns)
    }

    var hasName: Bool { !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A pattern is plain text matched anywhere within one message line, ignoring case,
/// where `*` matches any run of characters.
nonisolated enum AIProvenancePattern {
    /// Splits on newlines, trims, and drops patterns that would match every line.
    static func normalized(_ patterns: [String]) -> [String] {
        patterns
            .flatMap { $0.split(whereSeparator: \.isNewline) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.contains(where: { $0 != "*" }) }
    }

    private static let extendedMetacharacters: Set<Character> = [
        "\\", "^", "$", ".", "[", "]", "|", "(", ")", "?", "+", "{", "}"
    ]

    /// Escapes a literal for POSIX ERE, as used by `git log -E`.
    static func escapedForExtendedRegex(_ text: String) -> String {
        var result = ""
        for character in text {
            if extendedMetacharacters.contains(character) { result.append("\\") }
            result.append(character)
        }
        return result
    }

    static func extendedRegex(for pattern: String) -> String {
        pattern.split(separator: "*", omittingEmptySubsequences: false)
            .map { escapedForExtendedRegex(String($0)) }
            .joined(separator: ".*")
    }

    static func regularExpression(for pattern: String) -> NSRegularExpression? {
        let source = pattern.split(separator: "*", omittingEmptySubsequences: false)
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
            .joined(separator: ".*")
        return try? NSRegularExpression(pattern: source, options: [.caseInsensitive])
    }
}

nonisolated struct AIProvenanceRuleSet: Hashable, Sendable {
    var rules: [AIProvenanceRule]

    init(rules: [AIProvenanceRule]) { self.rules = rules }

    static let defaults = AIProvenanceRuleSet(rules: [
        AIProvenanceRule(id: "default.claude", name: "Claude", patterns: [
            "Co-authored-by:*noreply@anthropic.com", "Generated with*Claude Code"
        ]),
        AIProvenanceRule(id: "default.codex", name: "Codex", patterns: [
            "Co-authored-by:*noreply@openai.com", "Co-authored-by:*codex@openai.com", "Generated with*Codex"
        ]),
        AIProvenanceRule(id: "default.copilot", name: "Copilot", patterns: [
            "Co-authored-by:*Copilot@users.noreply.github.com", "Co-authored-by:*copilot-swe-agent*"
        ]),
        AIProvenanceRule(id: "default.cursor", name: "Cursor", patterns: [
            "Co-authored-by:*cursoragent@cursor.com"
        ]),
        AIProvenanceRule(id: "default.gemini", name: "Gemini", patterns: [
            "Co-authored-by:*gemini-code-assist*", "Co-authored-by:*google-labs-jules*"
        ]),
        AIProvenanceRule(id: "default.aider", name: "Aider", patterns: [
            "Co-authored-by:*@aider.chat"
        ]),
        AIProvenanceRule(id: "default.devin", name: "Devin", patterns: [
            "Co-authored-by:*devin-ai-integration*"
        ]),
        AIProvenanceRule(id: "default.commitplus", name: "Commit+", patterns: [
            "Assisted-by: Commit+ AI*"
        ])
    ])

    /// Every usable pattern of every enabled rule, in order, without duplicates.
    var usablePatterns: [String] {
        var seen = Set<String>()
        return rules.flatMap(\.usablePatterns).filter { seen.insert($0).inserted }
    }

    var hasUsablePatterns: Bool { !usablePatterns.isEmpty }

    var grepArguments: [String] {
        usablePatterns.map { "--grep=" + AIProvenancePattern.extendedRegex(for: $0) }
    }

    func matcher() -> Matcher { Matcher(ruleSet: self) }

    func matchingRuleNames(in message: String) -> [String] { matcher().matchingRuleNames(in: message) }

    struct Matcher: Sendable {
        private let compiled: [(name: String, expressions: [NSRegularExpression])]

        fileprivate init(ruleSet: AIProvenanceRuleSet) {
            compiled = ruleSet.rules.compactMap { rule in
                let expressions = rule.usablePatterns.compactMap(AIProvenancePattern.regularExpression(for:))
                let name = rule.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return expressions.isEmpty || name.isEmpty ? nil : (name, expressions)
            }
        }

        func matchingRuleNames(in message: String) -> [String] {
            guard !compiled.isEmpty else { return [] }
            let lines = message.split(whereSeparator: \.isNewline).map(String.init)
            var names: [String] = []
            for entry in compiled where !names.contains(entry.name) {
                let matched = lines.contains { line in
                    let range = NSRange(line.startIndex..., in: line)
                    return entry.expressions.contains { $0.firstMatch(in: line, range: range) != nil }
                }
                if matched { names.append(entry.name) }
            }
            return names
        }
    }
}

nonisolated enum HistoryProvenanceFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case all
    case aiAssisted
    case noMarker

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All Commits"
        case .aiAssisted: "AI-Assisted"
        case .noMarker: "No AI Marker"
        }
    }
}

/// A provenance filter together with the rules it is evaluated with.
nonisolated struct HistoryProvenance: Hashable, Sendable {
    var filter: HistoryProvenanceFilter = .all
    var ruleSet: AIProvenanceRuleSet = .defaults

    static let none = HistoryProvenance()

    /// Extra `git log` arguments, or nil when the filter can match no commit at all.
    var logArguments: [String]? {
        switch filter {
        case .all:
            return []
        case .aiAssisted:
            guard ruleSet.hasUsablePatterns else { return nil }
            return ["-E", "-i"] + ruleSet.grepArguments
        case .noMarker:
            guard ruleSet.hasUsablePatterns else { return [] }
            return ["-E", "-i"] + ruleSet.grepArguments + ["--invert-grep"]
        }
    }
}

nonisolated struct AIProvenanceSettings: @unchecked Sendable {
    static let rulesKey = "aiProvenance.rules"
    static let addTrailerKey = "aiProvenance.addTrailer"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var ruleSet: AIProvenanceRuleSet {
        Self.ruleSet(from: defaults.data(forKey: Self.rulesKey))
    }

    var addsTrailer: Bool {
        get { defaults.bool(forKey: Self.addTrailerKey) }
        nonmutating set { defaults.set(newValue, forKey: Self.addTrailerKey) }
    }

    func save(_ ruleSet: AIProvenanceRuleSet) {
        defaults.set(Self.encoded(ruleSet), forKey: Self.rulesKey)
    }

    func restoreDefaults() { defaults.removeObject(forKey: Self.rulesKey) }

    static func ruleSet(from data: Data?) -> AIProvenanceRuleSet {
        guard let data, !data.isEmpty,
              let rules = try? JSONDecoder().decode([AIProvenanceRule].self, from: data) else { return .defaults }
        return AIProvenanceRuleSet(rules: rules)
    }

    static func encoded(_ ruleSet: AIProvenanceRuleSet) -> Data {
        (try? JSONEncoder().encode(ruleSet.rules)) ?? Data()
    }
}

nonisolated enum AIProvenanceTrailer {
    static func line(providerName: String) -> String { "Assisted-by: Commit+ AI (\(providerName))" }

    /// Appends the trailer to `body`, joining an existing trailer block or starting a new one.
    static func appending(to body: String?, providerName: String) -> String {
        let trailer = line(providerName: providerName)
        let trimmed = (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trailer }
        let lines = trimmed.components(separatedBy: .newlines)
        if lines.contains(where: { $0.trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(trailer) == .orderedSame }) {
            return trimmed
        }
        return endsWithTrailerBlock(lines) ? trimmed + "\n" + trailer : trimmed + "\n\n" + trailer
    }

    private static func endsWithTrailerBlock(_ lines: [String]) -> Bool {
        let block = lines.reversed().prefix { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !block.isEmpty else { return false }
        return block.allSatisfy { line in
            line.range(of: #"^[A-Za-z][A-Za-z0-9-]*: \S"#, options: .regularExpression) != nil
        }
    }
}
