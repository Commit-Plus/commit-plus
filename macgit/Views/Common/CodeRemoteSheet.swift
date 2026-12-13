// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import SwiftUI

extension Color {
    /// Code Remote's clay accent.
    static let codeRemoteClay = Color(red: 201 / 255, green: 100 / 255, blue: 66 / 255)
}

private enum CodeRemoteTab: CaseIterable {
    case files, agents, git, terminal, ports

    var title: String {
        switch self {
        case .files: "Files"
        case .agents: "Agents"
        case .git: "Git"
        case .terminal: "Terminal"
        case .ports: "Ports"
        }
    }

    var feature: String {
        switch self {
        case .files: "Browse files"
        case .agents: "Manage AI agents"
        case .git: "Manage Git"
        case .terminal: "Use a real terminal"
        case .ports: "Forward local ports"
        }
    }

    var icon: Image {
        switch self {
        case .files: Image(systemName: "folder.fill")
        case .agents: Image(systemName: "sparkles")
        case .git: Image("coderemote-git")
        case .terminal: Image(systemName: "terminal.fill")
        case .ports: Image(systemName: "network")
        }
    }
}

private enum CodeRemoteStage: Equatable {
    case starting
    case scanning
    case paired
    case app(CodeRemoteTab)
}

/// Introduces Code Remote with a looping demo: start the agent, scan, then use the app.
struct CodeRemoteSheet: View {
    private static let command = "npx coderemote up"

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var stage: CodeRemoteStage = .starting
    @State private var typedCount = 0
    @State private var outputLines = 0
    /// A feature the user chose; the demo stops playing and stays on it.
    @State private var pinnedTab: CodeRemoteTab?

    var body: some View {
        VStack(spacing: 18) {
            header
            HStack(alignment: .center, spacing: 20) {
                terminal
                phone
            }
            features
            actions
        }
        .padding(24)
        .frame(width: 660)
        .task(id: pinnedTab) { await play() }
    }

    private var header: some View {
        VStack(spacing: 4) {
            Text("Code Remote")
                .font(.title)
                .bold()
            Text("Your computer, from your iPhone. One command, then scan to pair.")
                .foregroundStyle(.secondary)
        }
    }

    // MARK: - Terminal

