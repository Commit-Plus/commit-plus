// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct GitLFSRuntimeSection: View {
    @State private var runtime = GitLFSRuntimeController.shared

    var body: some View {
        Section {
            Picker("Git LFS Runtime", selection: preference) {
                ForEach(GitRuntimePreference.allCases) { preference in
                    Text(preference == .automatic ? "Automatic" : preference == .system ? "System" : "Embedded")
                        .tag(preference)
                        .selectionDisabled(preference == .embedded && runtime.status?.embeddedRuntime == nil)
                }
            }
            .pickerStyle(.menu)
            .disabled(runtime.isInstalling)
            if let active = runtime.status?.activeRuntime {
                LabeledContent("Active Git LFS", value: active.version)
                Text(active.executableURL.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            } else {
                Label("Git LFS is not available", systemImage: "arrow.down.circle")
            }
            if runtime.status?.embeddedRuntime == nil {
                SettingsActionRow {
                    GitLFSDownloadControls(runtime: runtime)
                }
            }
            if let error = runtime.error { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            SettingsActionRow {
                Button("Refresh Git LFS Information", systemImage: "arrow.clockwise") {
                    Task { await runtime.refresh() }
                }
                .disabled(runtime.isInstalling)
            }
        } header: {
            Label("Git LFS Installation", systemImage: "externaldrive")
        } footer: {
            Text("Automatic uses System Git LFS when available, otherwise Embedded Git LFS. This choice is independent of Git Runtime and is stored only on this Mac.")
        }
        .task { await runtime.refresh() }
    }

    private var preference: Binding<GitRuntimePreference> {
        Binding(
            get: { runtime.status?.preference ?? .automatic },
            set: { preference in Task { await runtime.select(preference) } }
        )
    }
}
