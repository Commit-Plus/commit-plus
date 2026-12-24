//
//  GitUndoModels.swift
//  macgit
//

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
import Combine
import SwiftUI

enum GitUndoResetMode: Equatable {
    case soft
    case mixed
    case hard

    var flag: String {
        switch self {
        case .soft: return "--soft"
        case .mixed: return "--mixed"
        case .hard: return "--hard"
        }
    }
}

indirect enum GitUndoOperation: Equatable {
    case requireCleanWorkingTree
    case requireHead(String)
    case requireCurrentBranch(String)
    case requireLocalBranchTip(name: String, expectedTip: String)
    case requireLocalBranchAbsent(String)
    case stageFiles(paths: [String])
    case unstageFiles(paths: [String])
    case applyPatch(patch: String, cached: Bool, reverse: Bool)
    case checkedWorkingTreePatch(patch: String, reverse: Bool)
    case resetHead(target: String, mode: GitUndoResetMode, expectedHead: String?)
    case commit(message: String, noVerify: Bool, signOff: Bool)
    case cherryPick(commit: String)
    case cherryPickCommits(commits: [String])
    case revert(commit: String)
    case mergeCommit(commit: String, noCommit: Bool, log: Bool)
    case mergeNoFastForward(branch: String, message: String)
    case mergeFastForward(branch: String)
    case rebaseOnto(commit: String)
    case stashPush(message: String, keepIndex: Bool, paths: [String], includeUntracked: Bool)
    case stashApply(ref: String)
    case stashApplyAndDrop(hash: String)
    case stashStore(commit: String, message: String)
    case stashDropMatchingHash(hash: String)
    case checkoutRef(ref: String)
    case createLocalBranch(name: String, startPoint: String, checkout: Bool)
    case deleteLocalBranch(name: String, force: Bool, expectedTip: String?)
    case updateLocalBranch(name: String, newTip: String, expectedTip: String)
    case createTag(name: String, commit: String, annotated: Bool, message: String?)
    case deleteTag(name: String, expectedTarget: String?)
    case renameLocalBranch(from: String, to: String)
    case deleteRemoteBranch(remote: String, branch: String, expectedHash: String)
    case pushBranch(remote: String, localBranch: String, remoteBranch: String)
    case replaceRemoteBranch(BranchForcePushPlan, restoring: Bool)
    case setUpstream(branch: String, upstream: String)
    case sequence([GitUndoOperation])
    case resetHardToHead(expectedHead: String?)
    case stashPop(ref: String)
    case restoreFileSnapshot(id: UUID)
    case deleteFileSnapshot(id: UUID)
    /// Refuses unless the snapshot's files are exactly as captured, before an operation that would
    /// overwrite or delete them.
    case requireFileSnapshotUnchanged(id: UUID)
    case discardFiles(paths: [String])
    case removeFiles(paths: [String])
    /// Deletes untracked files from the working tree; used to redo rejecting a new file.
    case removeUntrackedFiles(paths: [String])
    case removeGitFlowWorktree(path: URL, branch: String, expectedTip: String)
    case recreateGitFlowWorktree(path: URL, branch: String, baseTip: String, label: String?)
    case restoreCheckpoint(
        targetRef: String,
        scope: WorkingTreeCheckpointRestoreScope,
        restoreIndex: Bool,
        expectedWorktreeTree: String?
    )
    /// Recreates a worktree discarded from the Worktree Dashboard: its branch at `tip`, the worktree
    /// folder at `path`, the uncommitted files from `snapshot` and its label. Deletes the safety `ref`.
    case restoreDiscardedWorktree(
        path: URL,
        branch: String?,
        base: String?,
        tip: String,
        snapshot: String?,
        label: String?,
        ref: String
    )
    /// Discards the worktree again (redo): refuses unless its HEAD and files still match what
    /// `restoreDiscardedWorktree` brought back, and re-creates the safety `ref`.
    case discardWorktree(
        path: URL,
        branch: String?,
        tip: String,
        snapshot: String?,
        ref: String
    )
}

