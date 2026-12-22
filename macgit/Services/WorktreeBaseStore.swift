// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// The base branch a person picked for a worktree branch in the Worktree Dashboard.
///
/// The choice is kept on this Mac only, inside the repository's Git common directory next to
/// `WorktreeLabelStore`. It is never synced and is not part of `CloudSettingsDocument`.
struct WorktreeBaseStore {
    nonisolated init() {}

    nonisolated func bases(in gitCommonDirectory: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: basesURL(in: gitCommonDirectory)),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    nonisolated func base(for branch: String, in gitCommonDirectory: URL) -> String? {
        bases(in: gitCommonDirectory)[branch]
    }

    /// Stores the override for `branch`; an empty or nil `base` removes it.
    nonisolated func setBase(_ base: String?, for branch: String, in gitCommonDirectory: URL) throws {
        var current = bases(in: gitCommonDirectory)
        let trimmed = (base ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            current.removeValue(forKey: branch)
        } else {
            current[branch] = trimmed
        }
        try write(current, in: gitCommonDirectory)
    }

    private nonisolated func basesURL(in gitCommonDirectory: URL) -> URL {
        gitCommonDirectory
            .appendingPathComponent("macgit", isDirectory: true)
            .appendingPathComponent("worktree-bases.json")
    }

    private nonisolated func write(_ bases: [String: String], in gitCommonDirectory: URL) throws {
        let url = basesURL(in: gitCommonDirectory)
        try FileManager().createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(bases).write(to: url, options: .atomic)
    }
}
