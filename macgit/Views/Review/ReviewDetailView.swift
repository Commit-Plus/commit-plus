// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The hunks of one or more units in the shared native diff table.
struct ReviewDiffTable<Header: View>: View {
    @ObservedObject private var advancedSettings = AdvancedSettingsStore.shared
    @ObservedObject private var diffAppearance = DiffAppearanceSettingsStore.shared
    let hunks: [DiffHunk]
    let filePath: String
    var focus: DiffTableFocus?
    @ViewBuilder let header: (DiffHunk) -> Header

    var body: some View {
        DiffNativeTable(
            hunks: hunks, textScale: 1,
            syntaxHighlighting: advancedSettings.diffSyntaxHighlighting,
            appearance: diffAppearance,
            fileExtension: SyntaxHighlighter.syntaxIdentifier(forFilePath: filePath),
            selectedLineIDs: [],
            onLineTap: { _, _, _ in },
            lineMenu: { _, _ in NSMenu() },
            focus: focus,
            content: header
        )
    }
}

/// The right side of review mode: the selected file's header and all of its hunks.
struct ReviewDetailView: View {
    @ObservedObject var controller: ReviewController
    var onReject: (String) -> Void

    var body: some View {
        if let file = controller.selectedFile {
            VStack(spacing: 0) {
                ReviewFileHeader(controller: controller, file: file, onReject: onReject)
                Divider()
                diff(for: file)
            }
        } else {
            EmptyStateView(icon: "doc.text", message: "Select a file", detail: "Its changes appear here.")
        }
    }