private extension GitUndoOperation {
    var fileSnapshotIDs: Set<UUID> {
        switch self {
        case .restoreFileSnapshot(let id), .deleteFileSnapshot(let id), .requireFileSnapshotUnchanged(let id):
            [id]
        case .sequence(let operations):
            operations.reduce(into: Set<UUID>()) { $0.formUnion($1.fileSnapshotIDs) }
        default:
            []
        }
    }

    var checkpointRefs: Set<String> {
        switch self {
        case .restoreCheckpoint(let targetRef, _, _, _):
            [targetRef]
        case .sequence(let operations):
            operations.reduce(into: Set<String>()) { $0.formUnion($1.checkpointRefs) }
        default:
            []
        }
    }
}

@MainActor
final class OpenRepositoryRegistry {
    static let shared = OpenRepositoryRegistry()

    private var counts: [String: Int] = [:]

    func register(_ repositoryURL: URL) {
        let key = WorktreeLabelStore.key(for: repositoryURL)
        counts[key, default: 0] += 1
    }

    func unregister(_ repositoryURL: URL) {
        let key = WorktreeLabelStore.key(for: repositoryURL)
        guard let count = counts[key] else { return }
        if count <= 1 {
            counts.removeValue(forKey: key)
        } else {
            counts[key] = count - 1
        }
    }

    func isOpen(_ repositoryURL: URL) -> Bool {
        counts[WorktreeLabelStore.key(for: repositoryURL), default: 0] > 0
    }
}

nonisolated struct GitUndoActor: Equatable, Hashable, Sendable {
    let sessionID: String
    let displayName: String
}

struct GitUndoEntry: Identifiable, Equatable {
    let id: UUID
    let repositoryURL: URL
    let label: String
    let actor: GitUndoActor?
    let undoOperation: GitUndoOperation
    let redoOperation: GitUndoOperation
    let confirmationMessage: String?
    /// Shown before a redo. Defaults to `confirmationMessage`.
    let redoConfirmationMessage: String?

    init(
        id: UUID = UUID(),
        repositoryURL: URL,
        label: String,
        actor: GitUndoActor? = nil,
        undoOperation: GitUndoOperation,
        redoOperation: GitUndoOperation,
        confirmationMessage: String? = nil,
        redoConfirmationMessage: String? = nil
    ) {
        self.id = id
        self.repositoryURL = repositoryURL
        self.label = label
        self.actor = actor
        self.undoOperation = undoOperation
        self.redoOperation = redoOperation
        self.confirmationMessage = confirmationMessage
        self.redoConfirmationMessage = redoConfirmationMessage ?? confirmationMessage
    }

    var displayLabel: String {
        if let actor, !actor.displayName.isEmpty {
            return "\(actor.displayName): \(label)"
        }
        return label
    }
}

enum GitUndoEntryFactory {
    static func stageFiles(repositoryURL: URL, paths: [String]) -> GitUndoEntry {
        let normalizedPaths = normalized(paths)
        return GitUndoEntry(
            repositoryURL: repositoryURL,
            label: label(verb: "Stage", paths: normalizedPaths),
            undoOperation: .unstageFiles(paths: normalizedPaths),
            redoOperation: .stageFiles(paths: normalizedPaths)
        )
    }

    static func unstageFiles(repositoryURL: URL, paths: [String]) -> GitUndoEntry {
        let normalizedPaths = normalized(paths)
        return GitUndoEntry(
            repositoryURL: repositoryURL,
            label: label(verb: "Unstage", paths: normalizedPaths),
            undoOperation: .stageFiles(paths: normalizedPaths),
            redoOperation: .unstageFiles(paths: normalizedPaths)
        )
    }

