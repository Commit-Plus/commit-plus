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

struct AIProvidersSettingsView: View {
    @ObservedObject var controller: AIProviderController
    @ObservedObject var accountController: AccountSessionController
    let restrictedProviderAccess: FeatureAccessDecision
    @State private var authenticationMode: AuthenticationMode?
    @State private var upgradePresentation: ProUpgradePresentation?
    @State private var isOpeningRestrictedProviderAccess = false
    @State private var configuringProviderID: AIProviderID?
    @State private var removingProviderID: AIProviderID?
    @State private var errorMessage: String?
    @State private var isEditingProvenanceRules = false
    @AppStorage(AIProvenanceSettings.addTrailerKey) private var addsProvenanceTrailer = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Provider") {
                    AIProviderMenu(
                        controller: controller,
                        restrictedProviderAccess: restrictedProviderAccess,
                        showsConfigureAction: false
                    )
                }

                if controller.selectedDescriptor.billing == .localCLI {
                    localCLIModelPicker
                } else {
                    LabeledContent("Model") {
                        Text(modelName(for: controller.selectedDescriptor) ?? "On-device")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Label("Default AI Provider", systemImage: "sparkles")
            } footer: {
                Text("This provider is used for AI features throughout Commit+. It powers commit-message generation, repository chat, AI actions, and conflict resolution. Claude CLI and Codex CLI appear in this menu and use the tools installed and signed in on this Mac.")
            }

            Section {
                Toggle(isOn: Binding(
                    get: { controller.isThinkingEnabled },
                    set: { controller.setThinkingEnabled($0) }
                )) {
                    Text("Thinking")
                    Text("Let models that support it reason before answering. Responses take longer and use more tokens.")
                }
            } footer: {
                Text("Applies to every provider you configure here. When off, thinking is turned off where the model allows it, or set to its lowest level on models that always think. Apple Intelligence is not affected.")
            }

            Section {
                if configuredProviders.isEmpty {
                    Text("No providers configured")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                } else {
                    ForEach(configuredProviders) { descriptor in
                        providerRow(descriptor)
                    }
                }

                Menu {
                    ForEach(addableProviders) { descriptor in
                        Button(menuTitle(for: descriptor)) {
                            configuringProviderID = descriptor.id
                        }
                    }
                } label: {
                    Label("Add Provider…", systemImage: "plus")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(addableProviders.isEmpty)
            } header: {
                Text("Providers")
            } footer: {
                Text("Use your own API key with a supported provider, or connect your ChatGPT plan or GitHub Copilot account. Credentials stay on this Mac and are never synced.")
            }

            Section {
                Toggle("Add an AI trailer to generated commit messages", isOn: $addsProvenanceTrailer)
                LabeledContent("Detection") {
                    Button("Edit Detection Rules…") { isEditingProvenanceRules = true }
                        .pointingHandCursor()
                }
            } header: {
                Text("AI Provenance")
            } footer: {
                Text("History, commit details, and Blame mark commits whose message matches a detection rule, such as a co-author trailer from a coding agent. In rules, * matches any run of characters. A missing marker does not prove that a person wrote the commit. The trailer is Assisted-by: Commit+ AI (provider), and you can edit it before committing. Rules and this setting stay on this Mac.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("AI")
        .replacingSheet(isPresented: $isEditingProvenanceRules) { AIProvenanceRulesSheet() }
        .replacingSheet(item: configuringDescriptor) { descriptor in
            AIProviderConfigurationSheet(
                descriptor: descriptor,
                controller: controller,
                accountController: accountController,
                restrictedProviderAccess: restrictedProviderAccess,
                isOpeningAccess: isOpeningRestrictedProviderAccess,
                onAccessAction: presentRestrictedProviderAccess
            )
        }
        .replacingSheet(item: $upgradePresentation) { presentation in
            ProUpgradeSheet(
                feature: presentation.feature,
                license: accountController.licenseController,
                isSignedIn: accountController.account != nil,
                isOpening: accountController.openingWebDestination == .pricing,
                errorMessage: nil,
                onCancel: { upgradePresentation = nil },
                onPrimaryAction: {
                    upgradePresentation = nil
                    Task {
                        await Task.yield()
                        if accountController.account == nil {
                            presentRestrictedSignIn()
                        } else {
                            openRestrictedProviderPricing()
                        }
                    }
                }
            )
        }
        .confirmationDialog(
            "Remove \(removingDescriptor?.displayName ?? "Provider")?",
            isPresented: Binding(
                get: { removingProviderID != nil },
                set: { if !$0 { removingProviderID = nil } }
            ),
            presenting: removingDescriptor
        ) { descriptor in
            Button("Remove", role: .destructive) { remove(descriptor) }
            Button("Cancel", role: .cancel) {}
        } message: { descriptor in
            if controller.usesDeviceCodeSignIn(descriptor.id) {
                Text("You will be signed out of \(descriptor.displayName) on this Mac.")
            } else if descriptor.billing == .connectedAccount {
                Text("You will be signed out of \(descriptor.displayName), and its sign-in will be deleted from this Mac’s Keychain.")
            } else {
                Text("The \(descriptor.displayName) API key will be deleted from this Mac’s Keychain.")
            }
        }
        .alert(
            "Couldn’t Update AI Provider",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .replacingSheet(item: $authenticationMode) { mode in
            AuthenticationSheet(controller: accountController, mode: mode)
        }
        .task(id: controller.availabilityRevision) {
            await controller.refreshAvailability()
        }
        .task(id: controller.selectedProviderID) {
            await controller.refreshLocalCLIModels(for: controller.selectedProviderID)
        }
    }

    private var localCLIModelPicker: some View {
        let id = controller.selectedProviderID
        let selected = controller.model(for: controller.selectedDescriptor)
        let models = controller.models(forConnectedAccount: id)
        return Picker("Model", selection: Binding(
            get: { selected ?? "" },
            set: { controller.selectLocalCLIModel($0.isEmpty ? nil : $0, for: id) }
        )) {
            Text("CLI default").tag("")
            // A saved model stays selectable while the list loads or if the CLI dropped it.
            if let selected, !models.contains(where: { $0.id == selected }) {
                Text(selected).tag(selected)
            }
            ForEach(models) { model in
                Text(model.name).tag(model.id)
            }
        }
        .pickerStyle(.menu)
    }

    private func providerRow(_ descriptor: AIProviderDescriptor) -> some View {
        HStack(spacing: 10) {
            AIProviderLogo(descriptor: descriptor, size: 22)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(descriptor.displayName)
                    if descriptor.isUnofficial {
                        UnofficialProviderBadge()
                    }
                }
                Text(rowDetail(for: descriptor))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if controller.connectedAccount(for: descriptor.id)?.requiresSignIn == true {
                Text("Sign in required")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else if case .unavailable(let reason) = controller.availability(for: descriptor.id) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .help(reason)
                    .accessibilityLabel(reason)
            }

            Button("Edit…") {
                configuringProviderID = descriptor.id
            }

            Button("Remove", systemImage: "minus.circle") {
                removingProviderID = descriptor.id
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Remove \(descriptor.displayName)")
        }
        .contextMenu {
            Button("Edit…") { configuringProviderID = descriptor.id }
            Button("Remove…", role: .destructive) { removingProviderID = descriptor.id }
        }
    }

    private func modelName(for descriptor: AIProviderDescriptor) -> String? {
        controller.model(for: descriptor).map { model in
            controller.models(forConnectedAccount: descriptor.id).first { $0.id == model }?.name
                ?? AIProviderModelCatalog.displayName(for: model, provider: descriptor.id)
        }
    }

    /// The model, preceded by the account's username for providers that sign in with one.
    private func rowDetail(for descriptor: AIProviderDescriptor) -> String {
        let model = modelName(for: descriptor) ?? ""
        guard let username = controller.connectedAccount(for: descriptor.id)?.username else { return model }
        return model.isEmpty ? username : "\(username) · \(model)"
    }

    /// Personal-key and connected-account providers that can be added or edited here.
    private var personalKeyProviders: [AIProviderDescriptor] {
        controller.descriptors.filter { $0.billing.usesPersonalCredential && $0.isImplemented }
    }

    private var configuredProviders: [AIProviderDescriptor] {
        personalKeyProviders.filter { controller.isAPIKeyConfigured(for: $0.id) }
    }

    private var addableProviders: [AIProviderDescriptor] {
        personalKeyProviders.filter { !controller.isAPIKeyConfigured(for: $0.id) }
    }

    private var removingDescriptor: AIProviderDescriptor? {
        controller.descriptors.first { $0.id == removingProviderID }
    }

    private var configuringDescriptor: Binding<AIProviderDescriptor?> {
        Binding(
            get: { controller.descriptors.first { $0.id == configuringProviderID } },
            set: { configuringProviderID = $0?.id }
        )
    }

    private func menuTitle(for descriptor: AIProviderDescriptor) -> String {
        var title = descriptor.displayName
        if descriptor.isUnofficial { title += " — Unofficial" }
        if descriptor.requiresProToConfigureAPIKey && !restrictedProviderAccess.isAllowed { title += " (Pro)" }
        return title
    }

    private func remove(_ descriptor: AIProviderDescriptor) {
        if descriptor.billing == .connectedAccount {
            Task { await controller.disconnect(descriptor.id) }
            return
        }
        do {
            try controller.removeAPIKey(for: descriptor.id)
            Task { await controller.refreshAvailability() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func presentRestrictedSignIn() {
        accountController.errorMessage = nil
        authenticationMode = .signIn
    }

    private func presentRestrictedProviderAccess() {
        if accountController.licenseController != nil {
            // The upgrade sheet offers pricing or sign-in, plus the lifetime license.
            configuringProviderID = nil
            Task {
                await Task.yield()
                upgradePresentation = ProUpgradePresentation(feature: .aiBringYourOwnKey)
            }
        } else if accountController.account == nil {
            presentRestrictedSignIn()
        } else {
            openRestrictedProviderPricing()
        }
    }

    private func openRestrictedProviderPricing() {
        guard !isOpeningRestrictedProviderAccess,
              accountController.openingWebDestination != .pricing else { return }
        isOpeningRestrictedProviderAccess = true
        Task {
            await accountController.openPricingOnWeb()
            isOpeningRestrictedProviderAccess = false
        }
    }
}
