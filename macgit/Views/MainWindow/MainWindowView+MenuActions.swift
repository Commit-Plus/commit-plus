//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program. If not, see <https://www.gnu.org/licenses/>.
//

import SwiftUI

extension MainWindowView {
    var toolbarActionBinding: Binding<ToolbarAction> {
        Binding(
            get: { .commit },
            set: { newValue in
                handleToolbarAction(newValue)
            }
        )
    }

    func handleToolbarAction(_ action: ToolbarAction) {
        guard operationProgress.activeOperation == nil else { return }
        let syncing = syncState.isAnySyncing
        switch action {
        case .commit:
            if !syncing {
                showCommitSheetIfNoConflicts()
            }
        case .pull:
            if !syncing { showingPullSheet = true }
        case .push:
            if !syncing { showingPushSheet = true }
        case .fetch:
            if !syncing { showingFetchSheet = true }
        case .addSubmodule:
            showingAddSubmoduleSheet = true
        case .addLinkSubtree:
            showingAddLinkSubtreeSheet = true
        case .branch:
            presentBranchSheet(startPoint: nil)
        case .merge:
            if !syncing { showingMergeSheet = true }
        case .stash:
            if !syncing && syncState.stashableCount > 0 {
                showingStashSheet = true
            }
        case .tag:
            if !syncing { showingNewTagSheet = true }
        case .createPullRequest:
            prepareCreatePullRequest()
        case .refresh:
            Task {
                await syncState.refresh(repositoryURL: repositoryURL, force: true)
                NotificationCenter.default.post(
                    name: .repositoryLocalStateDidRefresh,
                    object: nil,
                    userInfo: ["repositoryURL": repositoryURL]
                )
            }
        case .remote:
            openRemoteURL()
        case .finder:
            showInFinder()
        case .editor:
            openRepositoryInExternalEditor()
        case .terminal:
            openTerminal()
        case .repositorySettings:
            presentRepositorySettingsWindow()
        case .search:
            showingSearchModal = true
        }
    }

    /// `report` receives the result message and whether it is an error, instead of the window's alert.
    /// The Worktree Dashboard passes it so results appear in its own window.
    func handleGitUndoMenuAction(_ action: GitUndoMenuAction, report: ((String, Bool) -> Void)? = nil) {
        guard operationProgress.activeOperation == nil else { return }
        guard !syncState.isAnySyncing else {
            announceUndoResult("Wait for the current Git operation to finish before undoing.", isError: false, report: report)
            return
        }
        guard pendingConfirmedUndo == nil else { return }

        beginGitUndoMenuAction(action, report: report)
    }

    private func announceUndoResult(_ message: String, isError: Bool, report: ((String, Bool) -> Void)?) {
        if let report {
            report(message, isError)
        } else if isError {
            syncState.showError(message)
        } else {
            syncState.showInfo(message)
        }
    }

    private func beginGitUndoMenuAction(_ action: GitUndoMenuAction, report: ((String, Bool) -> Void)?) {
        switch action {
        case .undo:
            guard let entry = undoManager.popForUndo() else {
                announceUndoResult("Nothing to undo.", isError: false, report: report)
                return
            }
            if entry.confirmationMessage?.isEmpty == false {
                pendingConfirmedUndo = (entry, action)
                return
            }
            runUndoEntry(entry, menuAction: .undo, report: report)
        case .redo:
            guard let entry = undoManager.popForRedo() else {
                announceUndoResult("Nothing to redo.", isError: false, report: report)
                return
            }
            if entry.confirmationMessage?.isEmpty == false {
                pendingConfirmedUndo = (entry, action)
                return
            }
            runUndoEntry(entry, menuAction: .redo, report: report)
        }
    }

