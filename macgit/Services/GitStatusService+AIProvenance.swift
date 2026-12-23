// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension GitStatusService {
    private static let provenanceChunkSize = 1000

    /// Maps each AI-assisted commit among `hashes` to the names of the rules it matches.
    /// Returns an empty map when detection fails or no rule has a usable pattern.
    func aiProvenance(
        for hashes: [String],
        ruleSet: AIProvenanceRuleSet,
        in repositoryURL: URL
    ) async -> [String: [String]] {
        let grepArguments = ruleSet.grepArguments
        guard !grepArguments.isEmpty else { return [:] }
        let candidates = Self.provenanceCandidates(hashes)
        guard !candidates.isEmpty else { return [:] }

        let matcher = ruleSet.matcher()
        var result: [String: [String]] = [:]
        var start = 0
        while start < candidates.count {
            if Task.isCancelled { return [:] }
            let chunk = Array(candidates[start..<min(start + Self.provenanceChunkSize, candidates.count)])
            start += Self.provenanceChunkSize
            guard let output = try? await runGit(
                arguments: ["log", "--no-walk", "--no-notes", "--no-show-signature", "-E", "-i"]
                    + grepArguments + ["--format=%H%x00%B%x1e"] + chunk,
                in: repositoryURL
            ) else { return [:] }
            for (hash, message) in Self.parseProvenanceLog(output) {
                let names = matcher.matchingRuleNames(in: message)
                if !names.isEmpty { result[hash] = names }
            }
        }
        return Task.isCancelled ? [:] : result
    }

    nonisolated static func provenanceCandidates(_ hashes: [String]) -> [String] {
        var seen = Set<String>()
        return hashes.filter { hash in
            let isHex = !hash.isEmpty && hash.allSatisfy(\.isHexDigit)
            return isHex && hash.contains(where: { $0 != "0" }) && seen.insert(hash).inserted
        }
    }

    nonisolated static func parseProvenanceLog(_ output: String) -> [(hash: String, message: String)] {
        output.split(separator: "\u{1e}").compactMap { record in
            let trimmed = record.drop(while: \.isNewline)
            guard let separator = trimmed.firstIndex(of: "\u{0}") else { return nil }
            let hash = String(trimmed[..<separator])
            guard !hash.isEmpty else { return nil }
            return (hash, String(trimmed[separator...].dropFirst()))
        }
    }
}
