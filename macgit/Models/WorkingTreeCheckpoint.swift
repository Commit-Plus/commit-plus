// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum WorkingTreeCheckpointTrigger: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case manual = "manual"
    case automatic = "automatic"
    case beforeRestore = "before-restore"
    /// Captured right after a Git command run outside Commit+ rewrote the working tree, such as
    /// `reset --hard` or a checkout. The checkpoint before it holds the state the command replaced.
    case afterGitCommand = "after-git-command"
    case agent = "agent"

    var displayName: String {
        switch self {
        case .manual: "Manual"
        case .automatic: "Automatic"
        case .beforeRestore: "Before Restore"
        case .afterGitCommand: "After Git Command"
        case .agent: "Agent"
        }
    }

    var systemImage: String {
        switch self {
        case .manual: "bookmark.fill"
        case .automatic: "clock.arrow.circlepath"
        case .beforeRestore: "arrow.uturn.backward.circle"
        case .afterGitCommand: "exclamationmark.triangle"
        case .agent: "sparkles"
        }
    }

    var isAutoPrunable: Bool {
        switch self {
        case .manual: false
        case .automatic, .beforeRestore, .afterGitCommand, .agent: true
        }
    }
}

/// The newest entry of the worktree's `HEAD` reflog.
nonisolated struct HeadReflogEntry: Equatable, Sendable {
    let commitHash: String
    /// The reflog message, such as "reset: moving to HEAD~1".
    let subject: String
    let date: Date

    /// Commands that replace working-tree files with another commit's content. Commits, amends
    /// and cherry-picks only add to history and are not included.
    var rewritesWorkingTree: Bool {
        let action = subject.prefix { $0 != ":" }.lowercased()
        let rewritingActions = ["reset", "checkout", "rebase", "merge", "pull"]
        return rewritingActions.contains { action == $0 || action.hasPrefix($0 + " ") }
    }

    /// Parses `git log -g -1 --date=unix --format=%H%x00%gs%x00%gd` output.
    static func parse(_ output: String) -> HeadReflogEntry? {
        let fields = output.trimmingCharacters(in: .newlines).components(separatedBy: "\u{0}")
        guard fields.count == 3, !fields[0].isEmpty,
              let open = fields[2].firstIndex(of: "{"),
              let close = fields[2].lastIndex(of: "}"),
              open < close,
              let seconds = TimeInterval(fields[2][fields[2].index(after: open)..<close]) else {
            return nil
        }
        return HeadReflogEntry(commitHash: fields[0], subject: fields[1], date: Date(timeIntervalSince1970: seconds))
    }
}

