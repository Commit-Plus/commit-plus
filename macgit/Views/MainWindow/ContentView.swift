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
import AppKit
import SwiftUI
import GoogleSignIn

struct ContentView: View {
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var appUpdateController: AppUpdateController
    @EnvironmentObject private var featureAccessController: FeatureAccessController
    @EnvironmentObject private var repositoryBookmarkController: RepositoryBookmarkController
    @EnvironmentObject private var jiraConnectionController: JiraConnectionController
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @ObservedObject var accountController: AccountSessionController
    @ObservedObject var providerAccountController: GitProviderAccountController
    @ObservedObject var aiProviderController: AIProviderController
    @Binding private var selectedAppSettingsSection: AppSettingsSection
    let repositoryWindowLifecycleController: RepositoryWindowLifecycleController
    let isWelcomeWindow: Bool
    let initialShowsHistory: Bool?
    let initialShowsPullRequests: Bool
    let initialOpenInBackground: Bool

    @State private var repositoryOpenError = ""
    @State private var showingRepositoryOpenError = false
    @State private var externalOpenTask: Task<Void, Never>?
    @State private var repositoryURL: URL?
    @State private var unavailableRepositoryURL: URL?
    @State private var showingRepoPickerSheet = false
    @State private var showingCloneSheet = false
    @State private var showingKeepCurrentAlert = false
    @State private var pendingAction: FileMenuAction?
    @State private var initialRepositoryWindowShouldFitVisibleScreen: Bool?
    @State private var initialRepositoryWindowFrame: RepositoryWindowRequest.InitialWindowFrame?
    @State private var webOpeningProgressID: UUID?
    @State private var windowContext = RepositoryWindowContext()
    @State private var releaseNotesPresentation: ReleaseNotesPresentation?
    @State private var windowLifecycleID = UUID()
    @StateObject private var operationProgress = RepositoryOperationProgress()

    init(
        request: RepositoryWindowRequest?,
        isWelcomeWindow: Bool = false,
        accountController: AccountSessionController,
        providerAccountController: GitProviderAccountController,
        aiProviderController: AIProviderController,
        selectedAppSettingsSection: Binding<AppSettingsSection>,
        repositoryWindowLifecycleController: RepositoryWindowLifecycleController
    ) {
        self.initialShowsHistory = request?.showsHistory
        self.initialShowsPullRequests = request?.showsPullRequests == true
        self.initialOpenInBackground = request?.openInBackground == true
        self.isWelcomeWindow = isWelcomeWindow
        self.accountController = accountController
        self.providerAccountController = providerAccountController
        self.aiProviderController = aiProviderController
        _selectedAppSettingsSection = selectedAppSettingsSection
        self.repositoryWindowLifecycleController = repositoryWindowLifecycleController
        _repositoryURL = State(initialValue: request?.repositoryURL)
        _showingCloneSheet = State(
            initialValue: request?.initialPresentation == .cloneRepository
        )
        _initialRepositoryWindowShouldFitVisibleScreen = State(
            initialValue: request?.repositoryURL == nil ? nil : request?.shouldFitVisibleScreen
        )
        _initialRepositoryWindowFrame = State(initialValue: request?.initialWindowFrame)
    }

