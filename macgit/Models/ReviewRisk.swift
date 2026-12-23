// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum ReviewRiskSeverity: String, Codable, CaseIterable, Comparable, Sendable {
    case low
    case medium
    case high

    private var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }

    static func < (lhs: ReviewRiskSeverity, rhs: ReviewRiskSeverity) -> Bool { lhs.rank < rhs.rank }
}

nonisolated enum ReviewRiskTrigger: Codable, Equatable, Sendable {
    case anyChange
    case fileDeleted
    case addedLine([String])
    case removedLine([String], onlyWhenNetRemoval: Bool)
    case largeHunk(minChangedLines: Int)
    case outsideExpectedArea

    private enum CodingKeys: String, CodingKey {
        case type, patterns, onlyWhenNetRemoval, minChangedLines
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(String.self, forKey: .type) {
        case "fileDeleted":
            self = .fileDeleted
        case "addedLine":
            self = .addedLine(try container.decodeIfPresent([String].self, forKey: .patterns) ?? [])
        case "removedLine":
            self = .removedLine(
                try container.decodeIfPresent([String].self, forKey: .patterns) ?? [],
                onlyWhenNetRemoval: try container.decodeIfPresent(Bool.self, forKey: .onlyWhenNetRemoval) ?? false
            )
        case "largeHunk":
            self = .largeHunk(minChangedLines: try container.decodeIfPresent(Int.self, forKey: .minChangedLines) ?? 200)
        case "outsideExpectedArea":
            self = .outsideExpectedArea
        default:
            self = .anyChange
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .anyChange:
            try container.encode("anyChange", forKey: .type)
        case .fileDeleted:
            try container.encode("fileDeleted", forKey: .type)
        case .addedLine(let patterns):
            try container.encode("addedLine", forKey: .type)
            try container.encode(patterns, forKey: .patterns)
        case .removedLine(let patterns, let onlyWhenNetRemoval):
            try container.encode("removedLine", forKey: .type)
            try container.encode(patterns, forKey: .patterns)
            try container.encode(onlyWhenNetRemoval, forKey: .onlyWhenNetRemoval)
        case .largeHunk(let minChangedLines):
            try container.encode("largeHunk", forKey: .type)
            try container.encode(minChangedLines, forKey: .minChangedLines)
        case .outsideExpectedArea:
            try container.encode("outsideExpectedArea", forKey: .type)
        }
    }
}

nonisolated struct ReviewRiskRule: Identifiable, Codable, Equatable, Sendable {
    var id: String
    var name: String
    var detail: String
    var severity: ReviewRiskSeverity
    var isEnabled: Bool
    /// Empty means every file.
    var pathPatterns: [String]
    var trigger: ReviewRiskTrigger
    /// Findings of this rule never carry the matched text.
    var hidesMatchedText: Bool

    init(
        id: String, name: String, detail: String, severity: ReviewRiskSeverity,
        isEnabled: Bool = true, pathPatterns: [String] = [], trigger: ReviewRiskTrigger,
        hidesMatchedText: Bool = false
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.severity = severity
        self.isEnabled = isEnabled
        self.pathPatterns = pathPatterns
        self.trigger = trigger
        self.hidesMatchedText = hidesMatchedText
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        detail = try container.decodeIfPresent(String.self, forKey: .detail) ?? ""
        severity = try container.decodeIfPresent(ReviewRiskSeverity.self, forKey: .severity) ?? .medium
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        pathPatterns = try container.decodeIfPresent([String].self, forKey: .pathPatterns) ?? []
        trigger = try container.decode(ReviewRiskTrigger.self, forKey: .trigger)
        hidesMatchedText = try container.decodeIfPresent(Bool.self, forKey: .hidesMatchedText) ?? false
    }

    var isBuiltIn: Bool { id.hasPrefix("builtin.") }

    /// The first invalid regular expression, for the rule editor. The evaluator ignores these.
    var validationError: String? {
        let patterns: [String]
        switch trigger {
        case .addedLine(let list), .removedLine(let list, _): patterns = list
        default: return nil
        }
        for pattern in patterns {
            do { _ = try NSRegularExpression(pattern: pattern) }
            catch { return "Invalid pattern \"\(pattern)\"." }
        }
        return nil
    }
}

nonisolated struct ReviewRiskFinding: Identifiable, Equatable, Sendable {
    let ruleID: String
    let ruleName: String
    let severity: ReviewRiskSeverity
    let explanation: String
    let path: String
    /// nil when the finding concerns the whole file.
    let unitID: String?
    let lineNumber: Int?
    /// The matching line, trimmed; nil for rules that hide matches.
    let matchedText: String?

    var id: String { "\(ruleID)|\(path)|\(unitID ?? "-")|\(lineNumber.map(String.init) ?? "-")" }
}

