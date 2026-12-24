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

import SwiftUI

extension MainWindowView {
    var gitFlowCommandState: GitFlowCommandState {
        GitFlowCommandState(
            isEnabled: gitFlowConfiguration.isEnabled,
            topicTypes: gitFlowConfiguration.topicTypes,
            currentTopicID: GitFlowPlanner().topicType(
                for: gitFlowCurrentBranch,
                configuration: gitFlowConfiguration
            )?.id,
            operationInProgress: operationProgress.activeOperation != nil,
            hasPendingFinish: gitFlowFinishCheckpoint != nil,
            hasInvalidRecoveryState: gitFlowRecoveryIssue != nil
        )
    }

    @MainActor
    func authorizeGitFlowAccess(
        forceRefresh: Bool = false,
        presentNotice: Bool = true
    ) async -> Bool {
        guard let decision = await gitFlowAccessDecision(forceRefresh: forceRefresh) else { return false }
        if case .denied(let denial) = decision, presentNotice {
            if denial == .requiresPro {
                presentGitFlowUpgrade()
            } else {
                featureAccessNotice = FeatureAccessNotice(feature: .gitFlow, denial: denial)
            }
        }
        return decision.isAllowed
    }

    /// Like `authorizeGitFlowAccess`, but throws non-upgrade denials so a presenting sheet can show them;
    /// a window alert would be hidden behind the sheet. The upgrade sheet replaces the presenting sheet.
    @MainActor
    func authorizeGitFlowAccessFromSheet(forceRefresh: Bool = false) async throws -> Bool {
        guard let decision = await gitFlowAccessDecision(forceRefresh: forceRefresh) else { return false }
        switch decision {
        case .allowed:
            return true
        case .denied(.requiresPro):
            presentGitFlowUpgrade()
            return false
        case .denied(let denial):
            throw FeatureAccessNotice(feature: .gitFlow, denial: denial)
        }
    }

    /// Returns nil when the task was cancelled while the decision was resolved.
    @MainActor
    private func gitFlowAccessDecision(forceRefresh: Bool) async -> FeatureAccessDecision? {
        let decision = await repositoryVisibilityController.accessDecision(
            for: .gitFlow,
            repositoryURL: repositoryURL,
            accounts: providerAccountController.accounts,
            entitlement: accountController.featureEntitlement,
            policy: featureAccessController.policy,
            forceRefresh: forceRefresh
        )
        return Task.isCancelled ? nil : decision
    }

    @MainActor
    private func presentGitFlowUpgrade() {
        proUpgradeErrorMessage = nil
        proUpgradePresentation = ProUpgradePresentation(feature: .gitFlow)
    }

    func handleGitFlowMenuAction(_ action: GitFlowMenuAction) {
        guard operationProgress.activeOperation == nil else { return }
        switch action {
        case .start(let id):
            requestStartGitFlow(id)
        case .finish(let id):
            requestFinishGitFlow(id)
        case .resumeFinish:
            resumeGitFlowFinish()
        case .abortFinish:
            abortGitFlowFinish()
        case .configure:
            requestPresentGitFlowSettings()
        case .disable:
            disableGitFlow()
        }
    }

    func requestPresentGitFlowSettings() {
        initiallySelectGitFlowSettings = true
        presentRepositorySettingsWindow()
    }

    func requestStartGitFlow(_ id: GitFlowTopicID) {
        presentGitFlowStart(id)
    }

    func presentGitFlowStart(_ id: GitFlowTopicID, initialTopicName: String? = nil) {
        guard gitFlowConfiguration.isEnabled else {
            requestPresentGitFlowSettings()
            return
        }
        // The workflow can change after a menu was built, for example when a synced copy arrives.
        guard let topic = gitFlowConfiguration.topicType(id) else {
            syncState.showError(GitFlowPlannerError.unknownTopicType.localizedDescription)
            return
        }
        pendingGitFlowStart = GitFlowStartPresentation(topic: topic, initialTopicName: initialTopicName)
    }

