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
import Combine
import SwiftUI

struct AppSettingsView: View {
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var appState: AppState
    @ObservedObject var accountController: AccountSessionController
    @ObservedObject var featureAccessController: FeatureAccessController
    @ObservedObject var providerAccountController: GitProviderAccountController
    @ObservedObject var aiProviderController: AIProviderController
    @ObservedObject var appUpdateController: AppUpdateController
    @ObservedObject var customActionStore: CustomActionStore
    @Binding private var selectedSection: AppSettingsSection
    @State private var diffAppearanceDraft: DiffAppearanceSettingsDraft
    @State private var diffSyntaxHighlightingDraft: Bool
    @State private var windowReference = AppSettingsWindowReference()
    @State private var history: AppSettingsHistory
    @State private var searchText = ""

    init(
        appState: AppState,
        accountController: AccountSessionController,
        featureAccessController: FeatureAccessController,
        providerAccountController: GitProviderAccountController,
        aiProviderController: AIProviderController,
        appUpdateController: AppUpdateController,
        customActionStore: CustomActionStore,
        selectedSection: Binding<AppSettingsSection>
    ) {
        self.appState = appState
        self.accountController = accountController
        self.featureAccessController = featureAccessController
        self.providerAccountController = providerAccountController
        self.aiProviderController = aiProviderController
        self.appUpdateController = appUpdateController
        self.customActionStore = customActionStore
        _selectedSection = selectedSection
        _history = State(initialValue: AppSettingsHistory(current: selectedSection.wrappedValue))
        _diffAppearanceDraft = State(initialValue: DiffAppearanceSettingsStore.shared.draft)
        _diffSyntaxHighlightingDraft = State(
            initialValue: AdvancedSettingsStore.shared.diffSyntaxHighlighting
        )
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            AppSettingsDetailView(
                section: selectedSection,
                appState: appState,
                accountController: accountController,
                providerAccountController: providerAccountController,
                aiProviderController: aiProviderController,
                appUpdateController: appUpdateController,
                customActionStore: customActionStore,
                restrictedAIProviderAccess: restrictedAIProviderAccess,
                diffAppearanceDraft: $diffAppearanceDraft,
                diffSyntaxHighlightingDraft: $diffSyntaxHighlightingDraft
            )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(selectedSection.title)
                .toolbar { historyButtons }
        }
        .frame(minWidth: 900, idealWidth: 920, minHeight: 540, idealHeight: 640)
        .background(AppSettingsWindowControls(windowReference: windowReference))
        .onChange(of: selectedSection) { _, section in history.visit(section) }
        // Account flows started here (sync conflict, sign-in) pick the key window as their owner.
        .replacingSheet(item: accountSheetPresentation) { sheet in
            Group {
                switch sheet {
                case .authentication(let mode):
                    AuthenticationSheet(controller: accountController, mode: mode, presentedByController: true)
                case .settingsConflict:
                    SettingsSyncConflictSheet(controller: accountController)
                case .deviceLimit:
                    DeviceLimitSheet(controller: accountController)
                }
            }
            .disabled(accountController.isOpeningAccountOnWeb)
            .interactiveDismissDisabled(accountController.isOpeningAccountOnWeb)
        }
        .sheetPresentationScope()
        .onReceive(NotificationCenter.default.publisher(for: .showAppSettings)) { notification in
            guard let rawSection = notification.userInfo?["section"] as? String,
                  let section = AppSettingsSection(rawValue: rawSection) else { return }
            selectedSection = section
            openWindow(id: "settings")
        }
        // Settings apply as they change; reload drafts so a pane never re-applies stale values.
        .onChange(of: selectedSection, initial: true) { _, section in
            switch section {
            case .diff:
                reloadDiffDraftsFromStores()
            default:
                break
            }
        }
        // Cloud sync can change these stores while the pane is open. Wait until the change has
        // finished applying (main-queue hop), then adopt it so the next edit does not revert it.
        .onReceive(
            DiffAppearanceSettingsStore.shared.objectWillChange
                .merge(with: AdvancedSettingsStore.shared.objectWillChange)
                .receive(on: DispatchQueue.main)
        ) { _ in
            reloadDiffDraftsFromStores()
        }
        .onChange(of: diffAppearanceDraft) { _, _ in applyDiffSettings() }
        .onChange(of: diffSyntaxHighlightingDraft) { _, _ in applyDiffSettings() }
    }

    private var sidebar: some View {
        List(selection: sidebarSelection) {
            ForEach(
                AppSettingsSection.sidebarGroups(
                    matching: searchText,
                    licensingAvailable: accountController.licenseController != nil
                ),
                id: \.self
            ) { group in
                Section {
                    ForEach(group) { section in
                        Label(section.title, systemImage: section.systemImage)
                            .tag(section)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .searchable(text: $searchText, placement: .sidebar, prompt: "Search")
        .navigationSplitViewColumnWidth(220)
        .toolbar(removing: .sidebarToggle)
    }

    private var sidebarSelection: Binding<AppSettingsSection?> {
        Binding(
            get: { selectedSection },
            set: { if let section = $0 { selectedSection = section } }
        )
    }

    @ToolbarContentBuilder
    private var historyButtons: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button("Back", systemImage: "chevron.left") {
                if let section = history.goBack() { selectedSection = section }
            }
            .disabled(!history.canGoBack)
            Button("Forward", systemImage: "chevron.right") {
                if let section = history.goForward() { selectedSection = section }
            }
            .disabled(!history.canGoForward)
        }
    }

    private func reloadDiffDraftsFromStores() {
        let appearance = DiffAppearanceSettingsStore.shared.draft
        let syntaxHighlighting = AdvancedSettingsStore.shared.diffSyntaxHighlighting
        if diffAppearanceDraft != appearance { diffAppearanceDraft = appearance }
        if diffSyntaxHighlightingDraft != syntaxHighlighting { diffSyntaxHighlightingDraft = syntaxHighlighting }
    }

    private func applyDiffSettings() {
        guard diffAppearanceDraft != DiffAppearanceSettingsStore.shared.draft
                || diffSyntaxHighlightingDraft != AdvancedSettingsStore.shared.diffSyntaxHighlighting
        else { return }
        appState.applyLocalDiffSettings(
            appearance: diffAppearanceDraft,
            syntaxHighlighting: diffSyntaxHighlightingDraft
        )
    }

    private var accountSheetPresentation: Binding<AccountSheet?> {
        Binding(
            get: {
                guard let window = windowReference.window,
                      accountController.sheetPresentationWindow === window else { return nil }
                return accountController.presentedSheet
            },
            set: { sheet in
                guard let window = windowReference.window,
                      accountController.sheetPresentationWindow === window else { return }
                accountController.presentedSheet = sheet
            }
        )
    }

    private var restrictedAIProviderAccess: FeatureAccessDecision {
        featureAccessController.decision(
            for: .aiBringYourOwnKey,
            entitlement: accountController.featureEntitlement
        )
    }
}