nonisolated struct WorkingTreeCheckpointMetadata: Equatable, Hashable, Sendable {
    var trigger: WorkingTreeCheckpointTrigger
    var label: String?
    var sessionLabel: String?
    var branchName: String?
    var headHash: String?
    var indexTreeHash: String?
    var skippedPaths: [String]

    init(
        trigger: WorkingTreeCheckpointTrigger,
        label: String? = nil,
        sessionLabel: String? = nil,
        branchName: String? = nil,
        headHash: String? = nil,
        indexTreeHash: String? = nil,
        skippedPaths: [String] = []
    ) {
        self.trigger = trigger
        self.label = label
        self.sessionLabel = sessionLabel
        self.branchName = branchName
        self.headHash = headHash
        self.indexTreeHash = indexTreeHash
        self.skippedPaths = skippedPaths
    }

    /// Encodes metadata as a Git commit message with structured trailers.
    /// Backslashes and CR/LF characters inside trailer values are escaped so
    /// arbitrary labels (including multiline and non-ASCII text) round-trip
    /// through single-line Git trailers without loss.
    func encodeCommitMessage() -> String {
        let subject: String
        if let label, !label.isEmpty {
            let firstLine = label
                .split(whereSeparator: \.isNewline)
                .first
                .map(String.init) ?? ""
            let trimmed = firstLine.trimmingCharacters(in: .whitespacesAndNewlines)
            subject = trimmed.isEmpty ? "Commit+ checkpoint (\(trigger.rawValue))" : "Commit+ checkpoint: \(trimmed)"
        } else {
            subject = "Commit+ checkpoint (\(trigger.rawValue))"
        }

        var trailers: [String] = [
            "Checkpoint-Trigger: \(trigger.rawValue)"
        ]
        if let label, !label.isEmpty {
            trailers.append("Checkpoint-Label: \(Self.escapeTrailerValue(label))")
        }
        if let sessionLabel, !sessionLabel.isEmpty {
            trailers.append("Checkpoint-Session: \(Self.escapeTrailerValue(sessionLabel))")
        }
        if let branchName, !branchName.isEmpty {
            trailers.append("Checkpoint-Branch: \(Self.escapeTrailerValue(branchName))")
        }
        if let headHash, !headHash.isEmpty {
            trailers.append("Checkpoint-Head: \(Self.escapeTrailerValue(headHash))")
        }
        if let indexTreeHash, !indexTreeHash.isEmpty {
            trailers.append("Checkpoint-Index-Tree: \(Self.escapeTrailerValue(indexTreeHash))")
        }
        for path in skippedPaths where !path.isEmpty {
            trailers.append("Checkpoint-Skipped: \(Self.escapeTrailerValue(path))")
        }

        return subject + "\n\n" + trailers.joined(separator: "\n") + "\n"
    }

    /// Parses checkpoint metadata trailers from a full Git commit message body (`%(raw:body)` / `%(contents)`).
    static func decode(fromCommitMessage message: String) -> WorkingTreeCheckpointMetadata? {
        let normalized = message.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        // Trailers appear in the final non-empty paragraph of the commit message.
        var endIndex = lines.count - 1
        while endIndex >= 0 && lines[endIndex].trimmingCharacters(in: .whitespaces).isEmpty {
            endIndex -= 1
        }
        guard endIndex >= 0 else { return nil }

        var startIndex = endIndex
        while startIndex > 0 && !lines[startIndex - 1].trimmingCharacters(in: .whitespaces).isEmpty {
            startIndex -= 1
        }

        var trigger: WorkingTreeCheckpointTrigger?
        var label: String?
        var sessionLabel: String?
        var branchName: String?
        var headHash: String?
        var indexTreeHash: String?
        var skippedPaths: [String] = []

        for line in lines[startIndex...endIndex] {
            guard let colonIndex = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colonIndex]).trimmingCharacters(in: .whitespaces)
            let valueStart = line.index(after: colonIndex)
            let rawValue: String
            if valueStart < line.endIndex, line[valueStart] == " " {
                rawValue = String(line[line.index(after: valueStart)...])
            } else {
                rawValue = String(line[valueStart...])
            }

            switch key {
            case "Checkpoint-Trigger":
                trigger = WorkingTreeCheckpointTrigger(rawValue: rawValue.trimmingCharacters(in: .whitespaces))
            case "Checkpoint-Label":
                label = unescapeTrailerValue(rawValue)
            case "Checkpoint-Session":
                sessionLabel = unescapeTrailerValue(rawValue)
            case "Checkpoint-Branch":
                branchName = unescapeTrailerValue(rawValue)
            case "Checkpoint-Head":
                headHash = unescapeTrailerValue(rawValue)
            case "Checkpoint-Index-Tree":
                indexTreeHash = unescapeTrailerValue(rawValue)
            case "Checkpoint-Skipped":
                skippedPaths.append(unescapeTrailerValue(rawValue))
            default:
                break
            }
        }

        guard let trigger else { return nil }
        return WorkingTreeCheckpointMetadata(
            trigger: trigger,
            label: label,
            sessionLabel: sessionLabel,
            branchName: branchName,
            headHash: headHash,
            indexTreeHash: indexTreeHash,
            skippedPaths: skippedPaths
        )
    }

    static func escapeTrailerValue(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\":
                result.append("\\\\")
            case "\n":
                result.append("\\n")
            case "\r":
                result.append("\\r")
            default:
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }

    static func unescapeTrailerValue(_ value: String) -> String {
        var result = ""
        result.reserveCapacity(value.count)
        var iterator = value.unicodeScalars.makeIterator()
        while let scalar = iterator.next() {
            if scalar == "\\", let escaped = iterator.next() {
                switch escaped {
                case "n":
                    result.append("\n")
                case "r":
                    result.append("\r")
                case "\\":
                    result.append("\\")
                default:
                    result.unicodeScalars.append(escaped)
                }
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        return result
    }
}

nonisolated struct WorkingTreeCheckpoint: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let ref: String
    let commitHash: String
    let worktreeTreeHash: String
    let indexTreeHash: String?
    let headHash: String?
    let branchName: String?
    let trigger: WorkingTreeCheckpointTrigger
    let label: String?
    let sessionLabel: String?
    let skippedPaths: [String]
    let capturedAt: Date

    init(
        id: String,
        ref: String,
        commitHash: String,
        worktreeTreeHash: String,
        indexTreeHash: String?,
        headHash: String?,
        branchName: String?,
        trigger: WorkingTreeCheckpointTrigger,
        label: String?,
        sessionLabel: String? = nil,
        skippedPaths: [String],
        capturedAt: Date
    ) {
        self.id = id
        self.ref = ref
        self.commitHash = commitHash
        self.worktreeTreeHash = worktreeTreeHash
        self.indexTreeHash = indexTreeHash
        self.headHash = headHash
        self.branchName = branchName
        self.trigger = trigger
        self.label = label
        self.sessionLabel = sessionLabel
        self.skippedPaths = skippedPaths
        self.capturedAt = capturedAt
    }

    var canRestoreIndex: Bool {
        indexTreeHash != nil
    }

    var shortCommitHash: String {
        String(commitHash.prefix(7))
    }

    var displayTitle: String {
        if let label, !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return label
        }
        return trigger.displayName
    }

    /// The two checkpoints ordered from older to newer, so a comparison always shows what changed
    /// over time whichever of them is selected.
    static func chronological(
        _ first: WorkingTreeCheckpoint,
        _ second: WorkingTreeCheckpoint
    ) -> (older: WorkingTreeCheckpoint, newer: WorkingTreeCheckpoint) {
        first.capturedAt <= second.capturedAt ? (first, second) : (second, first)
    }
}

