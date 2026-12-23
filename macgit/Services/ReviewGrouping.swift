// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum ReviewGroupKind: String, Sendable {
    case formatting
    case dependencies
    case configuration
    case documentation
    case tests
    case folder
    /// Proposed by the AI provider rather than by the built-in rules.
    case suggested
}

nonisolated struct ReviewGroupSuggestion: Equatable, Sendable {
    let title: String
    let kind: ReviewGroupKind
    let unitIDs: [String]
}

/// Groups units by kind without any AI. Every unit lands in exactly one group.
nonisolated enum ReviewGrouping {
    private static let genericFolders: Set<String> = [
        "src", "source", "sources", "app", "lib", "main", "java", "kotlin", "packages", "internal", "pkg"
    ]

    static func groups(for files: [ReviewFile]) -> [ReviewGroupSuggestion] {
        var buckets: [ReviewGroupKind: [String]] = [:]
        var folderOrder: [String] = []
        var folderBuckets: [String: [String]] = [:]

        for file in files {
            for unit in file.units {
                let kind = category(of: unit, in: file)
                if kind == .folder {
                    let folder = meaningfulFolder(of: file.path)
                    if folderBuckets[folder] == nil { folderOrder.append(folder) }
                    folderBuckets[folder, default: []].append(unit.id)
                } else {
                    buckets[kind, default: []].append(unit.id)
                }
            }
        }

        var result: [ReviewGroupSuggestion] = []
        let titled: [(ReviewGroupKind, String)] = [
            (.formatting, "Formatting changes"),
            (.dependencies, "Dependency updates"),
            (.configuration, "Build and configuration"),
            (.documentation, "Documentation"),
            (.tests, "Tests")
        ]
        for (kind, title) in titled {
            if let ids = buckets[kind], !ids.isEmpty {
                result.append(ReviewGroupSuggestion(title: title, kind: kind, unitIDs: ids))
            }
        }
        for folder in folderOrder {
            let title = folder.isEmpty ? "Other changes" : "Changes in \(folder)"
            result.append(ReviewGroupSuggestion(title: title, kind: .folder, unitIDs: folderBuckets[folder] ?? []))
        }
        return result
    }

    static func category(of unit: ReviewUnit, in file: ReviewFile) -> ReviewGroupKind {
        if isFormattingOnly(unit) { return .formatting }
        let paths = file.paths
        func matches(_ patterns: [String]) -> Bool {
            paths.contains { ReviewPathCategories.matches($0, patterns: patterns) }
        }
        if matches(ReviewPathCategories.lockfiles) || matches(ReviewPathCategories.dependencyManifests) {
            return .dependencies
        }
        if matches(ReviewPathCategories.buildAndCI) || matches(ReviewPathCategories.propertyLists) {
            return .configuration
        }
        if matches(ReviewPathCategories.documentation) { return .documentation }
        if matches(ReviewPathCategories.tests) { return .tests }
        return .folder
    }

    /// True when the added and removed lines are equal once whitespace is removed.
    static func isFormattingOnly(_ unit: ReviewUnit) -> Bool {
        guard unit.hunkPatch != nil else { return false }
        var added = ""
        var removed = ""
        var changedLines = 0
        for hunk in unit.displayHunks {
            for line in hunk.lines {
                switch line.type {
                case .added:
                    added += stripped(line.text)
                    changedLines += 1
                case .removed:
                    removed += stripped(line.text)
                    changedLines += 1
                default:
                    break
                }
            }
        }
        return changedLines > 0 && added == removed
    }

    private static func stripped(_ text: String) -> String {
        String(text.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) })
    }

    static func meaningfulFolder(of path: String) -> String {
        var directories = path.split(separator: "/").dropLast().map(String.init)
        while directories.count > 1, genericFolders.contains(directories[0].lowercased()) {
            directories.removeFirst()
        }
        return directories.first ?? ""
    }
}
