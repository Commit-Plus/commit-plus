// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum ReviewScope: Hashable, Sendable {
    case uncommitted
    case branch(base: String)

    /// Stable key for persisted review marks.
    var key: String {
        switch self {
        case .uncommitted: "uncommitted"
        case .branch(let base): "branch:\(base)"
        }
    }

    var isReadOnly: Bool {
        if case .branch = self { return true }
        return false
    }
}

nonisolated enum ReviewChangeStatus: String, Sendable {
    case added
    case modified
    case deleted
    case renamed
    case copied
    case typeChanged
}

/// Why a file cannot be split into independently appliable hunks.
nonisolated enum ReviewWholeFileKind: String, Sendable {
    case added
    case deleted
    case renamed
    case copied
    case binary
    case modeChange
    case typeChange
    case symlink
    case submodule
    case nonText
    case truncated
}

/// One `-U3` hunk with the exact bytes needed to apply it on its own.
nonisolated struct ReviewHunkPatch: Hashable, Sendable {
    /// The `--- a/…` and `+++ b/…` lines exactly as Git printed them, each ending in a newline.
    let fileHeader: String
    /// The `@@` line and its body lines, each ending in a newline.
    let text: String
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int

    var patch: String { fileHeader + text }

    /// Net change in line count when the hunk is applied.
    var lineDelta: Int { newCount - oldCount }

    /// The lines after the `@@` line; equal bodies at the same `oldStart` are the same change.
    var body: String {
        guard let newline = text.firstIndex(of: "\n") else { return "" }
        return String(text[text.index(after: newline)...])
    }

    /// The hunk with its header positions replaced. Start values follow Git's convention that a
    /// range of zero lines names the line before it.
    func text(oldStart: Int, newStart: Int) -> String {
        guard let newline = text.firstIndex(of: "\n") else { return text }
        let first = text[..<newline]
        var trailer = ""
        if let close = first.range(of: " @@", range: first.index(first.startIndex, offsetBy: 3)..<first.endIndex) {
            trailer = String(first[close.upperBound...])
        }
        func range(_ start: Int, _ count: Int) -> String { count == 1 ? "\(start)" : "\(start),\(count)" }
        let header = "@@ -\(range(oldStart, oldCount)) +\(range(newStart, newCount)) @@\(trailer)"
        return header + text[newline...]
    }
}

nonisolated enum ReviewUnitContent: Sendable {
    case hunk(ReviewHunkPatch, DiffHunk)
    case wholeFile(kind: ReviewWholeFileKind, hunks: [DiffHunk])
}

nonisolated struct ReviewUnit: Identifiable, Sendable, Equatable {
    let id: String
    let path: String
    let oldPath: String?
    let content: ReviewUnitContent
    let addedCount: Int
    let removedCount: Int

    static func == (lhs: ReviewUnit, rhs: ReviewUnit) -> Bool {
        lhs.id == rhs.id
    }

    var isWholeFile: Bool {
        if case .wholeFile = content { return true }
        return false
    }

    var wholeFileKind: ReviewWholeFileKind? {
        if case .wholeFile(let kind, _) = content { return kind }
        return nil
    }

    var hunkPatch: ReviewHunkPatch? {
        if case .hunk(let patch, _) = content { return patch }
        return nil
    }

    var displayHunks: [DiffHunk] {
        switch content {
        case .hunk(_, let hunk): [hunk]
        case .wholeFile(_, let hunks): hunks
        }
    }

    /// Every path a whole-file action must cover: a rename touches both.
    var paths: [String] {
        if let oldPath, oldPath != path { return [path, oldPath] }
        return [path]
    }
}

