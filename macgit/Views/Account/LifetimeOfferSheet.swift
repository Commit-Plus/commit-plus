// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

/// Presents the lifetime advertisement shortly after launch to users without Pro.
struct LifetimeOfferAtLaunchModifier: ViewModifier {
    @ObservedObject var accountController: AccountSessionController
    let isBlocked: Bool

    @AppStorage("hasAcceptedTermsOfService") private var hasAcceptedTerms = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.sheetPresentationCoordinator) private var sheetCoordinator
    @State private var showingOffer = false

    func body(content: Content) -> some View {
        content
            .replacingSheet(isPresented: $showingOffer) {
                if let license = accountController.licenseController {
                    LifetimeOfferSheet(license: license)
                }
            }
            .task(id: "\(hasAcceptedTerms)|\(scenePhase == .active)|\(accountController.isEntitlementResolved)") {
                // Let release notes, sign-in, and setup sheets claim the window first.
                try? await Task.sleep(for: .seconds(2))
                while ReleaseNotesPresentationStore.shared.isClaiming, !Task.isCancelled {
                    try? await Task.sleep(for: .milliseconds(200))
                }
                guard !Task.isCancelled else { return }
                presentIfDue()
            }
    }

    private func presentIfDue() {
        guard !FirebaseBootstrap.isRunningUnitTests,
              hasAcceptedTerms, scenePhase == .active,
              // Wait for the account's plan before using up the launch's one chance.
              !accountController.isLoading,
              accountController.account == nil || accountController.isEntitlementResolved
        else { return }
        let isEligible = !isBlocked && sheetCoordinator?.isPresenting != true
            && accountController.isEligibleForLifetimeOffer
        if LifetimeOfferSchedule.shared.takeChance(isEligible: isEligible) {
            showingOffer = true
        }
    }
}

extension AccountSessionController {
    /// Never shown to Pro users, nor before a signed-in account's plan is known.
    var isEligibleForLifetimeOffer: Bool {
        guard licenseController != nil, !hasLicenseAccess, !isLoading else { return false }
        // A plan that failed to load looks Free, so require one that was actually read.
        return account == nil || (entitlementLastUpdatedAt != nil && !entitlement.hasProAccess)
    }
}

struct LifetimeOfferSheet: View {
    @ObservedObject var license: LicenseController

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var showingKeyEntry = false

    private static let benefits = [
        "Private repositories, pull requests, and issues",
        "Git Flow and Git LFS on every repository",
        "Every AI provider, with your own key or account",
        "Up to 3 Macs, no account needed",
        "All future app updates",
    ]

    var body: some View {
        VStack(spacing: 20) {
            header
            benefitList
            actions
        }
        .padding(28)
        .frame(width: 440)
        .replacingSheet(isPresented: $showingKeyEntry) {
            LicenseKeyEntrySheet(controller: license)
        }
        .onChange(of: showingKeyEntry) { _, showing in
            if !showing, license.state.grantsProAccess { dismiss() }
        }
    }

    private var header: some View {
        VStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            Text("Commit+ Pro Lifetime")
                .font(.title2)
                .bold()
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("$59")
                    .font(.largeTitle)
                    .bold()
                Text("one-time, no subscription")
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var benefitList: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Self.benefits, id: \.self) { benefit in
                Label {
                    Text(benefit)
                } icon: {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.green)
                }
            }
            Text(LifetimeLicenseCopy.exclusions)
                .font(.callout)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var actions: some View {
        VStack(spacing: 12) {
            Button {
                if let url = LifetimeLicenseCopy.purchaseURL() { openURL(url) }
                dismiss()
            } label: {
                Text("Buy Lifetime…")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)

            HStack {
                Button("Enter License Key…") { showingKeyEntry = true }
                Spacer()
                Button("Maybe Later", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}
