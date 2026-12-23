// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Combine
import SwiftUI
import FirebaseCore

extension MainWindowView {
    func commitRulePreferenceChanged() {
        let settings = repoSettings
        // Mark the edit pending for the account even while sync is off, so it wins over the
        // cloud value once sync is turned back on.
        let uid = accountController.account?.uid
        Task {
            do {
                try await repoSettingsStore.update(for: repositoryURL.path, settings: settings, pendingCommitRuleUID: uid)
                await reconcileCommitRulePreference()
            } catch { syncState.showError(error.localizedDescription) }
        }
    }

    func reconcileCommitRulePreference() async {
        let uid = accountController.cloudSyncUID
        commitRuleSyncController.setSession(uid: uid, repositoryURL: repositoryURL)
        guard didPerformInitialLoad, uid != nil, FirebaseApp.app() != nil else { return }
        let warning = await commitRuleSyncController.reconcile(
            repositoryURL: repositoryURL,
            uid: uid,
            cloud: FirestoreRepositoryCommitRuleStore(),
            isCloudSyncAllowed: accountController.isCloudSyncAllowed
        ) { value in
            guard accountController.cloudSyncUID == uid else { return }
            repoSettings.skipProtectedBranchCommitWarnings = value
        }
        if let warning, accountController.cloudSyncUID == uid {
            syncState.showInfo(warning)
        }
    }

    func authorizeProtectedBranchCommit() async -> Bool {
        await protectedBranchCommitController.authorize(
            repositoryURL: repositoryURL,
            settings: repoSettingsStore.settings(for: repositoryURL.path, currentBranch: nil, remotes: []),
            credentials: providerCredentialResolver,
            syncState: syncState,
            undoManager: undoManager
        )
    }

    /// For commits made in another window, such as Review Changes: the warning sheet belongs to the
    /// repository window, so that window comes forward only when there is something to ask.
    func authorizeProtectedBranchCommit(in url: URL, presentingIn window: NSWindow?) async -> Bool {
        let origin = NSApp.keyWindow
        var asked = false
        let observation = protectedBranchCommitController.$warning.sink { warning in
            guard warning != nil else { return }
            asked = true
            window?.makeKeyAndOrderFront(nil)
        }
        defer { observation.cancel() }
        let allowed = await protectedBranchCommitController.authorize(
            repositoryURL: url,
            settings: repoSettingsStore.settings(for: url.path, currentBranch: nil, remotes: []),
            credentials: providerCredentialResolver,
            syncState: syncState,
            undoManager: undoManager
        )
        if asked { origin?.makeKeyAndOrderFront(nil) }
        return allowed
    }

    var protectedBranchWarningOutsideCommit: Binding<ProtectedBranchCommitController.Warning?> {
        Binding(
            get: { showingCommitSheet ? nil : protectedBranchCommitController.warning },
            set: { protectedBranchCommitController.warning = $0 }
        )
    }
}
