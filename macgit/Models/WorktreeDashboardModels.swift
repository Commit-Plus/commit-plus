// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Why a worktree row has no usable working folder or branch.
nonisolated enum WorktreeDashboardState: Equatable, Sendable {
    case normal
    case detached
    case locked
    case missing
    case prunable

    var label: String? {
        switch self {
        case .normal: nil
        case .detached: "Detached"
        case .locked: "Locked"
        case .missing: "Missing"
        case .prunable: "Prunable"
        }
    }
}

nonisolated enum WorktreeBaseSource: Equatable, Sendable {
    /// The person picked it in the dashboard.
    case override
    /// Git's reflog recorded the branch as created from it.
    case createdFrom
    /// The repository's default branch.
    case repositoryDefault
}

nonisolated struct WorktreeBaseResolution: Equatable, Sendable {
    let branch: String?
    let source: WorktreeBaseSource
}

nonisolated struct WorktreeDashboardStats: Equatable, Sendable {
    var ahead = 0
    var behind = 0
    var uncommittedCount = 0
    var addedLines = 0
    var removedLines = 0
    /// Paths changed against the merge-base with the base, committed or not, including untracked files.
    var changedPaths: Set<String> = []
    var lastModified: Date?
    var mergeBase: String?
}

nonisolated struct WorktreeAgentSession: Equatable, Sendable {
    enum Source: Equatable, Sendable {
        case checkpoint
        case audit
    }

    let name: String
    let lastSeen: Date
    let source: Source
}

nonisolated struct WorktreeDashboardRow: Identifiable, Equatable, Sendable {
    var id: URL { path }
    let path: URL
    let head: String
    let branch: String?
    let label: String?
    let isMain: Bool
    let isLocked: Bool
    let state: WorktreeDashboardState
    let base: WorktreeBaseResolution
    var stats: WorktreeDashboardStats?
    var agent: WorktreeAgentSession?

    var displayTitle: String {
        if let label, !label.isEmpty { return label }
        if let branch { return branch }
        return "detached \(head)"
    }

    /// Stats are only available for a worktree whose folder exists.
    var hasStats: Bool { stats != nil }

    var canDiscard: Bool { !isMain && !isLocked }
}

/// A file changed in more than one worktree.
nonisolated struct WorktreeOverlap: Equatable, Sendable {
    let path: String
    let worktrees: [URL]
}

nonisolated enum WorktreeOverlapDetector {
    /// Files changed in two or more worktrees, sorted by path. Worktree URLs keep the input order.
    static func overlaps(in changedPathsByWorktree: [(worktree: URL, paths: Set<String>)]) -> [WorktreeOverlap] {
        var owners: [String: [URL]] = [:]
        for entry in changedPathsByWorktree {
            for path in entry.paths {
                owners[path, default: []].append(entry.worktree)
            }
        }
        return owners
            .filter { $0.value.count >= 2 }
            .map { WorktreeOverlap(path: $0.key, worktrees: $0.value) }
            .sorted { $0.path < $1.path }
    }
}

nonisolated enum WorktreeConflictPreview: Equatable, Sendable {
    case clean
    case conflicts([String])
    /// Git cannot compute the preview, for example because it is older than 2.38.
    case unavailable(String)
}

/// The combined diff of a worktree against its base: committed, uncommitted and untracked files.
///
/// `snapshot` compares the merge-base with a temporary commit of the working tree, so it plugs into
/// the same read-only comparison services the Checkpoints window uses.
nonisolated struct WorktreeCombinedDiff: Sendable {
    let snapshot: ReferenceComparisonSnapshot
    let files: [CommitFileChange]
}

/// One side of a conflict preview.
nonisolated enum WorktreeConflictSide: Equatable, Sendable {
    /// A worktree, including its uncommitted changes.
    case worktree(URL)
    /// A branch or other revision.
    case revision(String)
}

/// A commit of a worktree's branch that its base lacks, for the cherry-pick picker.
nonisolated struct WorktreeCommitSummary: Identifiable, Equatable, Sendable {
    let hash: String
    let author: String
    let date: Date
    let subject: String

    var id: String { hash }
    var shortHash: String { String(hash.prefix(7)) }
}
