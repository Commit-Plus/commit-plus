// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

enum LifetimeLicenseCopy {
    static let terms = "One-time purchase for up to 3 Macs, no account needed."
    static let exclusions = "Commit+ Cloud sync is not included."

    static func purchaseURL() -> URL? {
        (try? CommitPlusWebConfiguration.baseURL())?.appending(path: "pricing").withFragment("lifetime")
    }

    /// Polar's customer portal: view or rotate the key and remove activated Macs.
    static func portalURL(bundle: Bundle = .main) -> URL? {
        guard let value = bundle.object(forInfoDictionaryKey: "CommitPlusPolarPortalURL") as? String,
              let url = URL(string: value), url.scheme == "https" else { return nil }
        return url
    }
}

private extension URL {
    func withFragment(_ fragment: String) -> URL? {
        var components = URLComponents(url: self, resolvingAgainstBaseURL: false)
        components?.fragment = fragment
        return components?.url
    }
}

/// "Buy" and "Enter key" actions shown inside upgrade and sign-in prompts.
struct LifetimeLicenseOffer: View {
    @ObservedObject var controller: LicenseController
    let onActivated: () -> Void

    @Environment(\.openURL) private var openURL
    @State private var showingKeyEntry = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Commit+ Pro Lifetime")
                .font(.headline)
            Text("\(LifetimeLicenseCopy.terms) \(LifetimeLicenseCopy.exclusions)")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Buy Lifetime…", systemImage: "cart") {
                    if let url = LifetimeLicenseCopy.purchaseURL() { openURL(url) }
                }
                Button("Enter License Key…", systemImage: "key") {
                    showingKeyEntry = true
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator, lineWidth: 1)
        }
        .replacingSheet(isPresented: $showingKeyEntry) {
            LicenseKeyEntrySheet(controller: controller)
        }
        .onChange(of: showingKeyEntry) { _, showing in
            if !showing, controller.state.grantsProAccess {
                onActivated()
            }
        }
    }
}

struct LicenseKeyEntrySheet: View {
    @ObservedObject var controller: LicenseController

    @Environment(\.dismiss) private var dismiss
    @State private var key = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Enter License Key")
                .font(.title2)
                .bold()
            Text("Paste the key from your Commit+ Pro Lifetime purchase. It activates this Mac.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("License key", text: $key)
                .textFieldStyle(.roundedBorder)
                .font(.body.monospaced())
                .onSubmit(activate)
                .disabled(controller.isWorking)

            if let url = LifetimeLicenseCopy.portalURL() {
                Link("Find your key or free up a Mac on Polar", destination: url)
                    .font(.callout)
            }

            if let errorMessage = controller.errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                if controller.isWorking {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(controller.isWorking)
                Button("Activate", action: activate)
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.isWorking || key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 440)
        .interactiveDismissDisabled(controller.isWorking)
        .onAppear { controller.clearError() }
    }

    private func activate() {
        Task {
            if await controller.activate(key: key) {
                dismiss()
            }
        }
    }
}

/// License status and actions in Settings. Works without a Commit+ account.
struct LicenseSettingsSection: View {
    @ObservedObject var controller: LicenseController

    @Environment(\.openURL) private var openURL
    @State private var showingKeyEntry = false
    @State private var confirmsDeactivation = false

    var body: some View {
        Section {
            switch controller.state {
            case .unlicensed:
                LabeledContent("Status", value: "No license")
            case .active(let key):
                LabeledContent("Status", value: "Active on this Mac")
                LabeledContent("License key", value: key)
            case .verificationRequired(let key):
                LabeledContent("Status", value: "Needs verification. Connect to the internet to continue.")
                LabeledContent("License key", value: key)
            case .rejected(let key):
                LabeledContent("Status", value: "No longer valid on this Mac")
                LabeledContent("License key", value: key)
                Text("If you rotated the key in Polar's portal, enter the new one to keep using this Mac's activation. Otherwise, check that this Mac is not still listed there before removing the key.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let errorMessage = controller.errorMessage, !showingKeyEntry {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            SettingsActionRow {
                if controller.isWorking, !showingKeyEntry {
                    ProgressView().controlSize(.small)
                }
                if let url = LifetimeLicenseCopy.portalURL() {
                    Button("Manage on Polar…") { openURL(url) }
                        .help("View or rotate your license key and remove activated Macs")
                }
                actions
            }
            .disabled(controller.isWorking)
        } header: {
            Label("Pro Lifetime License", systemImage: "key")
        } footer: {
            Text("\(LifetimeLicenseCopy.terms) \(LifetimeLicenseCopy.exclusions)")
        }
        .replacingSheet(isPresented: $showingKeyEntry) {
            LicenseKeyEntrySheet(controller: controller)
        }
        .confirmationDialog("Deactivate this Mac?", isPresented: $confirmsDeactivation) {
            Button("Deactivate", role: .destructive) {
                Task { await controller.deactivate() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Pro features from this license stop working here, and the activation becomes free for another Mac.")
        }
    }

    @ViewBuilder
    private var actions: some View {
        switch controller.state {
        case .unlicensed:
            Button("Buy Lifetime…") {
                if let url = LifetimeLicenseCopy.purchaseURL() { openURL(url) }
            }
            Button("Enter License Key…") { showingKeyEntry = true }
        case .active:
            Button("Deactivate This Mac…") { confirmsDeactivation = true }
        case .verificationRequired:
            Button("Verify Now") {
                Task { await controller.validate() }
            }
            Button("Deactivate This Mac…") { confirmsDeactivation = true }
        case .rejected:
            Button("Remove Key", role: .destructive) {
                Task { await controller.removeRejectedLicense() }
            }
            Button("Activate Again") {
                Task { await controller.reactivate() }
            }
            Button("Enter License Key…") { showingKeyEntry = true }
        }
    }
}