    @ViewBuilder
    private func diff(for file: ReviewFile) -> some View {
        let hunks = file.units.flatMap(\.displayHunks)
        if hunks.isEmpty {
            placeholder(for: file)
        } else {
            let owners = Dictionary(
                file.units.flatMap { unit in unit.displayHunks.map { ($0.id, unit) } },
                uniquingKeysWith: { first, _ in first }
            )
            let firstHunkOfUnit = Dictionary(
                file.units.compactMap { unit in unit.displayHunks.first.map { ($0.id, unit.id) } },
                uniquingKeysWith: { first, _ in first }
            )
            let focus = controller.selectedUnit
                .flatMap { $0.displayHunks.first?.id }
                .map { DiffTableFocus(token: controller.focusToken, hunkID: $0) }
            ReviewDiffTable(hunks: hunks, filePath: file.path, focus: focus) { hunk in
                if let unit = owners[hunk.id] {
                    ReviewHunkHeader(
                        controller: controller, unit: unit, hunk: hunk,
                        isFirstOfUnit: firstHunkOfUnit[hunk.id] == unit.id
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func placeholder(for file: ReviewFile) -> some View {
        let kind = file.units.first?.wholeFileKind
        switch kind {
        case .binary:
            EmptyStateView(icon: "doc", message: "Binary file changed", detail: kind?.reason)
        case .submodule:
            EmptyStateView(icon: "shippingbox", message: "Submodule changed", detail: kind?.reason)
        case .truncated:
            EmptyStateView(icon: "doc.text", message: "Too large to show", detail: kind?.reason)
        case .some(let kind):
            EmptyStateView(icon: "doc", message: "No text changes", detail: kind.reason)
        case nil:
            EmptyStateView(icon: "doc", message: "No text changes")
        }
    }
}

struct ReviewFileHeader: View {
    @ObservedObject var controller: ReviewController
    let file: ReviewFile
    var onReject: (String) -> Void

    var body: some View {
        let allAccepted = !file.units.isEmpty && file.units.allSatisfy { controller.isAccepted($0) }
        let allReviewed = file.units.allSatisfy { controller.reviewedIDs.contains($0.id) }
        let findings = controller.fileLevelFindings(file.path)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(file.status.letter).font(.caption.monospaced().weight(.bold)).foregroundStyle(file.status.color)
                Text(file.path).font(.headline).lineLimit(1).truncationMode(.middle)
                Text("+\(file.addedCount)").foregroundStyle(.green).font(.callout.monospacedDigit()).fixedSize()
                Text("−\(file.removedCount)").foregroundStyle(.red).font(.callout.monospacedDigit()).fixedSize()
                Spacer(minLength: 4)
                ReviewRiskBadges(findings: findings, limit: 2)
            }
            HStack(spacing: 8) {
                if !controller.isReadOnly {
                    if allAccepted {
                        Button("Unaccept") { Task { await controller.unaccept(file: file.path) } }
                            .buttonStyle(GlassButtonStyle(tint: .secondary, fontSize: 12))
                    } else {
                        Button("Accept") { Task { await controller.accept(file: file.path) } }
                            .buttonStyle(GlassProminentButtonStyle(fontSize: 12))
                    }
                    Button("Reject…") { onReject(file.path) }
                        .buttonStyle(.borderless).foregroundStyle(.red)
                        .disabled(allAccepted)
                        .help(allAccepted ? "Unaccept the file before rejecting it" : "Remove this file's changes from the working tree")
                }
                Toggle("Reviewed", isOn: Binding(
                    get: { allReviewed },
                    set: { value in Task { await controller.setFileReviewed(file.path, reviewed: value) } }
                ))
                .toggleStyle(.checkbox)
                if file.isPartlyStaged {
                    Label("Partly staged", systemImage: "square.dashed").font(.caption).foregroundStyle(.orange)
                        .help("Part of this file is staged in a way hunks cannot split. Accept or unaccept the whole file.")
                }
                Spacer(minLength: 4)
                Button { controller.startAI { await $0.explain(file: file.path) } } label: {
                    Label("Explain", systemImage: "sparkles")
                }
                .buttonStyle(.borderless)
                .disabled(controller.aiUnavailableReason != nil || controller.isAIRunning)
                .help(controller.aiUnavailableReason ?? "Explain this file")
                Button { controller.goToNextUnreviewed() } label: {
                    Label("Next Unreviewed", systemImage: "arrow.down.circle")
                }
                .keyboardShortcut(.downArrow, modifiers: .command)
                .help("Jump to the next change you have not reviewed (⌘↓)")
            }
            .lineLimit(1)
            .controlSize(.regular)
            .disabled(controller.isBusy)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }
}

/// The 32-point header of one hunk. Accept is the only prominent action.
struct ReviewHunkHeader: View {
    @ObservedObject var controller: ReviewController
    let unit: ReviewUnit
    let hunk: DiffHunk
    let isFirstOfUnit: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text(hunk.header)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Text("+\(hunk.addedCount)").foregroundStyle(.green).font(.caption.monospacedDigit()).fixedSize()
            Text("−\(hunk.removedCount)").foregroundStyle(.red).font(.caption.monospacedDigit()).fixedSize()
            Spacer(minLength: 4)
            if isFirstOfUnit {
                if let kind = unit.wholeFileKind {
                    Text(kind.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else {
                    unitControls
                }
            }
        }
        .padding(.horizontal, 10)
        .frame(height: HunkView.headerHeight)
        .background(isSelected ? Color.accentColor.opacity(0.14) : Color.secondary.opacity(0.06))
        .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 0.5) }
        .contentShape(Rectangle())
        .onTapGesture { controller.selectUnit(unit.id) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Change in \(unit.path), \(hunk.header)")
    }

    private var isSelected: Bool { controller.selectedUnitID == unit.id }

    @ViewBuilder
    private var unitControls: some View {
        let accepted = controller.isAccepted(unit)
        ReviewRiskBadges(findings: controller.findings(forUnit: unit.id), limit: 1)
        Toggle("Reviewed", isOn: Binding(
            get: { controller.isReviewed(unit) },
            set: { value in Task { await controller.setReviewed([unit.id], reviewed: value) } }
        ))
        .toggleStyle(.checkbox).font(.caption).fixedSize()
        if !controller.isReadOnly {
            if accepted {
                Button("Unaccept") { Task { await controller.unaccept(unit: unit.id) } }
                    .buttonStyle(GlassButtonStyle(tint: .secondary, fontSize: 10)).pointingHandCursor()
            } else {
                Button("Accept") { Task { await controller.accept(unit: unit.id) } }
                    .buttonStyle(GlassButtonStyle(tint: .accentColor, fontSize: 10)).pointingHandCursor()
                Button("Reject") { Task { await controller.reject(unit: unit.id) } }
                    .buttonStyle(.borderless).font(.system(size: 10, weight: .medium)).foregroundStyle(.red)
                    .pointingHandCursor().help("Remove this change from the working tree. Undo brings it back.")
            }
        }
        Menu {
            Button("Explain This Change") { controller.startAI { await $0.explain(unit: unit.id) } }
                .disabled(controller.aiUnavailableReason != nil || controller.isAIRunning)
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More actions")
    }
}
