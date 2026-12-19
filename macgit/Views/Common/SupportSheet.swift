// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// A sheet the Help menu and sidebar open on a repository or Welcome window.
enum HelpSheet: Identifiable {
    case support
    case codeRemote
    case whatsNew(ReleaseNotesPresentation)

    var id: String {
        switch self {
        case .support: "support"
        case .codeRemote: "codeRemote"
        case .whatsNew(let presentation): "whatsNew-\(presentation.version)"
        }
    }
}

@MainActor
enum HelpSheetPresentation {
    /// Set when no window can host the sheet yet; the next one to appear shows it.
    static var pending: HelpSheet?

    /// Returns false when there is no repository or Welcome window on screen.
    @discardableResult
    static func show(_ sheet: HelpSheet) -> Bool {
        let host = NSApp.orderedWindows.first { window in
            window.tabbingIdentifier == "com.commitplus.macgit.repository"
                || window.tabbingIdentifier == "com.commitplus.macgit.welcome"
        }
        guard let host else { return false }
        host.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: .showHelpSheet, object: host, userInfo: ["sheet": sheet])
        return true
    }
}

extension Notification.Name {
    static let showHelpSheet = Notification.Name("macgit.showHelpSheet")
}

struct HelpSheetModifier: ViewModifier {
    let windowContext: RepositoryWindowContext
    @ObservedObject var accountController: AccountSessionController

    @State private var sheet: HelpSheet?

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .showHelpSheet)) { notification in
                guard notification.object as? NSWindow === windowContext.window else { return }
                sheet = notification.userInfo?["sheet"] as? HelpSheet
            }
            .onAppear {
                guard let pending = HelpSheetPresentation.pending else { return }
                HelpSheetPresentation.pending = nil
                sheet = pending
            }
            .replacingSheet(item: $sheet) { sheet in
                switch sheet {
                case .support:
                    SupportSheet(accountController: accountController)
                case .codeRemote:
                    CodeRemoteSheet()
                case .whatsNew(let presentation):
                    ReleaseNotesSheet(presentation: presentation)
                }
            }
    }
}

/// Help menu entries that need a window or a download before they can show.
struct HelpSheetCommandButtons: View {
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL

    var body: some View {
        Button("Support Commit+…") { present(.support) }

        Button("Give Us a Star") {
            if let url = try? CommitPlusWebConfiguration.repositoryURL() { openURL(url) }
        }

        Divider()

        Button("What's New") {
            Task {
                if let notes = await ReleaseNotesPresentationStore.shared.loadPresentation() {
                    present(.whatsNew(notes))
                } else if let url = try? CommitPlusWebConfiguration.repositoryURL() {
                    // Offline or an unreleased build: the releases page still has the notes.
                    openURL(url.appending(path: "releases"))
                }
            }
        }
    }

    private func present(_ sheet: HelpSheet) {
        if !HelpSheetPresentation.show(sheet) {
            HelpSheetPresentation.pending = sheet
            openWindow(id: "welcome")
        }
    }
}

struct SupportSheet: View {
    @ObservedObject var accountController: AccountSessionController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showingKeyEntry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Support Commit+")
                    .font(.title2)
                    .bold()
                Text("Commit+ is open source. Here is how you can help it keep going.")
                    .foregroundStyle(.secondary)
            }

            SupportOptionRow(
                title: "Commit+ Pro",
                detail: hasSubscription
                    ? "You are on Pro. Thank you for your support!"
                    : "A subscription with every Pro feature and Commit+ Cloud sync.",
                systemImage: "crown.fill",
                tint: .orange
            ) {
                if !hasSubscription {
                    Button("Get Pro…", action: getPro)
                        .disabled(accountController.isOpeningAccountOnWeb)
                }
            }

            if let license = accountController.licenseController {
                SupportLicenseRow(license: license) { showingKeyEntry = true }
                    .replacingSheet(isPresented: $showingKeyEntry) {
                        LicenseKeyEntrySheet(controller: license)
                    }
            }

            SupportOptionRow(
                title: "Give a star",
                detail: "Free, and it helps other people find Commit+.",
                systemImage: "star.fill",
                tint: .yellow
            ) {
                Button("Star on GitHub") {
                    if let url = try? CommitPlusWebConfiguration.repositoryURL() { openURL(url) }
                }
            }

            HStack {
                Spacer()
                Button("Close", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private var hasSubscription: Bool {
        accountController.account != nil && accountController.entitlement.hasProAccess
    }

    private func getPro() {
        if accountController.account != nil {
            // Keeps the signed-in session on the pricing page.
            Task { await accountController.openPricingOnWeb() }
        } else if let url = try? CommitPlusWebConfiguration.baseURL().appending(path: "pricing") {
            openURL(url)
        }
    }
}

private struct SupportLicenseRow: View {
    @ObservedObject var license: LicenseController
    let onEnterKey: () -> Void

    @Environment(\.openURL) private var openURL

    var body: some View {
        let isActive = license.state.grantsProAccess
        SupportOptionRow(
            title: "Pro Lifetime license",
            detail: isActive
                ? "Your license is active on this Mac. Thank you for your support!"
                : "$59 once. \(LifetimeLicenseCopy.terms) \(LifetimeLicenseCopy.exclusions)",
            systemImage: "key.fill",
            tint: .indigo
        ) {
            if !isActive {
                VStack(alignment: .trailing, spacing: 6) {
                    Button("Buy License…") {
                        if let url = LifetimeLicenseCopy.purchaseURL() { openURL(url) }
                    }
                    Button("Enter License Key…", action: onEnterKey)
                        .buttonStyle(.link)
                        .font(.callout)
                }
            }
        }
    }
}

private struct SupportOptionRow<Actions: View>: View {
    let title: String
    let detail: String
    let systemImage: String
    let tint: Color
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(14)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 12))
    }
}

/// "Support Commit+" with a red heart, for the sidebar footer and the Welcome screen.
struct SupportCommitPlusLabel: View {
    var body: some View {
        Label {
            Text("Support Commit+")
                .fontWeight(.semibold)
                .foregroundStyle(.primary)
        } icon: {
            Image(systemName: "heart.fill")
                .foregroundStyle(.red)
        }
    }
}
