// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Review marks and the expected area, kept in the worktree's own Git directory so they stay on
/// this Mac and never leave the checkout they describe.
nonisolated struct ReviewStateStore: Sendable {
    struct State: Codable, Equatable, Sendable {
        var reviewed: [String: [String]] = [:]
        var expectedArea: [String] = []
    }

    private let fileURL: URL

    init(gitDirectory: URL) {
        fileURL = gitDirectory
            .appendingPathComponent("macgit", isDirectory: true)
            .appendingPathComponent("review-state.json")
    }

    func state() -> State {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(State.self, from: data) else { return State() }
        return decoded
    }

    func reviewedUnitIDs(scope: ReviewScope) -> Set<String> {
        Set(state().reviewed[scope.key] ?? [])
    }

    var expectedArea: [String] { state().expectedArea }

    /// Stores the marks of a scope. With `validUnitIDs` the marks of units that no longer exist
    /// are dropped; pass nil for a truncated review, which must not prune what it did not read.
    func setReviewedUnitIDs(_ ids: Set<String>, scope: ReviewScope, validUnitIDs: Set<String>?) throws {
        var current = state()
        let kept = validUnitIDs.map { ids.intersection($0) } ?? ids
        if kept.isEmpty {
            current.reviewed.removeValue(forKey: scope.key)
        } else {
            current.reviewed[scope.key] = kept.sorted()
        }
        try write(current)
    }

    func setExpectedArea(_ paths: [String]) throws {
        var current = state()
        current.expectedArea = paths
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        try write(current)
    }

    private func write(_ state: State) throws {
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(state).write(to: fileURL, options: .atomic)
    }
}

extension GitStatusService {
    func reviewStateStore(in repositoryURL: URL) async throws -> ReviewStateStore {
        ReviewStateStore(gitDirectory: try await gitDirectoryURL(in: repositoryURL))
    }
}
