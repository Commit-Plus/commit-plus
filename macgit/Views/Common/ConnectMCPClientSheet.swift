// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Combine
import SwiftUI

@MainActor
final class ConnectMCPClientViewModel: ObservableObject {
    @Published private(set) var clients: [MCPClientState] = []
    @Published private(set) var isLoading = true
    @Published private(set) var busyClients: Set<MCPClientKind> = []
    @Published private(set) var errorsByClient: [MCPClientKind: String] = [:]

    private let installer: MCPClientInstaller

    init(installer: MCPClientInstaller = MCPClientInstaller()) {
        self.installer = installer
    }

    func refresh() async {
        isLoading = clients.isEmpty
        let installer = installer
        let detected = await Task.detached(priority: .userInitiated) {
            installer.detectAll()
        }.value
        // Clients on this Mac first, keeping the usual order otherwise. Later changes keep rows in place.
        clients = detected.filter { $0.status != .notFound } + detected.filter { $0.status == .notFound }
        isLoading = false
    }

    func install(_ kind: MCPClientKind) {
        runAction(for: kind) { installer in
            try await installer.install(kind)
        }
    }

    func update(_ kind: MCPClientKind) {
        runAction(for: kind) { installer in
            try await installer.update(kind)
        }
    }

    func remove(_ kind: MCPClientKind) {
        runAction(for: kind) { installer in
            try await installer.remove(kind)
        }
    }

    private func runAction(
        for kind: MCPClientKind,
        action: @escaping @Sendable (MCPClientInstaller) async throws -> Void
    ) {
        guard !busyClients.contains(kind) else { return }
        busyClients.insert(kind)
        errorsByClient[kind] = nil
        let installer = installer

        Task { @MainActor in
            defer { busyClients.remove(kind) }
            do {
                try await action(installer)
                let updated = await Task.detached(priority: .userInitiated) {
                    installer.detectAll()
                }.value
                clients = clients.map { current in
                    updated.first { $0.kind == current.kind } ?? current
                }
            } catch {
                errorsByClient[kind] = error.localizedDescription
            }
        }
    }
}

struct ConnectMCPClientSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: ConnectMCPClientViewModel
    @State private var selectedKind: MCPClientKind?
    @State private var copiedText: String?

    init(installer: MCPClientInstaller = MCPClientInstaller()) {
        _model = StateObject(wrappedValue: ConnectMCPClientViewModel(installer: installer))
    }

    private var selectedClient: MCPClientState? {
        guard let selectedKind else { return nil }
        return model.clients.first { $0.kind == selectedKind }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            clientListSection
            Divider()
            manualSettingsPane
            Divider()
            footer
        }
        .frame(width: 660, height: 700)
        .task {
            await model.refresh()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Connect a Client")
                .font(.title3.weight(.semibold))
            Text("Install adds Commit+ to a client on this Mac. Select a client to see its settings and set it up by hand.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
    }

    private var clientListSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("On This Mac")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 20)
                .padding(.top, 12)

            if model.isLoading {
                ProgressView("Checking installed clients…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.clients, selection: $selectedKind) { state in
                    MCPClientRow(
                        state: state,
                        isBusy: model.busyClients.contains(state.kind),
                        errorMessage: model.errorsByClient[state.kind],
                        onInstall: {
                            selectedKind = state.kind
                            model.install(state.kind)
                        },
                        onUpdate: {
                            selectedKind = state.kind
                            model.update(state.kind)
                        },
                        onRemove: {
                            selectedKind = state.kind
                            model.remove(state.kind)
                        }
                    )
                    .tag(state.kind)
                }
                .listStyle(.inset)
            }
        }
        .frame(minHeight: 250, maxHeight: .infinity)
    }

    private var manualSettingsPane: some View {
        Group {
            if let client = selectedClient {
                let setup = client.manualSetup
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(setup.note)
                            .foregroundStyle(.secondary)

                        HStack(spacing: 8) {
                            Text("Settings file")
                            Text((setup.settingsFileURL.path as NSString).abbreviatingWithTildeInPath)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Show in Finder") {
                                showInFinder(setup.settingsFileURL)
                            }
                            .controlSize(.small)
                        }

                        codeBlock(title: "Configuration", text: setup.configuration)
                        if let command = setup.command {
                            codeBlock(title: "Or run this command", text: command)
                        }
                    }
                    .font(.callout)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(client.kind)
            } else {
                Text("Select a client to see how Commit+ connects to it.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: 280)
    }

    private func codeBlock(title: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.callout.weight(.semibold))
            HStack(alignment: .top, spacing: 8) {
                Text(text)
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                Button {
                    copyToPasteboard(text)
                } label: {
                    Image(systemName: copiedText == text ? "checkmark" : "doc.on.doc")
                        .frame(width: 16, height: 16)
                }
                .help("Copy")
                .accessibilityLabel("Copy \(title)")
            }
        }
    }

    /// Falls back to the nearest existing folder when the client has no settings file yet.
    private func showInFinder(_ fileURL: URL) {
        var url = fileURL
        while !FileManager.default.fileExists(atPath: url.path), url.path != "/" {
            url.deleteLastPathComponent()
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    private var footer: some View {
        HStack {
            Spacer()
            Button("Done") {
                dismiss()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copiedText = text
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            if copiedText == text {
                copiedText = nil
            }
        }
    }
}

private struct MCPClientRow: View {
    let state: MCPClientState
    let isBusy: Bool
    let errorMessage: String?
    let onInstall: () -> Void
    let onUpdate: () -> Void
    let onRemove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                clientIcon
                    .frame(width: 22, height: 22)

                VStack(alignment: .leading, spacing: 1) {
                    Text(state.kind.displayName)
                        .font(.body.weight(.medium))
                    Text(state.kind.configurationDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                trailingControl
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 32)
            }
        }
        .padding(.vertical, 4)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 32 }
    }

    @ViewBuilder
    private var clientIcon: some View {
        if let assetName = state.kind.logoAssetName {
            Image(assetName)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: state.kind.systemImage)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var trailingControl: some View {
        if isBusy {
            ProgressView()
                .controlSize(.small)
        } else {
            switch state.status {
            case .notFound:
                Text("Not found")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            case .notInstalled:
                Button("Install", action: onInstall)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            case .outdated:
                HStack(spacing: 6) {
                    Button("Update", action: onUpdate)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    Button("Remove", action: onRemove)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            case .installed:
                HStack(spacing: 8) {
                    Label("Installed", systemImage: "checkmark.circle.fill")
                        .font(.callout)
                        .foregroundStyle(.green)
                    Button("Remove", action: onRemove)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .controlSize(.small)
                }
            }
        }
    }
}