    private var terminal: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .yellow, .green], id: \.self) { color in
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Spacer()
                Button("Copy Command", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(Self.command, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .foregroundStyle(.white.opacity(0.6))
                .help("Copy npx coderemote up")
            }
            .padding(10)

            VStack(alignment: .leading, spacing: 7) {
                (Text("$ ").foregroundStyle(Color.codeRemoteClay)
                    + Text(Self.command.prefix(typedCount))
                    + Text(stage == .starting && outputLines == 0 ? "▍" : ""))
                outputLine("✓ Agent started", at: 1)
                outputLine("✓ Secure tunnel ready", at: 2)
                if outputLines >= 3 {
                    VStack(spacing: 6) {
                        Image("coderemote-qr")
                            .resizable()
                            .interpolation(.none)
                            .foregroundStyle(.black)
                            .frame(width: 104, height: 104)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 6))
                        Text("Scan with Code Remote")
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 6)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                }
                Spacer(minLength: 0)
            }
            .font(.system(size: 12, design: .monospaced))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }
        .frame(width: 330, height: 260)
        .background(Color(red: 0.08, green: 0.08, blue: 0.075), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }

    private func outputLine(_ text: String, at line: Int) -> some View {
        Text(text)
            .foregroundStyle(.green)
            .opacity(outputLines >= line ? 1 : 0)
    }

    // MARK: - Phone

    private var phone: some View {
        VStack(spacing: 0) {
            HStack {
                Text("9:41").bold()
                Spacer()
                Capsule().fill(.black).frame(width: 56, height: 16)
                Spacer()
                Image(systemName: "battery.75percent")
            }
            .font(.system(size: 9))
            .padding(.horizontal, 16)
            .padding(.top, 9)

            Group {
                switch stage {
                case .starting: waiting
                case .scanning: scanner
                case .paired: paired
                case .app(let tab): appScreen(tab)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        }
        .frame(width: 204, height: 390)
        .background(Color(red: 0.95, green: 0.95, blue: 0.97))
        .foregroundStyle(.black)
        .environment(\.colorScheme, .light)
        .clipShape(RoundedRectangle(cornerRadius: 30))
        .overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(Color.black.opacity(0.85), lineWidth: 4))
        .accessibilityHidden(true)
    }

    private var waiting: some View {
        VStack(spacing: 10) {
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 40))
                .foregroundStyle(Color.codeRemoteClay)
            Text("Waiting to pair…").font(.system(size: 11))
        }
    }

    private var scanner: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14).fill(.black.opacity(0.88))
                Image("coderemote-qr")
                    .resizable()
                    .interpolation(.none)
                    .foregroundStyle(.white)
                    .frame(width: 92, height: 92)
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.codeRemoteClay, lineWidth: 3)
                    .frame(width: 112, height: 112)
                ScanLine().frame(width: 104, height: 100)
            }
            .frame(width: 160, height: 160)
            Text("Scanning…").font(.system(size: 11))
        }
    }

    private var paired: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 46))
                .foregroundStyle(.green)
            Text("Paired").font(.system(size: 13, weight: .semibold))
        }
    }

    private func appScreen(_ tab: CodeRemoteTab) -> some View {
        VStack(spacing: 8) {
            Text(tab == .files ? "my-app" : tab.title)
                .font(.system(size: 13, weight: .semibold))
                .padding(.top, 10)
            screenContent(tab)
                .padding(.horizontal, 10)
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                ForEach(CodeRemoteTab.allCases, id: \.self) { item in
                    VStack(spacing: 3) {
                        item.icon.font(.system(size: 13)).frame(height: 15)
                        Text(item.title).font(.system(size: 7, weight: .medium))
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundStyle(item == tab ? Color.codeRemoteClay : .black)
                    .padding(.vertical, 5)
                    .background(item == tab ? Color.black.opacity(0.07) : .clear, in: Capsule())
                }
            }
            .padding(4)
            .background(.white, in: Capsule())
            .shadow(color: .black.opacity(0.08), radius: 5, y: 2)
            .padding(.horizontal, 8)
            .padding(.bottom, 10)
        }
    }

    @ViewBuilder
    private func screenContent(_ tab: CodeRemoteTab) -> some View {
        switch tab {
        case .files:
            phoneCard {
                phoneRow(Image(systemName: "folder.fill"), "src", "2 hours ago")
                phoneRow(Image(systemName: "folder.fill"), "public", "yesterday")
                phoneRow(Image(systemName: "folder.fill"), "tests", "3 days ago")
                phoneRow(Image(systemName: "doc"), "package.json", "1 kB")
                phoneRow(Image(systemName: "doc"), "README.md", "4 kB")
            }
        case .agents:
            phoneCard {
                phoneRow(Image(systemName: "sparkles"), "Claude Code", "Working on login page…")
                phoneRow(Image(systemName: "sparkles"), "Codex", "Done · 4 files changed")
            }
            Text("Approve running npm test?")
                .font(.system(size: 10))
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.white, in: RoundedRectangle(cornerRadius: 10))
            Text("Approve")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Color.codeRemoteClay, in: Capsule())
        case .git:
            phoneCard {
                phoneRow(Image("coderemote-git"), "main", "origin/main · Up to date")
            }
            phoneCard {
                phoneRow(Image(systemName: "swift"), "LoginView.swift", "Modified")
                phoneRow(Image(systemName: "doc"), "README.md", "Modified")
            }
            Text("Stage All")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(Color.codeRemoteClay)
        case .terminal:
            Text("$ npm run dev\n\n▲ ready on\n  localhost:3000\n\n✓ compiled in 1.2s\n$ ▍")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white)
                .padding(10)
                .frame(maxWidth: .infinity, minHeight: 230, alignment: .topLeading)
                .background(.black, in: RoundedRectangle(cornerRadius: 10))
        case .ports:
            phoneCard {
                phoneRow(Image(systemName: "network"), "localhost:3000", "Forwarded · Open")
                phoneRow(Image(systemName: "network"), "localhost:5173", "Forwarded · Open")
                phoneRow(Image(systemName: "network"), "localhost:8000", "Tap to forward")
            }
        }
    }

    private func phoneCard(@ViewBuilder content: () -> some View) -> some View {
        VStack(spacing: 0, content: content)
            .background(.white, in: RoundedRectangle(cornerRadius: 12))
    }

    private func phoneRow(_ icon: Image, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 8) {
            icon
                .font(.system(size: 13))
                .foregroundStyle(Color.codeRemoteClay)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: 10, weight: .medium))
                Text(detail).font(.system(size: 8)).foregroundStyle(.gray)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Features and actions

    private var features: some View {
        HStack(spacing: 8) {
            ForEach(CodeRemoteTab.allCases, id: \.self) { tab in
                let isShown = stage == .app(tab)
                Button {
                    pinnedTab = tab
                } label: {
                    VStack(spacing: 5) {
                        tab.icon.font(.title3).frame(height: 20)
                        Text(tab.feature)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .padding(.horizontal, 4)
                    .foregroundStyle(isShown ? Color.codeRemoteClay : .primary)
                    .background(
                        isShown ? AnyShapeStyle(Color.codeRemoteClay.opacity(0.12)) : AnyShapeStyle(.quaternary.opacity(0.5)),
                        in: RoundedRectangle(cornerRadius: 10)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isShown ? .isSelected : [])
            }
        }
    }

    private var actions: some View {
        HStack {
            Text("End-to-end encrypted. No SSH keys or VPN.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Close", role: .cancel) { dismiss() }
                .keyboardShortcut(.cancelAction)
            Button("Get Code Remote") {
                CodeRemoteOfferSchedule.shared.didOpen()
                if let url = URL(string: CommitPlusWebConfiguration.codeRemoteAddress) { openURL(url) }
                dismiss()
            }
            .buttonStyle(.borderedProminent)
            .tint(.codeRemoteClay)
            .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: - Demo

    private func play() async {
        if let pinnedTab {
            show(.app(pinnedTab))
            return
        }
        if reduceMotion {
            show(.app(.files))
            return
        }
        do {
            while true {
                stage = .starting
                typedCount = 0
                outputLines = 0
                for count in 1...Self.command.count {
                    try await Task.sleep(for: .milliseconds(60))
                    typedCount = count
                }
                for line in 1...3 {
                    try await Task.sleep(for: .milliseconds(500))
                    withAnimation(.spring) { outputLines = line }
                }
                withAnimation { stage = .scanning }
                try await Task.sleep(for: .seconds(2.4))
                withAnimation(.spring) { stage = .paired }
                try await Task.sleep(for: .seconds(1.2))
                for tab in CodeRemoteTab.allCases {
                    withAnimation { stage = .app(tab) }
                    try await Task.sleep(for: .seconds(2))
                }
            }
        } catch {
            // Cancelled: the sheet closed or the user chose a feature.
        }
    }

    /// The finished terminal beside one app screen, without animating up to it.
    private func show(_ target: CodeRemoteStage) {
        typedCount = Self.command.count
        outputLines = 3
        withAnimation { stage = target }
    }
}

private struct ScanLine: View {
    @State private var atBottom = false

    var body: some View {
        GeometryReader { geometry in
            Rectangle()
                .fill(Color.codeRemoteClay)
                .frame(height: 2)
                .shadow(color: .codeRemoteClay, radius: 5)
                .offset(y: atBottom ? geometry.size.height : 0)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { atBottom = true }
        }
    }
}
