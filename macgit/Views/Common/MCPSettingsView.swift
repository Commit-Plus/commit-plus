// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

enum MCPServerStatus {
    case running
    case runningInAnotherCopy
    case unavailable
}

struct MCPSettingsView: View {
    @AppStorage(AgentSettings.mcpServerEnabledKey) private var mcpServerEnabled = true
    @AppStorage(AgentSettings.agentChangesAllowedKey) private var agentChangesAllowed = true
    @State private var showingConnectSheet = false

    var body: some View {
        Form {
            Section {
                SettingsToggleRow(
                    title: "MCP server",
                    detail: "Let connected MCP clients inspect repositories, capture checkpoints, and act through Commit+.",
                    isOn: $mcpServerEnabled
                )

                LabeledContent {
                    Label(statusTitle, systemImage: statusImage)
                        .foregroundStyle(.secondary, statusColor)
                } label: {
                    Text("Status")
                    Text("Clients connect directly on this Mac over stdio, so no network port is opened.")
                }

                LabeledContent {
                    Button("Connect a Client…") {
                        showingConnectSheet = true
                    }
                    .buttonStyle(.bordered)
                } label: {
                    Text("Clients")
                    Text("Add Commit+ to Claude Code, Codex and other apps on this Mac.")
                }
            }

            Section {
                SettingsToggleRow(
                    title: "Allow clients to change repositories",
                    detail: "Let connected clients commit changes, restore checkpoints, and undo their own actions. When off, read-only and checkpoint-creation tools remain available.",
                    isOn: $agentChangesAllowed
                )
            } header: {
                Text("Access")
            } footer: {
                Text("Actions performed by connected clients are recorded in each repository's Audit tab.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("MCP")
        .sheet(isPresented: $showingConnectSheet) {
            ConnectMCPClientSheet()
        }
    }

    private var statusTitle: String {
        guard mcpServerEnabled else { return "Off" }
        switch MacgitApplicationDelegate.mcpServerStatus {
        case .running: return "Running (stdio)"
        case .runningInAnotherCopy: return "Running in another copy of Commit+"
        case .unavailable: return "Unavailable. Restart Commit+."
        }
    }

    private var statusImage: String {
        guard mcpServerEnabled else { return "minus.circle.fill" }
        return MacgitApplicationDelegate.mcpServerStatus == .unavailable
            ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private var statusColor: Color {
        guard mcpServerEnabled else { return .secondary }
        return MacgitApplicationDelegate.mcpServerStatus == .unavailable ? .orange : .green
    }
}