    /// Returns false when the upgrade sheet takes over; Git failures and other access denials
    /// are thrown so the start sheet can show them.
    func startGitFlow(_ plan: GitFlowStartPlan, openAfterCreate: Bool) async throws -> Bool {
        guard try await authorizeGitFlowAccessFromSheet() else {
            return false
        }
        do {
            let result = try await GitFlowService().start(plan, in: repositoryURL)
            await MainActor.run {
                switch result.placement {
                case .currentWorkingCopy(let previousRef):
                    undoManager.register(
                        GitUndoEntry(
                            repositoryURL: repositoryURL,
                            label: "Start \(plan.topicName) \(plan.branchName)",
                            undoOperation: .sequence([
                                .checkoutRef(ref: previousRef),
                                .deleteLocalBranch(
                                    name: result.plan.branchName,
                                    force: true,
                                    expectedTip: result.createdTip
                                )
                            ]),
                            redoOperation: .createLocalBranch(
                                name: result.plan.branchName,
                                startPoint: result.createdTip,
                                checkout: true
                            )
                        )
                    )
                    selectedItem = .branch(result.plan.branchName)
                    gitFlowCurrentBranch = result.plan.branchName

                case .newWorktree(let path, let label):
                    undoManager.register(
                        GitUndoEntry(
                            repositoryURL: repositoryURL,
                            label: "Start \(plan.topicName) \(plan.branchName) in worktree",
                            undoOperation: .removeGitFlowWorktree(
                                path: path,
                                branch: plan.branchName,
                                expectedTip: result.createdTip
                            ),
                            redoOperation: .recreateGitFlowWorktree(
                                path: path,
                                branch: plan.branchName,
                                baseTip: result.baseTip,
                                label: label
                            ),
                            confirmationMessage: "Undo will remove the linked worktree folder and its local branch. Continue?",
                            redoConfirmationMessage: "Redo will create the worktree folder and its local branch again. Continue?"
                        )
                    )
                    if openAfterCreate {
                        openWorktreeInNewWindow(at: path)
                    }
                }
            }
            await GitStatusService.shared.invalidateBranchListCache(in: repositoryURL)
            await syncState.refresh(repositoryURL: repositoryURL)
            NotificationCenter.default.post(
                name: .repositoryDidChange,
                object: nil,
                userInfo: ["repositoryURL": repositoryURL]
            )
            return true
        } catch {
            await refreshAfterGitFlowMutation()
            throw error
        }
    }

    func requestFinishGitFlow(_ id: GitFlowTopicID) {
        guard let topic = gitFlowConfiguration.topicType(id) else {
            syncState.showError(GitFlowPlannerError.unknownTopicType.localizedDescription)
            return
        }
        pendingGitFlowFinishPlan = RepositorySheetRequest(input: topic)
    }

    func loadGitFlowFinishPlan(_ id: GitFlowTopicID) async throws -> GitFlowFinishPlan {
        let currentBranch = await GitStatusService.shared.currentBranch(in: repositoryURL) ?? ""
        let worktrees = await GitStatusService.shared.worktrees(in: repositoryURL)
        try Task.checkCancellation()
        let localWorktree = worktrees.dropFirst().first {
            $0.path.standardizedFileURL == repositoryURL.standardizedFileURL && $0.branch == currentBranch
        }
        return try GitFlowPlanner().finishPlan(
            topicID: id, currentBranch: currentBranch, configuration: gitFlowConfiguration,
            worktreePath: localWorktree?.path
        )
    }

    /// Returns whether the Finish sheet is done. That includes a finish that stopped on a conflict:
    /// it continues in File Status and the workflow recovery card, not in the sheet.
    func finishGitFlow(_ plan: GitFlowFinishPlan) async -> Bool {
        guard await authorizeGitFlowAccess(presentNotice: true) else {
            return false
        }
        do {
            let result = try await GitFlowService().finish(plan, in: repositoryURL)
            if await cleanUpFinishedGitFlowWorktree(result) { return true }
            await registerCompletedGitFlowFinish(result)
            await refreshAfterGitFlowMutation()
            return true
        } catch {
            let mergeInProgress = await GitStatusService.shared.isMergeInProgress(in: repositoryURL)
            let rebaseInProgress = await GitStatusService.shared.isRebaseInProgress(in: repositoryURL)
            let checkpoint = await GitFlowRecoveryStore().checkpoint(in: repositoryURL)
            await MainActor.run {
                gitFlowFinishCheckpoint = checkpoint
                // Git has no state for a squash in progress; the checkpoint is the only record of it.
                if mergeInProgress || rebaseInProgress || checkpoint?.step == .squash {
                    selectedItem = .item(.fileStatus)
                }
                syncState.showError(error.localizedDescription)
            }
            await refreshAfterGitFlowMutation()
            return checkpoint != nil
        }
    }

