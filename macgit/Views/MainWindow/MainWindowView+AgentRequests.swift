// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension MainWindowView {
    func registerForAgentRequests() {
        unregisterForAgentRequests()
        let repoURL = repositoryURL
        let token = AgentRequestCoordinator.shared.register(repositoryURL: repoURL) { [
            undoManager,
            undoExecutor,
            syncState,
            repoSettingsStore,
            protectedBranchCommitController,
            providerCredentialResolver,
            operationProgress
        ] request in
            let handler = AgentWindowMutationHandler(
                repositoryURL: repoURL,
                undoManager: undoManager,
                undoExecutor: undoExecutor,
                syncState: syncState,
                checkpointControllerProvider: {
                    if let existing = checkpointController {
                        return existing
                    }
                    let controller = RepositoryCheckpointControllerRegistry.shared.retainController(for: repoURL)
                    checkpointController = controller
                    windowContext.checkpointController = controller
                    return controller
                },
                checkProtectedBranch: {
                    await protectedBranchCommitController.checkNonInteractive(
                        repositoryURL: repoURL,
                        settings: repoSettingsStore.settings(for: repoURL.path, currentBranch: nil, remotes: []),
                        credentials: providerCredentialResolver
                    )
                },
                isBusy: {
                    operationProgress.activeOperation != nil || syncState.isAnySyncing
                },
                onRestoredCheckpoint: { notice in
                    agentRestoreNotice = notice
                }
            )
            return await handler.handle(request)
        }
        agentRequestRegistrationToken = token
    }

    func unregisterForAgentRequests() {
        guard let token = agentRequestRegistrationToken else { return }
        agentRequestRegistrationToken = nil
        AgentRequestCoordinator.shared.unregister(repositoryURL: repositoryURL, token: token)
    }
}