/// Path globs: `*`, `**` and `?`. A pattern without `/` matches a file name or a folder name at
/// any depth; a pattern with `/` is anchored at the repository root unless it starts with `**/`.
/// A trailing `/`, or a pattern without wildcards, also covers everything beneath it.
nonisolated struct ReviewGlob: Sendable {
    private static let cache = NSLock()
    private nonisolated(unsafe) static var compiled: [String: ReviewGlob] = [:]

    /// Compiled globs are kept: static pattern lists are matched once per unit.
    static func cached(_ pattern: String) -> ReviewGlob {
        cache.lock()
        defer { cache.unlock() }
        if let glob = compiled[pattern] { return glob }
        let glob = ReviewGlob(pattern)
        compiled[pattern] = glob
        return glob
    }

    private let regex: NSRegularExpression?
    private let hasSlash: Bool
    private let isLiteral: Bool
    private let literal: String

    init(_ pattern: String) {
        var text = pattern.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("./") { text.removeFirst(2) }
        let folderOnly = text.hasSuffix("/")
        while text.hasSuffix("/") { text.removeLast() }
        let wildcard = text.contains("*") || text.contains("?")
        hasSlash = text.contains("/")
        isLiteral = !wildcard
        literal = text
        if text.isEmpty {
            regex = nil
        } else if wildcard || folderOnly {
            regex = try? NSRegularExpression(pattern: Self.regexSource(for: text), options: [])
        } else {
            regex = nil
        }
    }

    func matches(_ path: String) -> Bool {
        guard !literal.isEmpty else { return false }
        let components = path.split(separator: "/").map(String.init)
        if hasSlash {
            if isLiteral { return path == literal || path.hasPrefix(literal + "/") }
            return matchesPrefix(path)
        }
        if isLiteral { return components.contains(literal) }
        guard let regex else { return false }
        return components.contains { name in
            regex.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil
        }
    }

    private func matchesPrefix(_ path: String) -> Bool {
        guard let regex else { return false }
        // A pattern also covers what lies beneath a matching folder.
        var candidate = path
        while true {
            if regex.firstMatch(in: candidate, range: NSRange(candidate.startIndex..., in: candidate)) != nil { return true }
            guard let slash = candidate.lastIndex(of: "/") else { return false }
            candidate = String(candidate[..<slash])
        }
    }

    private static func regexSource(for glob: String) -> String {
        var source = "^"
        let characters = Array(glob)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "*" {
                if index + 1 < characters.count, characters[index + 1] == "*" {
                    if index + 2 < characters.count, characters[index + 2] == "/" {
                        source += "(?:.*/)?"
                        index += 3
                    } else {
                        source += ".*"
                        index += 2
                    }
                    continue
                }
                source += "[^/]*"
            } else if character == "?" {
                source += "[^/]"
            } else {
                source += NSRegularExpression.escapedPattern(for: String(character))
            }
            index += 1
        }
        return source + "$"
    }
}

nonisolated enum ReviewPathCategories {
    static let tests = [
        "Tests", "tests", "Test", "__tests__", "spec", "specs",
        "*Tests.swift", "*Test.swift", "*Tests.kt", "*Test.kt", "*Tests.java", "*Test.java",
        "*Tests.cs", "*Test.cs", "*_test.go", "*_test.py", "test_*.py", "*_test.rs", "*_spec.rb",
        "*.test.*", "*.spec.*"
    ]
    static let lockfiles = [
        "package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "Package.resolved", "Podfile.lock",
        "Cartfile.resolved", "Cargo.lock", "Gemfile.lock", "poetry.lock", "Pipfile.lock", "composer.lock",
        "go.sum", "gradle.lockfile", "flake.lock"
    ]
    static let dependencyManifests = [
        "package.json", "Package.swift", "Podfile", "Cartfile", "Cargo.toml", "go.mod", "Gemfile",
        "pyproject.toml", "requirements*.txt", "build.gradle", "build.gradle.kts", "pom.xml"
    ]
    static let buildAndCI = [
        ".github/**", ".gitlab-ci.yml", ".circleci/**", "Jenkinsfile", "azure-pipelines.yml",
        "Dockerfile", "docker-compose*.yml", "docker-compose*.yaml", "Makefile", "CMakeLists.txt",
        "Package.swift", "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts",
        "pom.xml", "Podfile", "Cartfile", "*.xcconfig", "*.pbxproj", "package.json", "tsconfig*.json",
        "webpack.config.*", "vite.config.*", "Gemfile", "pyproject.toml", "setup.py", "Cargo.toml", "go.mod",
        ".xcode-version", ".swiftlint.yml"
    ]
    static let propertyLists = ["*.entitlements", "Info.plist", "*-Info.plist", "*Info.plist"]
    static let documentation = [
        "*.md", "*.markdown", "*.rst", "*.adoc", "docs", "doc", "README*", "CHANGELOG*", "LICENSE*", "CONTRIBUTING*"
    ]

    static func matches(_ path: String, patterns: [String]) -> Bool {
        patterns.contains { ReviewGlob.cached($0).matches(path) }
    }
}

