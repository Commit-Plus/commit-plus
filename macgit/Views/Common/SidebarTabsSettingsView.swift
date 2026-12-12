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

struct SidebarTabsSettingsView: View {
    @ObservedObject var appState: AppState
    @State private var showingResetConfirmation = false

    var body: some View {
        Form {
            Section {
                SettingsToggleRow(
                    title: "Always show tab bar",
                    detail: "Show the repository tab bar even when a window has only one tab.",
                    isOn: $appState.alwaysShowRepositoryTabBar
                )
            } header: {
                Label("Repository Tabs", systemImage: "macwindow")
            }

            Section {
                SettingsToggleRow(
                    title: "Show Tags",
                    detail: "Include tags as a dedicated section in the repository sidebar.",
                    isOn: $appState.showTags
                )

                SettingsToggleRow(
                    title: "Show Worktrees",
                    detail: "Include worktrees as a dedicated section in the repository sidebar.",
                    isOn: $appState.showWorktrees
                )

                SettingsToggleRow(
                    title: "Show Git Flow",
                    detail: "Include Git Flow in the Workspace section of the repository sidebar.",
                    isOn: $appState.showGitFlow
                )

                SettingsToggleRow(
                    title: "Show Reflog",
                    detail: "Include Reflog in the Workspace section of the repository sidebar.",
                    isOn: $appState.showWorkspaceReflog
                )

                SettingsToggleRow(
                    title: "Show Pull Requests",
                    detail: "Include Pull Requests in the Workspace section of the repository sidebar.",
                    isOn: $appState.showWorkspacePullRequests
                )

                SettingsToggleRow(
                    title: "Show Git LFS",
                    detail: "Include Git LFS in the Workspace section of the repository sidebar.",
                    isOn: $appState.showWorkspaceGitLFS
                )

                SettingsToggleRow(
                    title: "Show submodules",
                    detail: "Include Git submodules as a dedicated section in the repository sidebar.",
                    isOn: $appState.showSubmodules
                )

                SettingsToggleRow(
                    title: "Show subtrees",
                    detail: "Include configured Git subtrees in the repository sidebar.",
                    isOn: $appState.showSubtrees
                )

                SettingsToggleRow(
                    title: "Show Issues",
                    detail: "Include issue trackers such as Jira as a dedicated section in the repository sidebar.",
                    isOn: $appState.showIssues
                )
            } header: {
                Label("Repository Sidebar", systemImage: "sidebar.left")
            }

            Section {
            } footer: {
                SettingsActionRow {
                    Button("Restore Sidebar & Tabs Defaults…") { showingResetConfirmation = true }
                }
                .font(.body)
                .foregroundStyle(.primary)
                .buttonStyle(.bordered)
                .controlSize(.regular)
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Sidebar & Tabs")
        .confirmationDialog(
            "Restore Sidebar & Tabs Defaults?",
            isPresented: $showingResetConfirmation
        ) {
            Button("Restore Defaults", role: .destructive, action: restoreDefaults)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Tab bar and repository sidebar preferences on this page will be reset.")
        }
    }

    private func restoreDefaults() {
        appState.alwaysShowRepositoryTabBar = false
        appState.showGitFlow = true
        appState.showWorkspaceReflog = true
        appState.showWorkspacePullRequests = true
        appState.showWorkspaceGitLFS = true
        appState.showTags = true
        appState.showWorktrees = true
        appState.showSubmodules = false
        appState.showSubtrees = false
        appState.showIssues = true
    }
}
