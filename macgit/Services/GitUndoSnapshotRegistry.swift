//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import Foundation

final class GitUndoSnapshotRegistry: @unchecked Sendable {
    static let shared = GitUndoSnapshotRegistry()

    private let lock = NSLock()
    private var activeSnapshotIDs: Set<UUID> = []

    func register(_ id: UUID) {
        lock.withLock {
            activeSnapshotIDs.insert(id)
        }
    }

    func unregister(_ id: UUID) {
        lock.withLock {
            activeSnapshotIDs.remove(id)
        }
    }

    func contains(_ id: UUID) -> Bool {
        lock.withLock {
            activeSnapshotIDs.contains(id)
        }
    }
}

/// Tracks working-tree checkpoint refs currently referenced by any window's undo/redo stack
/// so automatic retention pruning never deletes a checkpoint needed for undo or redo.
nonisolated final class GitUndoCheckpointRegistry: @unchecked Sendable {
    static let shared = GitUndoCheckpointRegistry()

    private let lock = NSLock()
    private var countsByRepository: [String: [String: Int]] = [:]

    private static func key(for repositoryURL: URL) -> String {
        repositoryURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func register(_ refs: Set<String>, for repositoryURL: URL) {
        guard !refs.isEmpty else { return }
        let repoKey = Self.key(for: repositoryURL)
        lock.withLock {
            var counts = countsByRepository[repoKey, default: [:]]
            for ref in refs {
                counts[ref, default: 0] += 1
            }
            countsByRepository[repoKey] = counts
        }
    }

    func unregister(_ refs: Set<String>, for repositoryURL: URL) {
        guard !refs.isEmpty else { return }
        let repoKey = Self.key(for: repositoryURL)
        lock.withLock {
            guard var counts = countsByRepository[repoKey] else { return }
            for ref in refs {
                guard let current = counts[ref] else { continue }
                if current <= 1 {
                    counts.removeValue(forKey: ref)
                } else {
                    counts[ref] = current - 1
                }
            }
            if counts.isEmpty {
                countsByRepository.removeValue(forKey: repoKey)
            } else {
                countsByRepository[repoKey] = counts
            }
        }
    }

    func protectedRefs(for repositoryURL: URL) -> Set<String> {
        let repoKey = Self.key(for: repositoryURL)
        return lock.withLock {
            Set(countsByRepository[repoKey]?.keys ?? Dictionary<String, Int>().keys)
        }
    }
}