nonisolated enum ReviewSecretPatterns {
    /// Line patterns for credentials. Used by the built-in rule and, independently of the user's
    /// rules, to keep matching hunks out of AI requests.
    static let linePatterns = [
        #"-----BEGIN (?:RSA |EC |DSA |OPENSSH |PGP |ENCRYPTED )?PRIVATE KEY"#,
        #"\bAKIA[0-9A-Z]{16}\b"#,
        #"\bgh[pousr]_[A-Za-z0-9]{20,}"#,
        #"\bgithub_pat_[A-Za-z0-9_]{20,}"#,
        #"\bxox[a-z]-[A-Za-z0-9-]{10,}"#,
        #"\bsk-[A-Za-z0-9_-]{20,}"#,
        #"\bAIza[0-9A-Za-z_-]{35}"#,
        #"(?i)(?:api[_-]?key|secret|passw(?:or)?d|token)["']?\s*[:=]\s*["'][^"'\s]{8,}["']"#,
        // Unquoted env, ini and yaml assignments; the value must mix letters and digits so
        // `token = nextToken()` and `password: String` do not match.
        #"(?i)[A-Za-z0-9_.-]*(?:secret|passw(?:or)?d|passwd|token|api[_-]?key|access[_-]?key|private[_-]?key)[A-Za-z0-9_.-]*["']?\s*[:=]\s*(?=[A-Za-z0-9+/=_.-]*\d)(?=[A-Za-z0-9+/=_.-]*[A-Za-z])[A-Za-z0-9+/=_.-]{8,}\s*$"#
    ]

    static let pathPatterns = [
        ".env", ".env.*", "*.pem", "*.p12", "*.pfx", "*.key", "id_rsa", "id_rsa.*", "id_ed25519",
        "id_ecdsa", "*.keystore", "*.jks", ".netrc"
    ]
}

nonisolated enum ReviewRiskDefaults {
    static let rules: [ReviewRiskRule] = [
        ReviewRiskRule(
            id: "builtin.tests-deleted", name: "Tests deleted",
            detail: "A test file was deleted.",
            severity: .high, pathPatterns: ReviewPathCategories.tests, trigger: .fileDeleted
        ),
        ReviewRiskRule(
            id: "builtin.tests-skipped", name: "Tests skipped or focused",
            detail: "A change adds a call that skips, disables or focuses tests.",
            severity: .high, pathPatterns: ReviewPathCategories.tests,
            trigger: .addedLine([
                #"\bXCTSkip"#, #"\.skip\("#, #"\bxit\("#, #"\bxdescribe\("#, #"@Ignore\b"#, #"@Disabled\b"#,
                #"pytest\.mark\.skip"#, #"\bt\.Skip\("#, #"#\[ignore\]"#, #"\.only\("#, #"\.disabled\("#
            ])
        ),
        ReviewRiskRule(
            id: "builtin.tests-assertions-removed", name: "Test assertions removed",
            detail: "A test file removes more assertions or test cases than it adds.",
            severity: .medium, pathPatterns: ReviewPathCategories.tests,
            trigger: .removedLine([
                #"\bXCTAssert\w*\("#, #"#expect\("#, #"#require\("#, #"@Test\b"#, #"\bfunc test\w*\("#,
                #"\bassert\w*\("#, #"\bexpect\("#, #"\b(?:it|test)\(\s*["'`]"#, #"\bdef test_\w*\("#,
                #"#\[test\]"#, #"\bt\.Run\("#
            ], onlyWhenNetRemoval: true)
        ),
        ReviewRiskRule(
            id: "builtin.build-config", name: "Build, CI or configuration",
            detail: "Build, CI or project configuration changed.",
            severity: .medium, pathPatterns: ReviewPathCategories.buildAndCI, trigger: .anyChange
        ),
        ReviewRiskRule(
            id: "builtin.lockfiles", name: "Lockfile changed",
            detail: "A dependency lockfile changed.",
            severity: .low, pathPatterns: ReviewPathCategories.lockfiles, trigger: .anyChange
        ),
        ReviewRiskRule(
            id: "builtin.entitlements", name: "Entitlements or Info.plist",
            detail: "Entitlements or an Info.plist changed, which can change permissions or distribution.",
            severity: .high, pathPatterns: ReviewPathCategories.propertyLists, trigger: .anyChange
        ),
        ReviewRiskRule(
            id: "builtin.secrets", name: "Possible secret",
            detail: "An added line looks like a key, token or password.",
            severity: .high, trigger: .addedLine(ReviewSecretPatterns.linePatterns), hidesMatchedText: true
        ),
        ReviewRiskRule(
            id: "builtin.large-hunk", name: "Very large change",
            detail: "This change touches 200 or more lines.",
            severity: .medium, trigger: .largeHunk(minChangedLines: 200)
        ),
        ReviewRiskRule(
            id: "builtin.public-api", name: "Public API removed or changed",
            detail: "A removed line declared something public.",
            severity: .medium,
            trigger: .removedLine([#"^\s*(?:public|open|export|pub)\b"#], onlyWhenNetRemoval: false)
        ),
        ReviewRiskRule(
            id: "builtin.outside-area", name: "Outside the expected area",
            detail: "This file is outside the expected area for this change.",
            severity: .medium, trigger: .outsideExpectedArea
        )
    ]
}