    var body: some View {
        Group {
            if isWelcomeWindow {
                WelcomeView(accountDisplayName: accountController.account?.displayLabel, onOpenAccount: openWelcomeAccount, onRepositoryOpened: { url, showsHistory in
                    openRepository(url, inNewWindow: true, showsHistory: showsHistory)
                })
            } else if let url = repositoryURL, unavailableRepositoryURL == url {
                RepositoryUnavailableView(
                    repositoryURL: url,
                    onLocate: { locateRepository(missingURL: url) },
                    onRetry: { retryRepository(missingURL: url) },
                    onClose: closeUnavailableRepository
                )
            } else if let url = repositoryURL {
                MainWindowView(
                    repositoryURL: url,
                    initialShowsHistory: initialShowsHistory,
                    initialShowsPullRequests: initialShowsPullRequests,
                    providerAccountController: providerAccountController,
                    jiraConnectionController: jiraConnectionController,
                    aiProviderController: aiProviderController,
                    onOpenAccounts: accountController.presentGitProviderAccounts,
                    windowContext: windowContext,
                    operationProgress: operationProgress
                )
                .background(
                    WindowInitialScreenFitModifier(
                        shouldFitVisibleScreen: initialRepositoryWindowShouldFitVisibleScreen,
                        initialWindowFrame: initialRepositoryWindowFrame?.rect
                    )
                )
            } else {
                RepositoryChooserView(
                    onOpen: { url in
                        openRepository(url, inNewWindow: false)
                    }
                )
            }
        }
        .environmentObject(accountController)
        .onOpenURL(perform: handleExternalURL)
        .onAppear {
            guard !isWelcomeWindow else { return }
            repositoryWindowLifecycleController.windowDidAppear(id: windowLifecycleID)
            closeWelcomeIfRepositoryIsOpen()
        }
        .onChange(of: repositoryURL) { _, _ in
            closeWelcomeIfRepositoryIsOpen()
        }
        .onDisappear {
            guard !isWelcomeWindow,
                  repositoryWindowLifecycleController.windowDidDisappear(id: windowLifecycleID) else { return }
            openWindow(id: "welcome")
        }
        .alert("Cannot Open Repository", isPresented: $showingRepositoryOpenError) {
        } message: {
            Text(repositoryOpenError)
        }
        .overlay {
            if repositoryURL == nil, let operation = webOpeningOperation {
                RepositoryOperationOverlayView(operation: operation, onCancel: {})
            }
        }
        .onChange(of: accountController.isOpeningAccountOnWeb, initial: true) { _, isOpening in
            if isOpening, webOpeningProgressID == nil {
                webOpeningProgressID = operationProgress.begin(
                    message: "Opening Commit+ on the web...",
                    canCancel: false
                )
            } else if !isOpening, let id = webOpeningProgressID {
                operationProgress.end(id)
                webOpeningProgressID = nil
            }
        }
        .replacingSheet(item: $releaseNotesPresentation) { presentation in
            ReleaseNotesSheet(presentation: presentation)
        }
        .onReceive(NotificationCenter.default.publisher(for: .showReleaseNotes)) { notification in
            guard windowContext.owns(notification),
                  let presentation = notification.userInfo?["presentation"] as? ReleaseNotesPresentation else { return }
            windowContext.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            releaseNotesPresentation = presentation
        }
        .replacingSheet(isPresented: $showingRepoPickerSheet) {
            RepoPickerView(
                showCloneSheetInitially: false,
                onRepositoryOpened: { url in
                    openRepository(url, inNewWindow: false)
                }
            )
            .frame(minWidth: 560, minHeight: 480)
        }
        .replacingSheet(isPresented: $showingCloneSheet) {
            CloneSheetView(onClone: { url in
                showingCloneSheet = false
                openRepository(url, inNewWindow: repositoryURL != nil)
            })
        }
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
            .overlay {
                if let operation = webOpeningOperation {
                    RepositoryOperationOverlayView(operation: operation, onCancel: {})
                }
            }
            .interactiveDismissDisabled(accountController.isOpeningAccountOnWeb)
        }
        .alert("Current Repository is Open", isPresented: $showingKeepCurrentAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Close Current", role: .destructive) {
                closeCurrentAndPerformPending()
            }
            Button("Keep Open") {
                openNewWindowForPending()
            }
        } message: {
            Text("Do you want to keep the current repository open?")
        }
        .onReceive(NotificationCenter.default.publisher(for: .fileMenuAction)) { notification in
            guard windowContext.owns(notification),
                  let action = notification.userInfo?["action"] as? FileMenuAction else { return }
            handleFileMenuAction(action)
        }
        // Posted on the main actor by `SyncState.refresh`.
        .onReceive(NotificationCenter.default.publisher(for: .repositoryBecameUnavailable)) { notification in
            guard let missingURL = notification.userInfo?["repositoryURL"] as? URL,
                  let repositoryURL,
                  RepositoryCatalogSnapshot.path(missingURL) == RepositoryCatalogSnapshot.path(repositoryURL)
            else { return }
            unavailableRepositoryURL = repositoryURL
        }
        .onReceive(NotificationCenter.default.publisher(for: .showAppSettings)) { notification in
            if let targetWindow = notification.object as? NSWindow {
                guard targetWindow === windowContext.window else { return }
            } else if windowContext.window !== NSApp.keyWindow {
                return
            }
            if let rawSection = notification.userInfo?["section"] as? String,
               let section = AppSettingsSection(rawValue: rawSection) {
                selectedAppSettingsSection = section
            } else {
                selectedAppSettingsSection = .general
            }
            openWindow(id: "settings")
        }
        .onReceive(NotificationCenter.default.publisher(for: .newRepositoryTab)) { notification in
            guard !isWelcomeWindow, windowContext.owns(notification) else { return }
            openWindow(
                id: "main",
                value: RepositoryWindowRequest.repositoryPicker()
            )
        }
        .background(
            RepositoryWindowReader(
                repositoryWindowContext: windowContext,
                title: isWelcomeWindow ? "Welcome to Commit+" : (repositoryURL?.lastPathComponent ?? "Choose a Repository"),
                repositoryURL: repositoryURL,
                allowsTabbing: !isWelcomeWindow,
                alwaysShowsTabBar: appState.alwaysShowRepositoryTabBar,
                openInBackground: initialOpenInBackground
            )
        )
        .focusedSceneValue(
            \.repositoryWindowCommandState,
            RepositoryWindowCommandState(
                hasOpenRepository: repositoryURL != nil,
                hasActiveOperation: operationProgress.activeOperation != nil,
                allowsTabs: !isWelcomeWindow
            )
        )
        // Prefer the scene that opened browser sign-in. If it was closed (or the
        // app relaunched), allow another existing scene to receive the callback.
        .environmentObject(providerAccountController)
        .environment(\.gitLFSCredentialResolver, providerAccountController.credentialResolver())
        .handlesExternalEvents(
            preferring: preferredExternalEvents,
            allowing: [
                "macgit://session",
                "macgit://open-repository",
                GitProviderOAuthSession.externalEventIdentifier,
                SystemUserNotification.externalEventIdentifier
            ]
        )
        .windowDismissBehavior(
            operationProgress.activeOperation == nil ? .automatic : .disabled
        )
        .modifier(CommandLineSetupTipModifier(
            windowContext: windowContext,
            isBlocked: showingCloneSheet || showingRepoPickerSheet
                || showingKeepCurrentAlert || accountController.presentedSheet != nil
                || operationProgress.activeOperation != nil
        ))
        .modifier(LaunchOfferModifier(
            accountController: accountController,
            isBlocked: showingCloneSheet || showingRepoPickerSheet
                || showingKeepCurrentAlert || accountController.presentedSheet != nil
                || operationProgress.activeOperation != nil
        ))
        .modifier(HelpSheetModifier(windowContext: windowContext, accountController: accountController))
        .sheetPresentationScope()
    }

    private func openWelcomeAccount() {
        if accountController.account != nil {
            accountController.presentAccount()
        } else {
            accountController.presentAuthentication(.signIn)
        }
    }

    private func closeWelcomeIfRepositoryIsOpen() {
        guard !isWelcomeWindow, repositoryURL != nil else { return }
        dismissWindow(id: "welcome")
    }

    private var accountSheetPresentation: Binding<AccountSheet?> {
        Binding(
            get: {
                guard let window = windowContext.window,
                      accountController.sheetPresentationWindow === window else { return nil }
                return accountController.presentedSheet
            },
            set: { sheet in
                guard let window = windowContext.window,
                      accountController.sheetPresentationWindow === window else { return }
                accountController.presentedSheet = sheet
            }
        )
    }

    private var preferredExternalEvents: Set<String> {
        var events: Set<String> = repositoryURL == nil ? ["macgit://open-repository"] : []
        if accountController.webSignInWindowNumber != nil,
           accountController.webSignInWindowNumber == windowContext.window?.windowNumber {
            events.insert("macgit://session")
        }
        return events
    }

    private func handleExternalURL(_ url: URL) {
        guard RepositoryOpenRequest.recognizes(url) else {
            Task { @MainActor in
                if await accountController.handleWebSignInCallback(url) { return }
                if await providerAccountController.handleProviderOAuthCallback(url) { return }
                _ = GIDSignIn.sharedInstance.handle(url)
            }
            return
        }
        // Serialize requests delivered to this scene, including repeated commands during launch.
        let previousTask = externalOpenTask
        externalOpenTask = Task { @MainActor in
            await previousTask?.value
            do {
                let parsed = try RepositoryOpenRequest.parse(url)
                let root = try await RepositoryPathResolver().root(at: parsed.repositoryURL)
                if parsed.background {
                    if RepositoryWindowContext.hasOpenRepository(at: root) { return }
                    if repositoryURL?.resolvingSymlinksInPath().standardizedFileURL == root { return }
                    guard RepositoryWindowContext.reserveOpening(root) else { return }
                    RecentRepositoriesStore.shared.add(root)
                    openRepository(root, inNewWindow: repositoryURL != nil, openInBackground: true)
                } else {
                    if RepositoryWindowContext.focusRepository(at: root) { return }
                    if repositoryURL?.resolvingSymlinksInPath().standardizedFileURL == root { return }
                    guard RepositoryWindowContext.reserveOpening(root) else { return }
                    RecentRepositoriesStore.shared.add(root)
                    openRepository(root, inNewWindow: repositoryURL != nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            } catch {
                repositoryOpenError = error.localizedDescription
                showingRepositoryOpenError = true
            }
        }
    }

    private var webOpeningOperation: RepositoryOperationProgressItem? {
        guard let operation = operationProgress.activeOperation,
              operation.id == webOpeningProgressID else { return nil }
        return operation
    }

    private func handleFileMenuAction(_ action: FileMenuAction) {
        switch action {
        case .cloneRepository:
            showingCloneSheet = true
        case .openRepository, .openRecent:
            if repositoryURL != nil {
                pendingAction = action
                showingKeepCurrentAlert = true
            } else {
                performAction(action, inNewWindow: false)
            }
        case .closeRepository:
            repositoryURL = nil
            unavailableRepositoryURL = nil
            showingRepoPickerSheet = false
            showingCloneSheet = false
        }
    }

    private func performAction(_ action: FileMenuAction, inNewWindow: Bool) {
        switch action {
        case .cloneRepository:
            if inNewWindow {
                openWindow(
                    id: "main",
                    value: RepositoryWindowRequest.cloneRepository()
                )
            } else {
                showingCloneSheet = true
            }
        case .openRepository:
            if inNewWindow {
                openWindow(
                    id: "main",
                    value: RepositoryWindowRequest.repositoryPicker()
                )
            } else {
                showingRepoPickerSheet = true
            }
        case .openRecent(let url):
            openRepository(url, inNewWindow: inNewWindow)
        case .closeRepository:
            repositoryURL = nil
            unavailableRepositoryURL = nil
        }
    }

    private func closeCurrentAndPerformPending() {
        repositoryURL = nil
        unavailableRepositoryURL = nil
        if let action = pendingAction {
            performAction(action, inNewWindow: false)
            pendingAction = nil
        }
    }

    private func openNewWindowForPending() {
        if let action = pendingAction {
            performAction(action, inNewWindow: true)
            pendingAction = nil
        }
    }

    private func openRepository(
        _ url: URL,
        inNewWindow: Bool,
        showsHistory: Bool? = nil,
        openInBackground: Bool = false
    ) {
        showingRepoPickerSheet = false
        showingCloneSheet = false
        if isWelcomeWindow || inNewWindow {
            openWindow(
                id: "main",
                value: RepositoryWindowRequest.repository(
                    url,
                    shouldFitVisibleScreen: appState.fitRepositoryWindowsToScreen,
                    initialWindowFrame: windowContext.window.map {
                        RepositoryWindowRequest.InitialWindowFrame($0.frame)
                    },
                    showsHistory: showsHistory,
                    openInBackground: openInBackground
                )
            )
        } else {
            initialRepositoryWindowShouldFitVisibleScreen = appState.fitRepositoryWindowsToScreen
                ? true
                : nil
            initialRepositoryWindowFrame = nil
            repositoryURL = url
            unavailableRepositoryURL = nil
        }
    }

    private func retryRepository(missingURL: URL) {
        Task { @MainActor in
            // A folder recreated at the same path must be the repository root, not a subfolder of another repository.
            if let root = try? await RepositoryPathResolver().root(at: missingURL),
               RepositoryCatalogSnapshot.path(root) == RepositoryCatalogSnapshot.path(missingURL) {
                unavailableRepositoryURL = nil
            } else {
                repositoryOpenError = "The repository is still unavailable at \(missingURL.path)."
                showingRepositoryOpenError = true
            }
        }
    }

    private func locateRepository(missingURL: URL) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Select the new location for \(missingURL.lastPathComponent)"
        panel.prompt = "Use Folder"
        guard let window = windowContext.window else { return }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let selectedURL = panel.url else { return }
            Task { @MainActor in
                do {
                    let root = try await RepositoryPathResolver().root(at: selectedURL)
                    try await repositoryBookmarkController.relinkRepository(from: missingURL, to: root)
                    openRepository(root, inNewWindow: false)
                } catch {
                    repositoryOpenError = "Could not use this repository folder. \(error.localizedDescription)"
                    showingRepositoryOpenError = true
                }
            }
        }
    }

    private func closeUnavailableRepository() {
        repositoryURL = nil
        unavailableRepositoryURL = nil
    }
}
