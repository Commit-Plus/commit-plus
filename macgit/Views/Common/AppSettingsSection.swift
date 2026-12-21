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

enum AppSettingsSection: String, CaseIterable, Identifiable {
    case general
    case appearance
    case sidebarTabs
    case diff
    case git
    case license
    case account
    case integrations
    case notifications
    case customActions
    case aiProviders
    case mcp
    case update
    case advanced

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .sidebarTabs: "Sidebar & Tabs"
        case .diff: "Diff"
        case .git: "Git"
        case .license: "License"
        case .account: "Account"
        case .integrations: "Integrations"
        case .notifications: "Notifications"
        case .customActions: "Custom Actions"
        case .aiProviders: "AI"
        case .mcp: "MCP"
        case .update: "Update"
        case .advanced: "Advanced"
        }
    }

    var systemImage: String {
        switch self {
        case .general: "gearshape"
        case .appearance: "paintbrush"
        case .sidebarTabs: "sidebar.left"
        case .diff: "plusminus"
        case .git: "point.3.connected.trianglepath.dotted"
        case .license: "key"
        case .account: "person.crop.circle"
        case .integrations: "puzzlepiece.extension"
        case .notifications: "bell"
        case .customActions: "terminal"
        case .aiProviders: "sparkles"
        case .mcp: "cpu"
        case .update: "arrow.triangle.2.circlepath"
        case .advanced: "wrench.and.screwdriver"
        }
    }

    var detail: String {
        switch self {
        case .general:
            "Configure the default behavior of Commit+."
        case .appearance:
            "Customize how Commit+ looks and presents repository information."
        case .sidebarTabs:
            "Choose what the repository sidebar shows and when the tab bar appears."
        case .diff:
            "Customize the font and colors used to display code changes."
        case .git:
            "Connect Git provider accounts and configure the Git runtime, credentials, SSH keys, and global Git behavior."
        case .license:
            "Activate and manage your Commit+ Pro Lifetime license."
        case .account:
            "Manage your Commit+ account, plan, and settings sync."
        case .integrations:
            "Connect Commit+ with external tools and services."
        case .notifications:
            "Choose which events show macOS notifications."
        case .customActions:
            "Configure reusable repository, file, and commit actions."
        case .aiProviders:
            "Configure AI providers for commit-message generation."
        case .mcp:
            "Connect MCP clients such as Claude Code, Codex, Cursor, and Visual Studio Code to Commit+."
        case .update:
            "View version information and check for Commit+ updates."
        case .advanced:
            "Configure advanced options for troubleshooting and power users."
        }
    }
}

extension AppSettingsSection {
    /// Sidebar order, one array per visually separated group.
    static let sidebarGroups: [[AppSettingsSection]] = [
        [.general, .appearance, .sidebarTabs, .diff, .notifications],
        [.git, .integrations, .customActions, .aiProviders, .mcp],
        [.update, .advanced],
        [.license, .account],
    ]

    static func sidebarGroups(matching query: String, licensingAvailable: Bool) -> [[AppSettingsSection]] {
        let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return sidebarGroups.compactMap { group in
            let matches = group.filter { section in
                (licensingAvailable || section != .license)
                    && (query.isEmpty
                        || section.title.localizedStandardContains(query)
                        || section.detail.localizedStandardContains(query))
            }
            return matches.isEmpty ? nil : matches
        }
    }
}

/// Back and forward navigation between settings panes.
struct AppSettingsHistory {
    private(set) var current: AppSettingsSection
    private var backStack: [AppSettingsSection] = []
    private var forwardStack: [AppSettingsSection] = []

    init(current: AppSettingsSection) {
        self.current = current
    }

    var canGoBack: Bool { !backStack.isEmpty }
    var canGoForward: Bool { !forwardStack.isEmpty }

    mutating func visit(_ section: AppSettingsSection) {
        guard section != current else { return }
        backStack.append(current)
        forwardStack = []
        current = section
    }

    mutating func goBack() -> AppSettingsSection? {
        guard let section = backStack.popLast() else { return nil }
        forwardStack.append(current)
        current = section
        return section
    }

    mutating func goForward() -> AppSettingsSection? {
        guard let section = forwardStack.popLast() else { return nil }
        backStack.append(current)
        current = section
        return section
    }
}

extension Notification.Name {
    static let showAppSettings = Notification.Name("showAppSettings")
}