nonisolated struct WorkingTreeTransientSnapshot: Equatable, Sendable {
    let commitHash: String
    let worktreeTreeHash: String
    let indexTreeHash: String?
    let headHash: String?
    let branchName: String?
    let skippedPaths: [String]
}

nonisolated struct WorkingTreeCheckpointDiffStat: Equatable, Hashable, Sendable {
    let filesChanged: Int
    let insertions: Int
    let deletions: Int

    var isEmpty: Bool {
        filesChanged == 0 && insertions == 0 && deletions == 0
    }

    var summaryText: String {
        guard filesChanged > 0 else { return "No changes" }
        let fileWord = filesChanged == 1 ? "file" : "files"
        var parts = ["\(filesChanged) \(fileWord)"]
        if insertions > 0 { parts.append("+\(insertions)") }
        if deletions > 0 { parts.append("-\(deletions)") }
        return parts.joined(separator: " · ")
    }

    /// Parses output from `git diff --shortstat`.
    static func parse(shortStat: String) -> WorkingTreeCheckpointDiffStat {
        let trimmed = shortStat.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return WorkingTreeCheckpointDiffStat(filesChanged: 0, insertions: 0, deletions: 0)
        }
        var filesChanged = 0
        var insertions = 0
        var deletions = 0
        for part in trimmed.split(separator: ",") {
            let tokens = part.split(whereSeparator: \.isWhitespace)
            guard let count = tokens.first.flatMap({ Int($0) }) else { continue }
            let rest = tokens.dropFirst().joined(separator: " ").lowercased()
            if rest.contains("file") {
                filesChanged = count
            } else if rest.contains("insertion") {
                insertions = count
            } else if rest.contains("deletion") {
                deletions = count
            }
        }
        return WorkingTreeCheckpointDiffStat(
            filesChanged: filesChanged,
            insertions: insertions,
            deletions: deletions
        )
    }
}

nonisolated enum WorkingTreeCheckpointRestoreScope: Equatable, Hashable, Sendable {
    case all
    case paths([String])

    var selectedPaths: [String]? {
        switch self {
        case .all: nil
        case .paths(let paths): paths
        }
    }
}

nonisolated struct WorkingTreeCheckpointRestorePlan: Equatable, Sendable {
    let target: WorkingTreeCheckpoint
    let scope: WorkingTreeCheckpointRestoreScope
    let pathsToRestore: [String]
    let pathsToDelete: [String]
    let willRestoreIndex: Bool
    let headMismatchWarning: Bool
    let currentHeadHash: String?

    var hasChanges: Bool {
        !pathsToRestore.isEmpty || !pathsToDelete.isEmpty || willRestoreIndex
    }
}

nonisolated struct WorkingTreeCheckpointRestoreResult: Equatable, Sendable {
    let targetCheckpoint: WorkingTreeCheckpoint
    let beforeRestoreCheckpoint: WorkingTreeCheckpoint
    let scope: WorkingTreeCheckpointRestoreScope
    let restoredIndex: Bool
    let restoredPaths: [String]
    let deletedPaths: [String]
}

/// How long automatic and before-restore checkpoints are kept. Agents change files constantly, so
/// the history is short on purpose; manual checkpoints are never pruned.
nonisolated struct WorkingTreeCheckpointRetentionPolicy: Equatable, Sendable {
    static let free = WorkingTreeCheckpointRetentionPolicy(
        maxAutoCheckpoints: 200,
        maxAge: 6 * 60 * 60
    )

    static let pro = WorkingTreeCheckpointRetentionPolicy(
        maxAutoCheckpoints: 1_000,
        maxAge: 3 * 24 * 60 * 60
    )

    let maxAutoCheckpoints: Int
    let maxAge: TimeInterval
}
