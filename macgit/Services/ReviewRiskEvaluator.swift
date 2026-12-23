// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum ReviewRiskEvaluator {
    static let maxMatchedLineLength = 4096

    private struct CompiledRule {
        let rule: ReviewRiskRule
        let globs: [ReviewGlob]
        let regexes: [NSRegularExpression]
    }

    /// Findings for every enabled rule. Rules with invalid regular expressions are skipped
    /// without affecting the others. Throws `CancellationError` when the task is cancelled.
    static func evaluate(
        files: [ReviewFile],
        rules: [ReviewRiskRule],
        expectedArea: [String] = []
    ) throws -> [ReviewRiskFinding] {
        let compiled: [CompiledRule] = rules.compactMap { rule in
            guard rule.isEnabled else { return nil }
            var regexes: [NSRegularExpression] = []
            switch rule.trigger {
            case .addedLine(let patterns), .removedLine(let patterns, _):
                regexes = patterns.compactMap { try? NSRegularExpression(pattern: $0) }
                if regexes.isEmpty { return nil }
            default:
                break
            }
            return CompiledRule(rule: rule, globs: rule.pathPatterns.map(ReviewGlob.cached), regexes: regexes)
        }
        let areaGlobs = expectedArea.map(ReviewGlob.init)

        var findings: [ReviewRiskFinding] = []
        for file in files {
            try Task.checkCancellation()
            for entry in compiled where appliesTo(entry, file: file) {
                findings.append(contentsOf: try evaluate(entry, file: file, areaGlobs: areaGlobs))
            }
        }
        return findings
    }

    static func findings(_ findings: [ReviewRiskFinding], forUnit unitID: String) -> [ReviewRiskFinding] {
        findings.filter { $0.unitID == unitID }
    }

    /// Everything shown on a file row: findings of the file and of its units.
    static func findings(_ findings: [ReviewRiskFinding], forPath path: String) -> [ReviewRiskFinding] {
        findings.filter { $0.path == path }
    }

    static func highestSeverity(of findings: [ReviewRiskFinding]) -> ReviewRiskSeverity? {
        findings.map(\.severity).max()
    }

    private static func appliesTo(_ entry: CompiledRule, file: ReviewFile) -> Bool {
        if entry.globs.isEmpty { return true }
        return entry.globs.contains { glob in
            glob.matches(file.path) || (file.oldPath.map(glob.matches) ?? false)
        }
    }

    private static func evaluate(
        _ entry: CompiledRule, file: ReviewFile, areaGlobs: [ReviewGlob]
    ) throws -> [ReviewRiskFinding] {
        let rule = entry.rule
        func finding(unit: ReviewUnit?, line: Int?, text: String?) -> ReviewRiskFinding {
            ReviewRiskFinding(
                ruleID: rule.id, ruleName: rule.name, severity: rule.severity, explanation: rule.detail,
                path: file.path, unitID: unit?.id, lineNumber: line,
                matchedText: rule.hidesMatchedText ? nil : text.map(preview)
            )
        }

        switch rule.trigger {
        case .anyChange:
            return [finding(unit: nil, line: nil, text: nil)]
        case .fileDeleted:
            guard file.status == .deleted else { return [] }
            return [finding(unit: file.units.count == 1 ? file.units[0] : nil, line: nil, text: nil)]
        case .outsideExpectedArea:
            guard !areaGlobs.isEmpty else { return [] }
            let inside = areaGlobs.contains { glob in
                glob.matches(file.path) && (file.oldPath.map(glob.matches) ?? true)
            }
            return inside ? [] : [finding(unit: nil, line: nil, text: nil)]
        case .largeHunk(let minimum):
            return file.units.filter { unit in
                unit.wholeFileKind == .truncated || unit.addedCount + unit.removedCount >= minimum
            }.map { finding(unit: $0, line: nil, text: nil) }
        case .addedLine:
            var result: [ReviewRiskFinding] = []
            for unit in file.units {
                try Task.checkCancellation()
                if let match = firstMatch(in: unit, type: .added, regexes: entry.regexes) {
                    result.append(finding(unit: unit, line: match.line.newLineNumber, text: match.line.text))
                }
            }
            return result
        case .removedLine(_, let onlyWhenNetRemoval):
            var result: [ReviewRiskFinding] = []
            for unit in file.units {
                try Task.checkCancellation()
                guard let match = firstMatch(in: unit, type: .removed, regexes: entry.regexes) else { continue }
                if onlyWhenNetRemoval {
                    let removed = count(in: unit, type: .removed, regexes: entry.regexes)
                    let added = count(in: unit, type: .added, regexes: entry.regexes)
                    guard removed > added else { continue }
                }
                result.append(finding(unit: unit, line: match.line.oldLineNumber, text: match.line.text))
            }
            return result
        }
    }

    private static func firstMatch(
        in unit: ReviewUnit, type: DiffLineType, regexes: [NSRegularExpression]
    ) -> (line: DiffLine, regex: NSRegularExpression)? {
        for hunk in unit.displayHunks {
            for line in hunk.lines where line.type == type {
                if let regex = matchingRegex(line.text, regexes) { return (line, regex) }
            }
        }
        return nil
    }

    private static func count(in unit: ReviewUnit, type: DiffLineType, regexes: [NSRegularExpression]) -> Int {
        var total = 0
        for hunk in unit.displayHunks {
            for line in hunk.lines where line.type == type && matchingRegex(line.text, regexes) != nil {
                total += 1
            }
        }
        return total
    }

    /// Rule matching looks at the first `maxMatchedLineLength` characters of a line; the secret
    /// redactor passes `truncating: false` so nothing further into a long line can slip through.
    static func matchingRegex(
        _ text: String, _ regexes: [NSRegularExpression], truncating: Bool = true
    ) -> NSRegularExpression? {
        let bounded = truncating && text.count > maxMatchedLineLength ? String(text.prefix(maxMatchedLineLength)) : text
        let range = NSRange(bounded.startIndex..., in: bounded)
        return regexes.first { $0.firstMatch(in: bounded, range: range) != nil }
    }

    private static func preview(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.count > 200 ? String(trimmed.prefix(200)) + "…" : trimmed
    }
}
