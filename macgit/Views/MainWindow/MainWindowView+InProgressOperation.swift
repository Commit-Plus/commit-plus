// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// A banner shown in the repository window's banner stack.
enum RepositoryBanner: Identifiable {
    case inProgressOperation(GitInProgressOperation)
    case agentRestore(AgentRestoreNotice)
    case appNotification(AppNotification)

    var id: String {
        switch self {
        case .inProgressOperation: "inProgressOperation"
        case .agentRestore(let notice): "agentRestore|\(notice.id.uuidString)"
        case .appNotification(let notification): "appNotification|\(notification.id)"
        }
    }
}

extension MainWindowView {
    /// Blocking repository state first, then agent notices, then announcements.
    var repositoryBanners: [RepositoryBanner] {
        var banners: [RepositoryBanner] = []
        if let operation = syncState.inProgressOperation {
            banners.append(.inProgressOperation(operation))
        }
        if let notice = agentRestoreNotice {
            banners.append(.agentRestore(notice))
        }
        banners += appNotificationController.bannerNotifications(for: repositoryURL).map(RepositoryBanner.appNotification)
        return banners
    }

    @ViewBuilder
    func repositoryBannerView(_ banner: RepositoryBanner) -> some View {
        switch banner {
        case .inProgressOperation(let operation):
            InProgressOperationBanner(
                operation: operation,
                isEmpty: syncState.commitBadgeCount == 0,
                onContinue: { Task { await continueInProgressOperation(operation) } },
                onSkip: { Task { await skipInProgressOperation(operation) } },
                onAbort: { Task { await abortInProgressOperation(operation) } }
            )
        case .agentRestore(let notice):
            AgentRestoreBanner(
                notice: notice,
                canUndo: undoManager.canUndo,
                onUndo: {
                    agentRestoreNotice = nil
                    handleGitUndoMenuAction(.undo)
                },
                onDismiss: {
                    agentRestoreNotice = nil
                }
            )
        case .appNotification(let notification):
            BranchCleanupBanner(
                branchCount: notification.branchNames.count,
                onDelete: { appNotificationController.activate(notification) },
                onClose: { appNotificationController.dismiss(notification) }
            )
        }
    }

    func continueInProgressOperation(_ operation: GitInProgressOperation) async {
        if case .merge = operation {
            guard await authorizeProtectedBranchCommit() else { return }
        }
        await runInProgressOperationCommand {
            switch operation {
            case .merge:
                try await GitStatusService.shared.continueMerge(in: repositoryURL)
            case .cherryPick:
                try await GitStatusService.shared.continueCherryPick(in: repositoryURL)
            case .revert:
                try await GitStatusService.shared.continueRevert(in: repositoryURL)
            case .rebase:
                try await GitStatusService.shared.resumeHistoryRebase("--continue", in: repositoryURL)
            }
        }
    }

    func skipInProgressOperation(_ operation: GitInProgressOperation) async {
        guard operation.canSkip else { return }
        await runInProgressOperationCommand {
            switch operation {
            case .merge:
                return
            case .cherryPick:
                try await GitStatusService.shared.skipCherryPick(in: repositoryURL)
            case .revert:
                try await GitStatusService.shared.skipRevert(in: repositoryURL)
            case .rebase:
                try await GitStatusService.shared.resumeHistoryRebase("--skip", in: repositoryURL)
            }
        }
    }

    func abortInProgressOperation(_ operation: GitInProgressOperation) async {
        await runInProgressOperationCommand {
            switch operation {
            case .merge:
                try await GitStatusService.shared.abortMerge(in: repositoryURL)
            case .cherryPick:
                try await GitStatusService.shared.abortCherryPick(in: repositoryURL)
            case .revert:
                try await GitStatusService.shared.abortRevert(in: repositoryURL)
            case .rebase:
                try await GitStatusService.shared.resumeHistoryRebase("--abort", in: repositoryURL)
            }
        }
    }

    private func runInProgressOperationCommand(_ command: () async throws -> Void) async {
        do {
            try await command()
            await syncState.refresh(repositoryURL: repositoryURL)
            NotificationCenter.default.post(
                name: .repositoryDidChange,
                object: nil,
                userInfo: ["repositoryURL": repositoryURL]
            )
        } catch {
            await syncState.refresh(repositoryURL: repositoryURL)
            // Conflicts can be written by the failed command; let open views reload them.
            NotificationCenter.default.post(
                name: .repositoryDidChange,
                object: nil,
                userInfo: ["repositoryURL": repositoryURL]
            )
            syncState.errorMessage = error.localizedDescription
            syncState.showingError = true
        }
    }
}

private struct AgentRestoreBanner: View {
    let notice: AgentRestoreNotice
    let canUndo: Bool
    let onUndo: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.purple)
            Text("\(notice.agentName) restored checkpoint \"\(notice.checkpointTitle)\" (\(notice.restoredCount) file\(notice.restoredCount == 1 ? "" : "s")).")
                .font(.callout)
                .lineLimit(2)
            Spacer(minLength: 8)
            if canUndo {
                Button("Undo", action: onUndo)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            Button("Dismiss", systemImage: "xmark", action: onDismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.purple.opacity(0.08))
        .overlay(alignment: .bottom) {
            Divider()
        }
    }
}