nonisolated struct ReviewFile: Identifiable, Sendable {
    var id: String { path }
    let path: String
    let oldPath: String?
    let status: ReviewChangeStatus
    let oldMode: String
    let newMode: String
    let units: [ReviewUnit]
    var isPartlyStaged: Bool
    let isBinary: Bool
    let isTruncated: Bool
    /// Blob ids of both sides, to compare the file with another diff of the same base.
    let oldID: String
    let newID: String

    var addedCount: Int { units.reduce(0) { $0 + $1.addedCount } }
    var removedCount: Int { units.reduce(0) { $0 + $1.removedCount } }

    var paths: [String] {
        if let oldPath, oldPath != path { return [path, oldPath] }
        return [path]
    }
}

nonisolated struct ReviewSnapshot: Sendable {
    let scope: ReviewScope
    /// The commit (or the empty tree for an unborn branch) the review compares against.
    let baseCommit: String
    /// The transient commit holding the working tree, including untracked files.
    let targetCommit: String
    let worktreeTreeHash: String
    let indexTreeHash: String?
    let headHash: String?
    let branchName: String?
    var files: [ReviewFile]
    var acceptedUnitIDs: Set<String>
    let skippedPaths: [String]
    let isTruncated: Bool

    var isUnborn: Bool { headHash == nil }
    var units: [ReviewUnit] { files.flatMap(\.units) }

    func unit(withID id: String) -> ReviewUnit? {
        for file in files {
            if let unit = file.units.first(where: { $0.id == id }) { return unit }
        }
        return nil
    }

    func file(containing unitID: String) -> ReviewFile? {
        files.first { $0.units.contains { $0.id == unitID } }
    }

    func file(at path: String) -> ReviewFile? {
        files.first { $0.path == path }
    }
}

nonisolated enum ReviewLimits {
    static let maxFileChangedLines = 20_000
    static let maxTotalChangedLines = 150_000
    static let maxPatchBytes = 64 * 1024 * 1024
}

nonisolated struct ReviewSplitGroup: Equatable, Sendable {
    let message: String
    let unitIDs: [String]
}

nonisolated struct ReviewSplitCommit: Equatable, Sendable {
    let hash: String
    let message: String
    let unitIDs: [String]
}

nonisolated struct ReviewSplitResult: Sendable {
    let commits: [ReviewSplitCommit]
    let oldHead: String
    let newHead: String
    /// Units that were not part of any group; they are left unstaged.
    let unassignedUnitIDs: [String]
    let undoEntry: GitUndoEntry
}

nonisolated enum ReviewError: LocalizedError, Equatable {
    case readOnly
    case unknownUnit
    case alreadyAccepted
    case notAccepted
    case unitIsAccepted
    case partlyStaged(String)
    case changedSinceReview(String)
    case stagedChanged(String)
    case submoduleReject(String)
    case unsafePath(String)
    case conflicts
    case tooLarge
    case malformedDiff(String)
    case noCommonAncestor(String)
    case splitRefused(String)
    case splitFailed(String)

    var errorDescription: String? {
        switch self {
        case .readOnly:
            "Branch reviews are read-only."
        case .unknownUnit:
            "This change is no longer part of the review. Reload the review."
        case .alreadyAccepted:
            "This change is already accepted."
        case .notAccepted:
            "This change is not accepted."
        case .unitIsAccepted:
            "Unaccept this change before rejecting it."
        case .partlyStaged(let path):
            "\(path) is partly staged in a way the review cannot split. Accept or unaccept the whole file instead."
        case .changedSinceReview(let path):
            "\(path) changed after the review was loaded, so nothing was done. Review it again."
        case .stagedChanged(let path):
            "The staged changes of \(path) changed since the review was loaded. Reload the review."
        case .submoduleReject(let path):
            "Changes to the submodule \(path) cannot be rejected here."
        case .unsafePath(let path):
            "Refusing to touch an unsafe path: \(path)."
        case .conflicts:
            "Resolve the merge conflicts before reviewing changes."
        case .tooLarge:
            "The changes are too large to review at once."
        case .malformedDiff(let detail):
            "Git returned a diff the review could not read (\(detail))."
        case .noCommonAncestor(let base):
            "The branch and \(base) have no common history."
        case .splitRefused(let reason):
            reason
        case .splitFailed(let reason):
            reason
        }
    }
}