    func resumeGitFlowFinish() {
        runRepositoryOperation("Resuming finish…") {
            do {
                let result = try await GitFlowService().resumeFinish(in: repositoryURL)
                if await cleanUpFinishedGitFlowWorktree(result) { return }
                await registerCompletedGitFlowFinish(result)
                await refreshAfterGitFlowMutation()
            } catch {
                let checkpoint = await GitFlowRecoveryStore().checkpoint(in: repositoryURL)
                await MainActor.run {
                    gitFlowFinishCheckpoint = checkpoint
                    selectedItem = .item(.fileStatus)
                    syncState.showError(error.localizedDescription)
                }
                await refreshAfterGitFlowMutation()
            }
        }
    }

    func abortGitFlowFinish() {
        runRepositoryOperation("Aborting finish…") {
            do {
                try await GitFlowService().abortFinish(in: repositoryURL)
                await MainActor.run {
                    gitFlowFinishCheckpoint = nil
                    syncState.showInfo("Finish aborted.")
                }
                await refreshAfterGitFlowMutation()
            } catch {
                await MainActor.run {
                    syncState.showError(error.localizedDescription)
                }
                await refreshAfterGitFlowMutation()
            }
        }
    }

    private func cleanUpFinishedGitFlowWorktree(_ result: GitFlowFinishResult) async -> Bool {
        let plan = result.plan
        guard plan.removeWorktree, let path = plan.worktreePath else { return false }
        let git = GitStatusService.shared
        let entries = await git.worktrees(in: repositoryURL)
        guard let main = entries.first,
              let entry = entries.dropFirst().first(where: { $0.path.standardizedFileURL == path.standardizedFileURL }),
              path.standardizedFileURL == repositoryURL.standardizedFileURL,
              !entry.isLocked, entry.dirtyCount == 0,
              entry.branch == result.targetResults.last?.branch,
              entry.head == result.targetResults.last?.tipAfterMerge else {
            await MainActor.run {
                syncState.showError("Finish succeeded. Local cleanup was skipped because the worktree is dirty, locked, or its state changed. The local branch was kept.")
            }
            return false
        }
        do {
            await MainActor.run {
                if !RepositoryWindowContext.focusRepository(at: main.path.resolvingSymlinksInPath().standardizedFileURL) {
                    openWorktreeInNewWindow(at: main.path)
                }
            }
            try await git.removeWorktree(at: path, force: false, in: main.path)
        } catch {
            await MainActor.run { syncState.showError("Finish succeeded, but local cleanup failed: \(error.localizedDescription). The local branch was kept.") }
            return false
        }
        var didDelete = false
        var warning: String?
        if plan.deleteSourceBranch {
            do {
                let sourceTip = try await GitBranchUndoSupport().tip(of: plan.sourceBranch, in: main.path)
                guard sourceTip == result.finalSourceTip else {
                    throw GitFlowFinishError.sourceRefMoved(plan.sourceBranch)
                }
                guard let target = result.targetResults.last else {
                    throw GitFlowFinishError.targetRefMoved(plan.firstTargetBranch)
                }
                try await git.deleteFinishedGitFlowBranch(
                    name: plan.sourceBranch, expectedTip: sourceTip,
                    targetBranch: target.branch, targetTip: target.tipAfterMerge,
                    wasSquashed: plan.strategy == .squash, in: main.path
                )
                didDelete = true
            } catch {
                warning = "Finish succeeded and the worktree was removed, but the local branch could not be deleted: \(error.localizedDescription)"
            }
        }
        let cleanedResult = GitFlowFinishResult(
            plan: plan, sourceTip: result.sourceTip, targetResults: result.targetResults,
            createdTagName: result.createdTagName, didDeleteSourceBranch: didDelete,
            deletionWarning: warning, rewrittenSourceTip: result.rewrittenSourceTip
        )
        await registerCompletedGitFlowFinish(cleanedResult, undoRepositoryURL: main.path)
        await git.invalidateBranchListCache(in: main.path)
        await RepositoryWindowContext.refreshRepository(at: main.path)
        await MainActor.run {
            NotificationCenter.default.post(
                name: .repositoryDidChange, object: nil,
                userInfo: ["repositoryURL": main.path]
            )
            if let warning { syncState.showError(warning) }
            windowContext.window?.close()
        }
        return true
    }