    /// Remote-only entries run in the background lane. Other entries can touch remote refs too,
    /// so they wait behind the overlay for queued background work.
    func runUndoEntry(_ entry: GitUndoEntry, menuAction: GitUndoMenuAction, report: ((String, Bool) -> Void)? = nil) {
        let operation = menuAction == .redo ? entry.redoOperation : entry.undoOperation
        guard operationProgress.hasPendingBackgroundWork,
              !GitUndoExecutor.canRunInBackground(operation) else {
            Task {
                await executeUndoEntry(entry, menuAction: menuAction, report: report)
            }
            return
        }
        runRepositoryOperation(menuAction == .redo ? "Redoing Git action..." : "Undoing Git action...") {
            await executeUndoEntry(entry, menuAction: menuAction, report: report)
        }
    }

    func executeUndoEntry(
        _ entry: GitUndoEntry,
        menuAction: GitUndoMenuAction,
        report: ((String, Bool) -> Void)? = nil
    ) async {
        let operation = menuAction == .redo ? entry.redoOperation : entry.undoOperation
        let restoreEntry = {
            switch menuAction {
            case .undo: undoManager.restoreUndo(entry)
            case .redo: undoManager.restoreRedo(entry)
            }
        }

        let remotes = GitUndoExecutor.remoteNames(in: operation)
        var resolver: GitProviderCredentialResolver?
        if !remotes.isEmpty {
            guard let remoteResolver = await credentialResolverForRemoteOperation(remotes: remotes) else {
                restoreEntry()
                return
            }
            resolver = remoteResolver
        }

        if GitUndoExecutor.canRunInBackground(operation) {
            let verb = menuAction == .redo ? "Redoing" : "Undoing"
            operationProgress.runInBackground(title: "\(verb) \(entry.label)") {
                do {
                    try await performUndoOperation(operation, of: entry, credentialResolver: resolver)
                    await MainActor.run {
                        switch menuAction {
                        case .undo: undoManager.completeUndo(entry)
                        case .redo: undoManager.completeRedo(entry)
                        }
                    }
                    return .succeeded
                } catch {
                    await MainActor.run { restoreEntry() }
                    return .failed(error.localizedDescription)
                }
            }
            return
        }

        guard await waitForBackgroundRemoteActivity() else {
            restoreEntry()
            return
        }
        do {
            try await performUndoOperation(operation, of: entry, credentialResolver: resolver)
            await MainActor.run {
                switch menuAction {
                case .undo:
                    undoManager.completeUndo(entry)
                    announceUndoResult("Undid \(entry.label).", isError: false, report: report)
                case .redo:
                    undoManager.completeRedo(entry)
                    announceUndoResult("Redid \(entry.label).", isError: false, report: report)
                }
            }
        } catch {
            await MainActor.run {
                restoreEntry()
                announceUndoResult(error.localizedDescription, isError: true, report: report)
            }
        }
    }

    private func performUndoOperation(
        _ operation: GitUndoOperation,
        of entry: GitUndoEntry,
        credentialResolver: GitProviderCredentialResolver?
    ) async throws {
        try await undoExecutor.execute(operation, in: entry.repositoryURL, credentialResolver: credentialResolver)
        // Undo/redo executes Git commands directly, bypassing the branch
        // service methods that normally invalidate sidebar list caches.
        await GitStatusService.shared.invalidateBranchListCache(in: entry.repositoryURL)
        await syncState.refresh(repositoryURL: repositoryURL, force: true)
        await MainActor.run {
            // Dashboard entries can target another worktree of this repository.
            if WorktreeLabelStore.key(for: entry.repositoryURL) != WorktreeLabelStore.key(for: repositoryURL) {
                NotificationCenter.default.post(
                    name: .repositoryDidChange,
                    object: nil,
                    userInfo: ["repositoryURL": entry.repositoryURL]
                )
            }
            NotificationCenter.default.post(
                name: .repositoryDidChange,
                object: nil,
                userInfo: ["repositoryURL": repositoryURL]
            )
            NotificationCenter.default.post(
                name: .repositoryLocalStateDidRefresh,
                object: nil,
                userInfo: ["repositoryURL": repositoryURL]
            )
        }
    }
}
