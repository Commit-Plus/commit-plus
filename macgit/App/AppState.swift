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
import Combine

final class AppState: ObservableObject {
    static let shared = AppState()
    private static let appearanceKey = "appearance"
    private static let textSizeKey = "textSize"
    private static let showToolbarButtonTextKey = "showToolbarButtonText"
    private static let showGitFlowKey = "showGitFlow"
    private static let showWorkspaceReflogKey = "showWorkspaceReflog"
    private static let showWorkspacePullRequestsKey = "showWorkspacePullRequests"
    private static let showWorkspaceGitLFSKey = "showWorkspaceGitLFS"
    // Keeps the original Jira row key so existing local and synced values carry over.
    private static let showIssuesKey = "showWorkspaceJira"
    private static let showTagsKey = "showTags"
    private static let showWorktreesKey = "showWorktrees"
    private static let showSubmodulesKey = "showSubmodules"
    private static let showSubtreesKey = "showSubtrees"
    private static let showHeaderBranchButtonKey = "showHeaderBranchButton"
    private static let showHeaderMergeButtonKey = "showHeaderMergeButton"
    private static let showHeaderStashButtonKey = "showHeaderStashButton"
    private static let showHeaderTagButtonKey = "showHeaderTagButton"
    private static let showHeaderCheckpointButtonKey = "showHeaderCheckpointButton"
    private static let showHeaderUndoButtonKey = "showHeaderUndoButton"
    private static let showHeaderRemoteButtonKey = "showHeaderRemoteButton"
    private static let showHeaderFinderButtonKey = "showHeaderFinderButton"
    private static let showHeaderEditorButtonKey = "showHeaderEditorButton"
    private static let showHeaderTerminalButtonKey = "showHeaderTerminalButton"
    private static let showHeaderSettingsButtonKey = "showHeaderSettingsButton"
    private static let historyBranchFilterKey = "historyBranchFilter"
    private static let historyIncludeRemotesKey = "historyIncludeRemotes"
    private static let autoFetchEnabledKey = "autoFetchEnabled"
    private static let refreshOnAppActiveKey = "refreshOnAppActive"
    private static let fileListModeKey = "fileListMode"
    private static let fitRepositoryWindowsToScreenKey = "fitRepositoryWindowsToScreen"
    private static let alwaysShowRepositoryTabBarKey = "alwaysShowRepositoryTabBar"
    private static let settingsSyncEnabledKey = "settingsSyncEnabled"
    private static let searchFilterKey = "searchFilter"
    private static let preferredSearchFileApplicationKey = "preferredSearchFileApplication"

    private let userDefaults: UserDefaults
    private let diffAppearanceSettingsStore: DiffAppearanceSettingsStore
    private let advancedSettingsStore: AdvancedSettingsStore
    private var isApplyingSnapshot = false
    @Published private var currentSettingsSnapshot: AppSettingsSnapshot =
        AppSettingsSnapshot(showToolbarButtonText: true, showSubmodules: false, showSubtrees: false)