    @MainActor
    private func registerGitFlowUndo(_ entry: GitUndoEntry) {
        if entry.repositoryURL.standardizedFileURL == repositoryURL.standardizedFileURL {
            undoManager.register(entry)
        } else {
            RepositoryWindowContext.registerTransferredUndo(entry)
        }
    }

    private func registerCompletedGitFlowFinish(_ result: GitFlowFinishResult, undoRepositoryURL: URL? = nil) async {
        let repositoryURL = undoRepositoryURL ?? self.repositoryURL
        let plan = result.plan
        let targets = result.targetResults.map(\.branch).joined(separator: ", ")
        let confirmation = plan.strategy == .rebaseFastForward
            ? "Undo will restore \(plan.sourceBranch) before its rebase and move \(targets) back. Continue?"
            : "Undo will move \(targets) back to before the finish. Continue?"

        await MainActor.run {
            registerGitFlowUndo(
                GitUndoEntry(
                    repositoryURL: repositoryURL,
                    label: "Finish \(plan.topicName) \(plan.sourceBranch)",
                    undoOperation: result.undoOperation,
                    redoOperation: result.redoOperation,
                    confirmationMessage: confirmation,
                    redoConfirmationMessage: "Redo will finish \(plan.sourceBranch) into \(targets) again. Continue?"
                )
            )
            gitFlowFinishCheckpoint = nil
            let selectedBranch = result.targetResults.last?.branch ?? plan.firstTargetBranch
            gitFlowCurrentBranch = selectedBranch
            selectedItem = .branch(selectedBranch)
            if let warning = result.deletionWarning {
                syncState.showError(warning)
            }
        }
    }

    private func refreshAfterGitFlowMutation() async {
        let loadResult = await GitFlowRecoveryStore().loadResult(in: repositoryURL)
        let currentBranch = await GitStatusService.shared.currentBranch(in: repositoryURL) ?? ""
        await GitStatusService.shared.invalidateBranchListCache(in: repositoryURL)
        await syncState.refresh(repositoryURL: repositoryURL)
        await MainActor.run {
            gitFlowCurrentBranch = currentBranch
            switch loadResult {
            case .none:
                gitFlowFinishCheckpoint = nil
                gitFlowRecoveryIssue = nil
            case .value(let checkpoint):
                gitFlowFinishCheckpoint = checkpoint
                gitFlowRecoveryIssue = nil
            case .invalid(let issue):
                gitFlowFinishCheckpoint = nil
                gitFlowRecoveryIssue = issue
            }
        }
        NotificationCenter.default.post(
            name: .repositoryDidChange,
            object: nil,
            userInfo: ["repositoryURL": repositoryURL]
        )
    }

    func disableGitFlow() {
        var configuration = gitFlowConfiguration
        configuration.isEnabled = false
        gitFlowConfiguration = configuration
        Task {
            do {
                let syncWarning = try await gitFlowConfigurationSyncController.save(
                    configuration,
                    repositoryURL: repositoryURL,
                    uid: accountController.account?.uid
                )
                if let syncWarning {
                    await MainActor.run {
                        syncState.showError(syncWarning)
                    }
                }
            } catch {
                await MainActor.run {
                    syncState.showError(error.localizedDescription)
                }
            }
        }
    }
}