    static func applyPatch(
        repositoryURL: URL,
        label: String,
        patch: String,
        cached: Bool,
        reverse: Bool
    ) -> GitUndoEntry {
        GitUndoEntry(
            repositoryURL: repositoryURL,
            label: label,
            undoOperation: .applyPatch(patch: patch, cached: cached, reverse: !reverse),
            redoOperation: .applyPatch(patch: patch, cached: cached, reverse: reverse)
        )
    }

    static func commit(
        repositoryURL: URL,
        oldHead: String,
        newHead: String,
        message: String,
        noVerify: Bool,
        signOff: Bool,
        actor: GitUndoActor? = nil
    ) -> GitUndoEntry {
        GitUndoEntry(
            repositoryURL: repositoryURL,
            label: "Commit",
            actor: actor,
            undoOperation: .resetHead(target: oldHead, mode: .soft, expectedHead: newHead),
            redoOperation: .commit(message: message, noVerify: noVerify, signOff: signOff)
        )
    }

    static func restoreCheckpoint(
        repositoryURL: URL,
        result: WorkingTreeCheckpointRestoreResult,
        actor: GitUndoActor? = nil
    ) -> GitUndoEntry {
        let entryLabel: String
        switch result.scope {
        case .all:
            entryLabel = "Restore Checkpoint"
        case .paths(let paths):
            entryLabel = paths.count == 1
                ? "Restore \((paths[0] as NSString).lastPathComponent) from Checkpoint"
                : "Restore \(paths.count) files from Checkpoint"
        }
        return GitUndoEntry(
            repositoryURL: repositoryURL,
            label: entryLabel,
            actor: actor,
            // Undo expects the files to still match what the restore wrote; redo expects them to
            // match the state the undo brought back.
            undoOperation: .restoreCheckpoint(
                targetRef: result.beforeRestoreCheckpoint.ref,
                scope: result.scope,
                restoreIndex: result.restoredIndex,
                expectedWorktreeTree: result.targetCheckpoint.worktreeTreeHash
            ),
            redoOperation: .restoreCheckpoint(
                targetRef: result.targetCheckpoint.ref,
                scope: result.scope,
                restoreIndex: result.restoredIndex,
                expectedWorktreeTree: result.beforeRestoreCheckpoint.worktreeTreeHash
            )
        )
    }

    /// Undo for a merge, rebase, squash or cherry-pick landed from the Worktree Dashboard. Both
    /// directions check the worktree's HEAD and working tree first, and move HEAD between the two
    /// recorded commits, so redo reproduces exactly what the action produced.
    static func worktreeLand(_ success: WorktreeLandSuccess, actor: GitUndoActor? = nil) -> GitUndoEntry {
        GitUndoEntry(
            repositoryURL: success.worktree,
            label: success.label,
            actor: actor,
            undoOperation: .sequence([
                .requireCleanWorkingTree,
                .requireHead(success.newHead),
                .resetHead(target: success.oldHead, mode: .hard, expectedHead: success.newHead)
            ]),
            redoOperation: .sequence([
                .requireCleanWorkingTree,
                .requireHead(success.oldHead),
                .resetHead(target: success.newHead, mode: .hard, expectedHead: success.oldHead)
            ])
        )
    }

    static func worktreeDiscard(_ success: WorktreeDiscardSuccess, actor: GitUndoActor? = nil) -> GitUndoEntry {
        let name = success.label ?? success.branch ?? success.path.lastPathComponent
        return GitUndoEntry(
            repositoryURL: success.mainWorktree,
            label: "Discard worktree \(name)",
            actor: actor,
            undoOperation: .restoreDiscardedWorktree(
                path: success.path,
                branch: success.branch,
                base: success.base,
                tip: success.tip,
                snapshot: success.snapshot,
                label: success.label,
                ref: success.ref
            ),
            redoOperation: .discardWorktree(
                path: success.path,
                branch: success.branch,
                tip: success.tip,
                snapshot: success.snapshot,
                ref: success.ref
            )
        )
    }