    @Published var appearance: AppAppearance {
        didSet {
            userDefaults.set(appearance.rawValue, forKey: Self.appearanceKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var textSize: AppTextSize {
        didSet {
            userDefaults.set(textSize.rawValue, forKey: Self.textSizeKey)
        }
    }
    @Published var showToolbarButtonText: Bool {
        didSet {
            userDefaults.set(showToolbarButtonText, forKey: Self.showToolbarButtonTextKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showGitFlow: Bool {
        didSet {
            userDefaults.set(showGitFlow, forKey: Self.showGitFlowKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showWorkspaceReflog: Bool {
        didSet {
            userDefaults.set(showWorkspaceReflog, forKey: Self.showWorkspaceReflogKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showWorkspacePullRequests: Bool {
        didSet {
            userDefaults.set(showWorkspacePullRequests, forKey: Self.showWorkspacePullRequestsKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showWorkspaceGitLFS: Bool {
        didSet {
            userDefaults.set(showWorkspaceGitLFS, forKey: Self.showWorkspaceGitLFSKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showIssues: Bool {
        didSet {
            userDefaults.set(showIssues, forKey: Self.showIssuesKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showTags: Bool {
        didSet {
            userDefaults.set(showTags, forKey: Self.showTagsKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showWorktrees: Bool {
        didSet {
            userDefaults.set(showWorktrees, forKey: Self.showWorktreesKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showSubmodules: Bool {
        didSet {
            userDefaults.set(showSubmodules, forKey: Self.showSubmodulesKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showSubtrees: Bool {
        didSet {
            userDefaults.set(showSubtrees, forKey: Self.showSubtreesKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showHeaderBranchButton: Bool {
        didSet {
            userDefaults.set(showHeaderBranchButton, forKey: Self.showHeaderBranchButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showHeaderMergeButton: Bool {
        didSet {
            userDefaults.set(showHeaderMergeButton, forKey: Self.showHeaderMergeButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showHeaderStashButton: Bool {
        didSet {
            userDefaults.set(showHeaderStashButton, forKey: Self.showHeaderStashButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var showHeaderTagButton: Bool {
        didSet {
            userDefaults.set(showHeaderTagButton, forKey: Self.showHeaderTagButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    /// Stored on this Mac only. It is not part of the synced settings snapshot, so the cloud
    /// settings document and its Firestore rules stay unchanged.
    @Published var showHeaderCheckpointButton: Bool {
        didSet {
            userDefaults.set(showHeaderCheckpointButton, forKey: Self.showHeaderCheckpointButtonKey)
        }
    }
    @Published private(set) var showHeaderUndoButton: Bool {
        didSet {
            userDefaults.set(showHeaderUndoButton, forKey: Self.showHeaderUndoButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published private(set) var showHeaderRemoteButton: Bool {
        didSet {
            userDefaults.set(showHeaderRemoteButton, forKey: Self.showHeaderRemoteButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published private(set) var showHeaderFinderButton: Bool {
        didSet {
            userDefaults.set(showHeaderFinderButton, forKey: Self.showHeaderFinderButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published private(set) var showHeaderEditorButton: Bool {
        didSet {
            userDefaults.set(showHeaderEditorButton, forKey: Self.showHeaderEditorButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published private(set) var showHeaderTerminalButton: Bool {
        didSet {
            userDefaults.set(showHeaderTerminalButton, forKey: Self.showHeaderTerminalButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published private(set) var showHeaderSettingsButton: Bool {
        didSet {
            userDefaults.set(showHeaderSettingsButton, forKey: Self.showHeaderSettingsButtonKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var historyBranchFilter: HistoryBranchFilter {
        didSet {
            userDefaults.set(historyBranchFilter.storageValue, forKey: Self.historyBranchFilterKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var historyIncludeRemotes: Bool {
        didSet {
            userDefaults.set(historyIncludeRemotes, forKey: Self.historyIncludeRemotesKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var autoFetchEnabled: Bool {
        didSet {
            userDefaults.set(autoFetchEnabled, forKey: Self.autoFetchEnabledKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var refreshOnAppActive: Bool {
        didSet {
            userDefaults.set(refreshOnAppActive, forKey: Self.refreshOnAppActiveKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var fileListMode: FileListMode {
        didSet {
            userDefaults.set(fileListMode.rawValue, forKey: Self.fileListModeKey)
            if !isApplyingSnapshot {
                currentSettingsSnapshot = snapshot
            }
        }
    }
    @Published var fitRepositoryWindowsToScreen: Bool {
        didSet {
            userDefaults.set(fitRepositoryWindowsToScreen, forKey: Self.fitRepositoryWindowsToScreenKey)
        }
    }
    /// Window layout of this Mac, so it stays out of settings sync.
    @Published var alwaysShowRepositoryTabBar: Bool {
        didSet {
            userDefaults.set(alwaysShowRepositoryTabBar, forKey: Self.alwaysShowRepositoryTabBarKey)
        }
    }
    @Published var syncEnabled: Bool {
        didSet {
            userDefaults.set(syncEnabled, forKey: Self.settingsSyncEnabledKey)
        }
    }
    @Published var searchFilter: SearchFilter {
        didSet {
            userDefaults.set(searchFilter.rawValue, forKey: Self.searchFilterKey)
        }
    }
    @Published var preferredSearchFileApplicationBundleIdentifier: String? {
        didSet {
            if let preferredSearchFileApplicationBundleIdentifier {
                userDefaults.set(
                    preferredSearchFileApplicationBundleIdentifier,
                    forKey: Self.preferredSearchFileApplicationKey
                )
            } else {
                userDefaults.removeObject(forKey: Self.preferredSearchFileApplicationKey)
            }
        }
    }

    var settingsSnapshotPublisher: AnyPublisher<AppSettingsSnapshot, Never> {
        $currentSettingsSnapshot
            .removeDuplicates()
            .eraseToAnyPublisher()
    }

    init(
        userDefaults: UserDefaults = .standard,
        diffAppearanceSettingsStore: DiffAppearanceSettingsStore? = nil,
        advancedSettingsStore: AdvancedSettingsStore? = nil
    ) {
        self.userDefaults = userDefaults
        self.diffAppearanceSettingsStore = diffAppearanceSettingsStore
            ?? (userDefaults === UserDefaults.standard
                ? .shared
                : DiffAppearanceSettingsStore(userDefaults: userDefaults))
        self.advancedSettingsStore = advancedSettingsStore
            ?? (userDefaults === UserDefaults.standard
                ? .shared
                : AdvancedSettingsStore(userDefaults: userDefaults))
        let appearance = userDefaults.string(forKey: Self.appearanceKey)
            .flatMap(AppAppearance.init(rawValue:)) ?? .system
        let textSize = userDefaults.string(forKey: Self.textSizeKey)
            .flatMap(AppTextSize.init(rawValue:)) ?? .default
        let showToolbarButtonText = userDefaults.object(forKey: Self.showToolbarButtonTextKey) as? Bool ?? true
        let showGitFlow = userDefaults.object(forKey: Self.showGitFlowKey) as? Bool ?? true
        let showWorkspaceReflog = userDefaults.object(forKey: Self.showWorkspaceReflogKey) as? Bool ?? true
        let showWorkspacePullRequests = userDefaults.object(forKey: Self.showWorkspacePullRequestsKey) as? Bool ?? true
        let showWorkspaceGitLFS = userDefaults.object(forKey: Self.showWorkspaceGitLFSKey) as? Bool ?? true
        let showIssues = userDefaults.object(forKey: Self.showIssuesKey) as? Bool ?? true
        let showTags = userDefaults.object(forKey: Self.showTagsKey) as? Bool ?? true
        let showWorktrees = userDefaults.object(forKey: Self.showWorktreesKey) as? Bool ?? true
        let showSubmodules = userDefaults.object(forKey: Self.showSubmodulesKey) as? Bool ?? false
        let showSubtrees = userDefaults.object(forKey: Self.showSubtreesKey) as? Bool ?? false
        let showHeaderBranchButton = userDefaults.object(forKey: Self.showHeaderBranchButtonKey) as? Bool ?? true
        let showHeaderMergeButton = userDefaults.object(forKey: Self.showHeaderMergeButtonKey) as? Bool ?? true
        let showHeaderStashButton = userDefaults.object(forKey: Self.showHeaderStashButtonKey) as? Bool ?? true
        let showHeaderTagButton = userDefaults.object(forKey: Self.showHeaderTagButtonKey) as? Bool ?? true
        let showHeaderUndoButton = userDefaults.object(forKey: Self.showHeaderUndoButtonKey) as? Bool ?? false
        let showHeaderRemoteButton = userDefaults.object(forKey: Self.showHeaderRemoteButtonKey) as? Bool ?? true
        let showHeaderFinderButton = userDefaults.object(forKey: Self.showHeaderFinderButtonKey) as? Bool ?? true
        let showHeaderEditorButton = userDefaults.object(forKey: Self.showHeaderEditorButtonKey) as? Bool ?? true
        let showHeaderTerminalButton = userDefaults.object(forKey: Self.showHeaderTerminalButtonKey) as? Bool ?? true
        let showHeaderSettingsButton = userDefaults.object(forKey: Self.showHeaderSettingsButtonKey) as? Bool ?? false
        let historyBranchFilter = userDefaults.string(forKey: Self.historyBranchFilterKey)
            .flatMap(HistoryBranchFilter.init(storageValue:)) ?? .all
        let historyIncludeRemotes = userDefaults.object(forKey: Self.historyIncludeRemotesKey) as? Bool ?? false
        let autoFetchEnabled = userDefaults.object(forKey: Self.autoFetchEnabledKey) as? Bool ?? false
        let refreshOnAppActive = userDefaults.object(forKey: Self.refreshOnAppActiveKey) as? Bool ?? true
        let fileListMode = userDefaults.string(forKey: Self.fileListModeKey)
            .flatMap(FileListMode.init(rawValue:)) ?? .list
        let fitRepositoryWindowsToScreen = userDefaults.object(
            forKey: Self.fitRepositoryWindowsToScreenKey
        ) as? Bool ?? false
        let alwaysShowRepositoryTabBar = userDefaults.bool(forKey: Self.alwaysShowRepositoryTabBarKey)
        let syncEnabled = userDefaults.object(forKey: Self.settingsSyncEnabledKey) as? Bool ?? false
        let searchFilter = userDefaults.string(forKey: Self.searchFilterKey)
            .flatMap(SearchFilter.init(rawValue:)) ?? .all
        let preferredSearchFileApplicationBundleIdentifier = userDefaults.string(
            forKey: Self.preferredSearchFileApplicationKey
        )
        let diffAppearance = self.diffAppearanceSettingsStore.snapshotValues
        let loadedSnapshot = AppSettingsSnapshot(
            appearance: appearance,
            showToolbarButtonText: showToolbarButtonText,
            showGitFlow: showGitFlow,
            showWorkspaceReflog: showWorkspaceReflog,
            showWorkspacePullRequests: showWorkspacePullRequests,
            showWorkspaceGitLFS: showWorkspaceGitLFS,
            showWorkspaceJira: showIssues,
            showTags: showTags,
            showWorktrees: showWorktrees,
            showSubmodules: showSubmodules,
            showSubtrees: showSubtrees,
            showHeaderBranchButton: showHeaderBranchButton,
            showHeaderMergeButton: showHeaderMergeButton,
            showHeaderStashButton: showHeaderStashButton,
            showHeaderTagButton: showHeaderTagButton,
            showHeaderUndoButton: showHeaderUndoButton,
            showHeaderRemoteButton: showHeaderRemoteButton,
            showHeaderFinderButton: showHeaderFinderButton,
            showHeaderEditorButton: showHeaderEditorButton,
            showHeaderTerminalButton: showHeaderTerminalButton,
            showHeaderSettingsButton: showHeaderSettingsButton,
            historyBranchFilter: historyBranchFilter,
            historyIncludeRemotes: historyIncludeRemotes,
            autoFetchEnabled: autoFetchEnabled,
            refreshOnAppActive: refreshOnAppActive,
            fileListMode: fileListMode,
            diffFontName: diffAppearance.fontName,
            diffFontSize: diffAppearance.fontSize,
            diffAddedBackgroundColor: diffAppearance.addedBackgroundColor,
            diffAddedTextColor: diffAppearance.addedTextColor,
            diffRemovedBackgroundColor: diffAppearance.removedBackgroundColor,
            diffRemovedTextColor: diffAppearance.removedTextColor,
            diffSyntaxHighlighting: self.advancedSettingsStore.diffSyntaxHighlighting
        ).normalizedRepositoryToolbarShortcuts()

        self.appearance = appearance
        self.textSize = textSize
        self.showToolbarButtonText = showToolbarButtonText
        self.showGitFlow = showGitFlow
        self.showWorkspaceReflog = showWorkspaceReflog
        self.showWorkspacePullRequests = showWorkspacePullRequests
        self.showWorkspaceGitLFS = showWorkspaceGitLFS
        self.showIssues = showIssues
        self.showTags = showTags
        self.showWorktrees = showWorktrees
        self.showSubmodules = showSubmodules
        self.showSubtrees = showSubtrees
        self.showHeaderBranchButton = showHeaderBranchButton
        self.showHeaderMergeButton = showHeaderMergeButton
        self.showHeaderStashButton = showHeaderStashButton
        self.showHeaderTagButton = showHeaderTagButton
        self.showHeaderCheckpointButton = userDefaults.object(forKey: Self.showHeaderCheckpointButtonKey) as? Bool ?? true
        self.showHeaderUndoButton = loadedSnapshot.showHeaderUndoButton
        self.showHeaderRemoteButton = loadedSnapshot.showHeaderRemoteButton
        self.showHeaderFinderButton = loadedSnapshot.showHeaderFinderButton
        self.showHeaderEditorButton = loadedSnapshot.showHeaderEditorButton
        self.showHeaderTerminalButton = loadedSnapshot.showHeaderTerminalButton
        self.showHeaderSettingsButton = loadedSnapshot.showHeaderSettingsButton
        self.historyBranchFilter = historyBranchFilter
        self.historyIncludeRemotes = historyIncludeRemotes
        self.autoFetchEnabled = autoFetchEnabled
        self.refreshOnAppActive = refreshOnAppActive
        self.fileListMode = fileListMode
        self.fitRepositoryWindowsToScreen = fitRepositoryWindowsToScreen
        self.alwaysShowRepositoryTabBar = alwaysShowRepositoryTabBar
        self.syncEnabled = syncEnabled
        self.searchFilter = searchFilter
        self.preferredSearchFileApplicationBundleIdentifier = preferredSearchFileApplicationBundleIdentifier
        currentSettingsSnapshot = loadedSnapshot
    }

    var snapshot: AppSettingsSnapshot {
        let diffAppearance = diffAppearanceSettingsStore.snapshotValues
        return AppSettingsSnapshot(
            appearance: appearance,
            showToolbarButtonText: showToolbarButtonText,
            showGitFlow: showGitFlow,
            showWorkspaceReflog: showWorkspaceReflog,
            showWorkspacePullRequests: showWorkspacePullRequests,
            showWorkspaceGitLFS: showWorkspaceGitLFS,
            showWorkspaceJira: showIssues,
            showTags: showTags,
            showWorktrees: showWorktrees,
            showSubmodules: showSubmodules,
            showSubtrees: showSubtrees,
            showHeaderBranchButton: showHeaderBranchButton,
            showHeaderMergeButton: showHeaderMergeButton,
            showHeaderStashButton: showHeaderStashButton,
            showHeaderTagButton: showHeaderTagButton,
            showHeaderUndoButton: showHeaderUndoButton,
            showHeaderRemoteButton: showHeaderRemoteButton,
            showHeaderFinderButton: showHeaderFinderButton,
            showHeaderEditorButton: showHeaderEditorButton,
            showHeaderTerminalButton: showHeaderTerminalButton,
            showHeaderSettingsButton: showHeaderSettingsButton,
            historyBranchFilter: historyBranchFilter,
            historyIncludeRemotes: historyIncludeRemotes,
            autoFetchEnabled: autoFetchEnabled,
            refreshOnAppActive: refreshOnAppActive,
            fileListMode: fileListMode,
            diffFontName: diffAppearance.fontName,
            diffFontSize: diffAppearance.fontSize,
            diffAddedBackgroundColor: diffAppearance.addedBackgroundColor,
            diffAddedTextColor: diffAppearance.addedTextColor,
            diffRemovedBackgroundColor: diffAppearance.removedBackgroundColor,
            diffRemovedTextColor: diffAppearance.removedTextColor,
            diffSyntaxHighlighting: advancedSettingsStore.diffSyntaxHighlighting
        )
    }

    func applyLocalDiffSettings(
        appearance: DiffAppearanceSettingsDraft,
        syntaxHighlighting: Bool
    ) {
        diffAppearanceSettingsStore.apply(appearance)
        advancedSettingsStore.diffSyntaxHighlighting = syntaxHighlighting
        guard !isApplyingSnapshot else { return }
        currentSettingsSnapshot = snapshot
    }

    func apply(_ snapshot: AppSettingsSnapshot) {
        let snapshot = snapshot.normalizedRepositoryToolbarShortcuts()
        isApplyingSnapshot = true
        defer { isApplyingSnapshot = false }
        appearance = snapshot.appearance
        showToolbarButtonText = snapshot.showToolbarButtonText
        showGitFlow = snapshot.showGitFlow
        showWorkspaceReflog = snapshot.showWorkspaceReflog
        showWorkspacePullRequests = snapshot.showWorkspacePullRequests
        showWorkspaceGitLFS = snapshot.showWorkspaceGitLFS
        showIssues = snapshot.showWorkspaceJira
        showTags = snapshot.showTags
        showWorktrees = snapshot.showWorktrees
        showSubmodules = snapshot.showSubmodules
        showSubtrees = snapshot.showSubtrees
        showHeaderBranchButton = snapshot.showHeaderBranchButton
        showHeaderMergeButton = snapshot.showHeaderMergeButton
        showHeaderStashButton = snapshot.showHeaderStashButton
        showHeaderTagButton = snapshot.showHeaderTagButton
        showHeaderUndoButton = snapshot.showHeaderUndoButton
        showHeaderRemoteButton = snapshot.showHeaderRemoteButton
        showHeaderFinderButton = snapshot.showHeaderFinderButton
        showHeaderEditorButton = snapshot.showHeaderEditorButton
        showHeaderTerminalButton = snapshot.showHeaderTerminalButton
        showHeaderSettingsButton = snapshot.showHeaderSettingsButton
        historyBranchFilter = snapshot.historyBranchFilter
        historyIncludeRemotes = snapshot.historyIncludeRemotes
        autoFetchEnabled = snapshot.autoFetchEnabled
        refreshOnAppActive = snapshot.refreshOnAppActive
        fileListMode = snapshot.fileListMode
        diffAppearanceSettingsStore.apply(snapshot)
        advancedSettingsStore.diffSyntaxHighlighting = snapshot.diffSyntaxHighlighting
        currentSettingsSnapshot = snapshot
    }

    var pinnedRepositoryToolbarShortcuts: [RepositoryToolbarShortcut] {
        snapshot.pinnedRepositoryToolbarShortcuts
    }

    @discardableResult
    func setRepositoryToolbarShortcut(
        _ shortcut: RepositoryToolbarShortcut,
        isPinned: Bool
    ) -> Bool {
        if isPinned,
           !isRepositoryToolbarShortcutPinned(shortcut),
           pinnedRepositoryToolbarShortcuts.count >= RepositoryToolbarShortcut.maximumPinnedCount {
            return false
        }

        switch shortcut {
        case .remote: showHeaderRemoteButton = isPinned
        case .finder: showHeaderFinderButton = isPinned
        case .editor: showHeaderEditorButton = isPinned
        case .terminal: showHeaderTerminalButton = isPinned
        }
        return true
    }

    func isRepositoryToolbarShortcutPinned(_ shortcut: RepositoryToolbarShortcut) -> Bool {
        switch shortcut {
        case .remote: showHeaderRemoteButton
        case .finder: showHeaderFinderButton
        case .editor: showHeaderEditorButton
        case .terminal: showHeaderTerminalButton
        }
    }

    func restoreLocalOnlyPreferences() {
        searchFilter = .all
        preferredSearchFileApplicationBundleIdentifier = nil
    }
}
