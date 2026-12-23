// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Split into Commits: plan the commits on the left, see the selected change on the right.
struct ReviewSplitView: View {
    @ObservedObject var controller: ReviewController
    var onCreate: () -> Void
    var onReplace: (ReviewView.PlanReplacement) -> Void

    @State private var selection: Set<String> = []
    @State private var collapsed: Set<UUID> = []

    private static let unassignedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            HSplitView {
                planList.frame(minWidth: 320, idealWidth: 380, maxWidth: 520)
                detail.frame(minWidth: 400, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { controller.startPlanIfNeeded() }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button { onReplace(.suggest) } label: { Label("Suggest with AI", systemImage: "sparkles") }
                .disabled(controller.aiUnavailableReason != nil || controller.isAIRunning)
                .help(controller.aiUnavailableReason ?? "Let AI propose the commits")
            Button { onReplace(.kind) } label: { Label("Group by Kind", systemImage: "square.stack.3d.up") }
                .help("Group changes by what they touch: formatting, tests, dependencies and so on")
            Button { controller.addGroup() } label: { Label("Add Commit", systemImage: "plus") }
            Button { controller.startAI { await $0.writeMessages() } } label: { Label("Write Messages", systemImage: "text.badge.plus") }
                .disabled(controller.aiUnavailableReason != nil || controller.isAIRunning)
                .help(controller.aiUnavailableReason ?? "Let AI write the empty messages")
            Spacer(minLength: 8)
            Toggle("Skip hooks", isOn: $controller.skipHooks)
                .toggleStyle(.checkbox)
                .help("Commit without running pre-commit and commit-msg hooks")
            Button(createTitle, action: onCreate)
                .buttonStyle(GlassProminentButtonStyle(fontSize: 12))
                .disabled(controller.splitSummary.commitCount == 0 || controller.isBusy)
                .pointingHandCursor()
        }
        .lineLimit(1)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private var createTitle: String {
        let count = controller.splitSummary.commitCount
        return "Create \(count) Commit\(count == 1 ? "" : "s")"
    }

    // MARK: Plan

    private var planList: some View {
        List(selection: $selection) {
            ForEach(Array(controller.groups.enumerated()), id: \.element.id) { index, group in
                Section {
                    if !collapsed.contains(group.id) {
                        ForEach(group.unitIDs, id: \.self) { unitRow($0) }
                    }
                } header: {
                    ReviewGroupHeader(
                        controller: controller, group: group, index: index,
                        isCollapsed: collapsed.contains(group.id),
                        toggle: { toggle(group.id) }
                    )
                    .dropDestination(for: String.self) { ids, _ in drop(ids, onto: group.id) }
                }
            }
            Section {
                if !collapsed.contains(Self.unassignedID) {
                    ForEach(controller.unassignedUnitIDs, id: \.self) { unitRow($0) }
                }
            } header: {
                HStack {
                    Button { toggle(Self.unassignedID) } label: {
                        Image(systemName: collapsed.contains(Self.unassignedID) ? "chevron.right" : "chevron.down").frame(width: 12)
                    }
                    .buttonStyle(.plain).pointingHandCursor()
                    Text("Unassigned").font(.headline)
                    Text("\(controller.unassignedUnitIDs.count)").foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                }
                .help("Unassigned changes stay in your files and are not committed")
                .dropDestination(for: String.self) { ids, _ in drop(ids, onto: nil) }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selection) { _, new in
            if new.count == 1, let id = new.first { controller.selectUnit(id) }
        }
    }

    private func toggle(_ id: UUID) {
        if collapsed.contains(id) { collapsed.remove(id) } else { collapsed.insert(id) }
    }

    private func drop(_ ids: [String], onto group: UUID?) -> Bool {
        let moving = ids.count == 1 && selection.contains(ids[0]) ? Array(selection) : ids
        controller.move(units: moving, to: group)
        return true
    }

    @ViewBuilder
    private func unitRow(_ id: String) -> some View {
        if let unit = controller.unit(id) {
            HStack(spacing: 6) {
                Text((unit.path as NSString).lastPathComponent).lineLimit(1).truncationMode(.middle)
                Text(unit.hunkPatch.map { "@@ \($0.newStart)" } ?? (unit.wholeFileKind?.rawValue ?? ""))
                    .font(.caption.monospaced()).foregroundStyle(.tertiary).lineLimit(1).fixedSize()
                Spacer(minLength: 4)
                if ReviewRiskEvaluator.highestSeverity(of: controller.findings(forUnit: id)) != nil {
                    Image(systemName: "exclamationmark.triangle.fill").imageScale(.small).foregroundStyle(.orange)
                }
                Text("+\(unit.addedCount)").foregroundStyle(.green).fixedSize()
                Text("−\(unit.removedCount)").foregroundStyle(.red).fixedSize()
            }
            .font(.callout).frame(height: 22)
            .tag(id)
            .help(unit.path)
            .draggable(id)
            .contextMenu { moveMenu(for: id) }
        }
    }

    @ViewBuilder
    private func moveMenu(for id: String) -> some View {
        let ids = selection.contains(id) ? Array(selection) : [id]
        Menu("Move to") {
            ForEach(Array(controller.groups.enumerated()), id: \.element.id) { index, group in
                Button("Commit \(index + 1)\(subject(group).isEmpty ? "" : ": \(subject(group))")") {
                    controller.move(units: ids, to: group.id)
                }
            }
            Button("New Commit") {
                let newID = controller.addGroup()
                controller.move(units: ids, to: newID)
            }
            Divider()
            Button("Unassigned") { controller.move(units: ids, to: nil) }
        }
    }

    private func subject(_ group: ReviewController.SplitGroupDraft) -> String {
        CommitMessageDraft(message: group.message).subject
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        if let unit = controller.selectedUnit, !unit.displayHunks.isEmpty {
            VStack(spacing: 0) {
                HStack {
                    Text(unit.path).font(.headline).lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                ReviewDiffTable(hunks: unit.displayHunks, filePath: unit.path) { hunk in
                    HStack(spacing: 8) {
                        Text(hunk.header).font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(.secondary).lineLimit(1)
                        Text("+\(hunk.addedCount)").foregroundStyle(.green).font(.caption.monospacedDigit())
                        Text("−\(hunk.removedCount)").foregroundStyle(.red).font(.caption.monospacedDigit())
                        Spacer()
                        if let kind = unit.wholeFileKind {
                            Text(kind.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 10)
                    .frame(height: HunkView.headerHeight)
                    .background(Color.secondary.opacity(0.06))
                }
            }
        } else if let unit = controller.selectedUnit {
            EmptyStateView(icon: "doc", message: "No text to show", detail: unit.wholeFileKind?.reason)
        } else {
            EmptyStateView(icon: "rectangle.stack", message: "Select a change", detail: "Choose a change to see its diff.")
        }
    }
}

/// A commit in the plan: subject, optional body, order and delete.
struct ReviewGroupHeader: View {
    @ObservedObject var controller: ReviewController
    let group: ReviewController.SplitGroupDraft
    let index: Int
    let isCollapsed: Bool
    var toggle: () -> Void

    @State private var subject = ""
    @State private var messageBody = ""
    @State private var showsBody = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Button(action: toggle) {
                    Image(systemName: isCollapsed ? "chevron.right" : "chevron.down").frame(width: 12)
                }
                .buttonStyle(.plain).pointingHandCursor().accessibilityLabel(isCollapsed ? "Expand commit" : "Collapse commit")
                Text("\(index + 1)").font(.caption.monospacedDigit().weight(.bold)).foregroundStyle(.secondary)
                TextField("Commit message", text: $subject)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("Subject of commit \(index + 1)")
                Text("\(group.unitIDs.count)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("\(group.unitIDs.count) change\(group.unitIDs.count == 1 ? "" : "s")")
                Button { controller.moveGroup(group.id, by: -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(index == 0).help("Move up")
                Button { controller.moveGroup(group.id, by: 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(index == controller.groups.count - 1).help("Move down")
                Button { controller.deleteGroup(group.id) } label: { Image(systemName: "trash") }
                    .help("Delete this commit; its changes become unassigned")
            }
            .buttonStyle(.borderless)
            DisclosureGroup("Message body", isExpanded: $showsBody) {
                TextEditor(text: $messageBody)
                    .font(.callout).frame(height: 56).scrollContentBackground(.hidden)
                    .padding(3).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
                    .accessibilityLabel("Body of commit \(index + 1)")
            }
            .font(.caption)
        }
        .padding(.vertical, 3)
        .onAppear { load(group.message) }
        .onChange(of: group.message) { _, new in if new != joined { load(new) } }
        .onChange(of: subject) { _, _ in push() }
        .onChange(of: messageBody) { _, _ in push() }
    }

    private var joined: String { messageBody.isEmpty ? subject : subject + "\n\n" + messageBody }

    private func push() { controller.setMessage(joined, for: group.id) }

    private func load(_ message: String) {
        let parts = message.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        subject = parts.first.map(String.init) ?? ""
        messageBody = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .newlines) : ""
        if !messageBody.isEmpty { showsBody = true }
    }
}