    private static func normalized(_ paths: [String]) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        for path in paths where !path.isEmpty {
            if seen.insert(path).inserted {
                result.append(path)
            }
        }
        return result
    }

    private static func label(verb: String, paths: [String]) -> String {
        if paths.count == 1, let path = paths.first {
            return "\(verb) \((path as NSString).lastPathComponent)"
        }
        return "\(verb) \(paths.count) files"
    }
}

@MainActor
final class GitUndoManager: ObservableObject {
    nonisolated static let defaultStackLimit = 50
    @Published private(set) var undoStack: [GitUndoEntry] = []
    @Published private(set) var redoStack: [GitUndoEntry] = []
    private let stackLimit: Int
    private let discardEntry: (GitUndoEntry, Set<UUID>) -> Void

    init(
        stackLimit: Int = GitUndoManager.defaultStackLimit,
        discardEntry: ((GitUndoEntry, Set<UUID>) -> Void)? = nil
    ) {
        precondition(stackLimit > 0)
        self.stackLimit = stackLimit
        self.discardEntry = discardEntry ?? Self.deleteFileSnapshots
    }

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    var canRedo: Bool {
        !redoStack.isEmpty
    }

    var undoTitle: String {
        guard let entry = undoStack.last else { return "Undo Git Action" }
        return "Undo \(entry.displayLabel)"
    }

    var redoTitle: String {
        guard let entry = redoStack.last else { return "Redo Git Action" }
        return "Redo \(entry.displayLabel)"
    }

    func register(_ entry: GitUndoEntry) {
        let discardedRedo = redoStack
        let checkpointRefs = entry.undoOperation.checkpointRefs.union(entry.redoOperation.checkpointRefs)
        GitUndoCheckpointRegistry.shared.register(checkpointRefs, for: entry.repositoryURL)
        undoStack.append(entry)
        redoStack.removeAll()
        trimUndoStack()
        discard(discardedRedo)
    }

    func popForUndo() -> GitUndoEntry? {
        undoStack.popLast()
    }

    func completeUndo(_ entry: GitUndoEntry) {
        redoStack.append(entry)
    }

    func restoreUndo(_ entry: GitUndoEntry) {
        undoStack.append(entry)
    }

    func popForRedo() -> GitUndoEntry? {
        redoStack.popLast()
    }

    func completeRedo(_ entry: GitUndoEntry) {
        undoStack.append(entry)
        trimUndoStack()
    }

    func restoreRedo(_ entry: GitUndoEntry) {
        redoStack.append(entry)
    }

    func removeAll() {
        let discarded = undoStack + redoStack
        undoStack.removeAll()
        redoStack.removeAll()
        discard(discarded)
    }

    private func trimUndoStack() {
        guard undoStack.count > stackLimit else { return }
        let discarded = Array(undoStack.prefix(undoStack.count - stackLimit))
        undoStack.removeFirst(discarded.count)
        discard(discarded)
    }

    private func discard(_ entries: [GitUndoEntry]) {
        let retainedSnapshotIDs = (undoStack + redoStack).reduce(into: Set<UUID>()) {
            $0.formUnion($1.undoOperation.fileSnapshotIDs)
            $0.formUnion($1.redoOperation.fileSnapshotIDs)
        }
        for entry in entries {
            let snapshotIDs = entry.undoOperation.fileSnapshotIDs
                .union(entry.redoOperation.fileSnapshotIDs)
            discardEntry(entry, snapshotIDs.subtracting(retainedSnapshotIDs))
            let checkpointRefs = entry.undoOperation.checkpointRefs
                .union(entry.redoOperation.checkpointRefs)
            GitUndoCheckpointRegistry.shared.unregister(checkpointRefs, for: entry.repositoryURL)
        }
    }

    private static func deleteFileSnapshots(in entry: GitUndoEntry, snapshotIDs: Set<UUID>) {
        let store = GitFileUndoSnapshotStore()
        for id in snapshotIDs {
            try? store.delete(snapshotID: id, in: entry.repositoryURL)
        }
    }
}
