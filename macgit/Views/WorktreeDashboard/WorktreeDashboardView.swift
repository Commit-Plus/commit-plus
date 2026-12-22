// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The Worktree Dashboard window content. Presentation only: all work goes through the controller.
struct WorktreeDashboardView: View {
    @ObservedObject var controller: WorktreeDashboardController
    @ObservedObject var undoManager: GitUndoManager
    var performGitUndo: (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void = { _, _ in }
    var openWorktreeWindow: (URL) -> Void = { _ in }

    @State private var pendingLand: PendingLand?
    @State private var squashRow: WorktreeDashboardRow?
    @State private var cherryPickRow: WorktreeDashboardRow?
    @State private var discardRow: WorktreeDashboardRow?
    @State private var previewRow: WorktreeDashboardRow?
    @State private var discardPreview: WorktreeDiscardPreview?
    @State private var showingPreviewResult = false

    struct PendingLand: Identifiable {
        let id = UUID()
        let kind: WorktreeLandKind
        let row: WorktreeDashboardRow
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let banner = controller.banner { bannerView(banner) }
            Divider()
            if controller.rows.isEmpty {
                if controller.isLoading {
                    ProgressView("Loading worktrees…").frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(icon: "square.stack.3d.up", message: "No worktrees", detail: "Create a worktree from the sidebar to see it here.")
                }
            } else {
                VSplitView {
                    worktreeTable.frame(minHeight: 160, idealHeight: 240)
                    detailPane.frame(minHeight: 220)
                }
            }
        }
        .task { await controller.loadBaseChoices() }
        .confirmationDialog(
            landTitle, isPresented: Binding(get: { pendingLand != nil }, set: { if !$0 { pendingLand = nil } }),
            titleVisibility: .visible, presenting: pendingLand
        ) { pending in
            Button(landButton(pending.kind)) {
                Task { await controller.land(pending.kind, row: pending.row) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { pending in
            Text(landMessage(pending))
        }
        .confirmationDialog(
            "Discard worktree?", isPresented: Binding(get: { discardRow != nil }, set: { if !$0 { discardRow = nil } }),
            titleVisibility: .visible, presenting: discardRow
        ) { row in
            Button("Discard and Delete Branch", role: .destructive) {
                Task { await controller.discard(row: row) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text(discardMessage(row))
        }
        .sheet(item: $squashRow) { row in
            WorktreeSquashSheet(controller: controller, row: row)
        }
        .sheet(item: $cherryPickRow) { row in
            WorktreeCherryPickSheet(controller: controller, row: row)
        }
        .sheet(item: $previewRow) { row in
            WorktreeConflictPreviewSheet(controller: controller, row: row)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            Label("Worktree Dashboard", systemImage: "square.stack.3d.up").font(.headline)
            Text(controller.repositoryURL.lastPathComponent).foregroundStyle(.secondary)
            Spacer()
            if controller.isBusy || controller.isLoading { ProgressView().controlSize(.small) }
            Button { performGitUndo(.undo, controller.showUndoResult) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!undoManager.canUndo).help(undoManager.undoTitle)
            Button { performGitUndo(.redo, controller.showUndoResult) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!undoManager.canRedo).help(undoManager.redoTitle)
            Button { Task { await controller.reload() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func bannerView(_ banner: WorktreeDashboardController.Banner) -> some View {
        let (text, color, icon): (String, Color, String) = {
            switch banner {
            case .info(let text): (text, .green, "checkmark.circle.fill")
            case .error(let text): (text, .orange, "exclamationmark.triangle.fill")
            }
        }()
        return HStack {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.callout).textSelection(.enabled)
            Spacer()
            Button { controller.banner = nil } label: { Image(systemName: "xmark") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(color.opacity(0.12))
    }

    // MARK: Table

    private var worktreeTable: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Worktree").frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
                Text("Base").frame(width: 110, alignment: .leading)
                Text("Ahead/Behind").frame(width: 90, alignment: .leading)
                Text("Files").frame(width: 50, alignment: .trailing)
                Text("+/−").frame(width: 90, alignment: .trailing)
                Text("Modified").frame(width: 90, alignment: .leading)
                Text("Agent").frame(width: 150, alignment: .leading)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 12).padding(.vertical, 5)
            Divider()
            List(selection: Binding(get: { controller.selectedPath }, set: { controller.select($0) })) {
                ForEach(controller.rows) { row in
                    WorktreeDashboardRowView(
                        row: row,
                        isActive: controller.isActive(row),
                        overlapCount: controller.overlaps(for: row).count
                    )
                    .tag(row.path)
                    .contextMenu { rowMenu(row) }
                }
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private func rowMenu(_ row: WorktreeDashboardRow) -> some View {
        Button("Open Window") { openWorktreeWindow(row.path) }
            .disabled(row.state == .missing || row.state == .prunable)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([row.path]) }
            .disabled(row.state == .missing || row.state == .prunable)
    }

    // MARK: Detail

    @ViewBuilder
    private var detailPane: some View {
        if let row = controller.selectedRow {
            VStack(spacing: 0) {
                detailHeader(row)
                Divider()
                if let state = row.state.label, row.stats == nil {
                    EmptyStateView(icon: "exclamationmark.triangle", message: "Worktree is \(state.lowercased())",
                                   detail: "Repair or prune it from the sidebar Worktrees section.")
                } else {
                    WorktreeCombinedDiffView(controller: controller, row: row)
                }
            }
        } else {
            EmptyStateView(icon: "square.stack.3d.up", message: "Select a worktree", detail: "Its changes against the base appear here.")
        }
    }

    private func detailHeader(_ row: WorktreeDashboardRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(row.displayTitle).font(.headline)
                if let branch = row.branch, branch != row.displayTitle {
                    Text(branch).font(.callout.monospaced()).foregroundStyle(.secondary)
                }
                Spacer()
                basePicker(row)
            }
            HStack(spacing: 8) {
                landButton("Merge", icon: "arrow.triangle.merge", kind: .merge, row: row)
                landButton("Rebase", icon: "arrow.up.arrow.down", kind: .rebase, row: row)
                Button {
                    Task { if await controller.canStartLand(.squash, row: row) { squashRow = row } }
                } label: { Label("Squash…", systemImage: "rectangle.compress.vertical") }
                    .disabled(!canLand(row))
                Button {
                    Task { if await controller.canStartLand(.cherryPick, row: row) { cherryPickRow = row } }
                } label: { Label("Cherry-pick…", systemImage: "arrow.right.circle") }
                    .disabled(!canLand(row))
                Divider().frame(height: 16)
                Button { previewRow = row } label: { Label("Preview Conflicts…", systemImage: "exclamationmark.triangle") }
                    .disabled(row.stats == nil)
                Spacer()
                if row.canDiscard {
                    Button(role: .destructive) {
                        Task {
                            discardPreview = await controller.discardPreview(for: row)
                            discardRow = row
                        }
                    } label: { Label("Discard…", systemImage: "trash") }
                }
            }
            .disabled(controller.isBusy)
            let overlaps = controller.overlaps(for: row)
            if !overlaps.isEmpty {
                overlapSummary(row, overlaps)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func canLand(_ row: WorktreeDashboardRow) -> Bool {
        row.branch != nil && row.base.branch != nil && row.base.branch != row.branch && row.stats != nil
    }

    private func landButton(_ title: String, icon: String, kind: WorktreeLandKind, row: WorktreeDashboardRow) -> some View {
        Button {
            Task { if await controller.canStartLand(kind, row: row) { pendingLand = PendingLand(kind: kind, row: row) } }
        } label: { Label("\(title)…", systemImage: icon) }
            .disabled(!canLand(row))
    }

    private func basePicker(_ row: WorktreeDashboardRow) -> some View {
        HStack(spacing: 4) {
            Text("Base").foregroundStyle(.secondary)
            Menu(row.base.branch ?? "None") {
                ForEach(controller.localBranchesForBase.filter { $0 != row.branch }, id: \.self) { name in
                    Button(name) { Task { await controller.setBase(name, for: row) } }
                }
                if row.base.source == .override {
                    Divider()
                    Button("Use Automatic Base") { Task { await controller.setBase(nil, for: row) } }
                }
            }
            .fixedSize()
            .disabled(row.branch == nil)
            Text(baseSourceText(row.base.source)).font(.caption).foregroundStyle(.tertiary)
        }
    }

    private func baseSourceText(_ source: WorktreeBaseSource) -> String {
        switch source {
        case .override: "(chosen)"
        case .createdFrom: "(created from)"
        case .repositoryDefault: "(default branch)"
        }
    }

    private func overlapSummary(_ row: WorktreeDashboardRow, _ overlaps: [WorktreeOverlap]) -> some View {
        DisclosureGroup {
            ForEach(overlaps, id: \.path) { overlap in
                let others = overlap.worktrees.filter { $0 != row.path }.map(controller.displayName(for:)).joined(separator: ", ")
                HStack {
                    Text(overlap.path).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text("also in \(others)").font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: {
            Label("\(overlaps.count) file\(overlaps.count == 1 ? "" : "s") also changed in other worktrees", systemImage: "square.on.square.dashed")
                .font(.callout).foregroundStyle(.orange)
        }
    }

    // MARK: Confirmation text

    private var landTitle: String {
        guard let pending = pendingLand else { return "" }
        let name = pending.row.branch ?? pending.row.displayTitle
        let base = pending.row.base.branch ?? "its base"
        switch pending.kind {
        case .merge: return "Merge \(name) into \(base)?"
        case .rebase: return "Rebase \(name) onto \(base)?"
        case .squash: return "Squash \(name) into \(base)?"
        case .cherryPick: return "Cherry-pick onto \(base)?"
        }
    }

    private func landButton(_ kind: WorktreeLandKind) -> String {
        switch kind {
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .squash: "Squash"
        case .cherryPick: "Cherry-pick"
        }
    }

    private func landMessage(_ pending: PendingLand) -> String {
        let base = pending.row.base.branch ?? "the base"
        let stats = pending.row.stats
        switch pending.kind {
        case .merge:
            return "Merges \(stats?.ahead ?? 0) commit(s) into \(base) in the worktree that has \(base) checked out. Both worktrees must have no uncommitted changes. You can undo it afterwards."
        case .rebase:
            return "Replays \(stats?.ahead ?? 0) commit(s) on top of \(base), rewriting the branch. The worktree must have no uncommitted changes. You can undo it afterwards."
        case .squash, .cherryPick:
            return ""
        }
    }

    private func discardMessage(_ row: WorktreeDashboardRow) -> String {
        let preview = discardPreview ?? WorktreeDiscardPreview(uncommittedCount: 0, unmergedCommitCount: 0)
        return "This removes the worktree folder and deletes branch \(row.branch ?? "(none)"). "
            + "\(preview.uncommittedCount) uncommitted file(s) and \(preview.unmergedCommitCount) commit(s) not on the base will no longer be in view. "
            + "A safety copy is kept for 14 days and Undo restores everything. Ignored files are not kept."
    }
}

private struct WorktreeDashboardRowView: View {
    let row: WorktreeDashboardRow
    let isActive: Bool
    let overlapCount: Int

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(isActive ? Color.green : Color.clear)
                    .overlay(Circle().stroke(isActive ? Color.green : Color.secondary.opacity(0.3)))
                    .frame(width: 8, height: 8)
                    .help(isActive ? "Files changed in the last 30 seconds" : "Idle")
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(row.displayTitle).fontWeight(.medium).lineLimit(1)
                        if row.isMain { badge("main", .blue) }
                        if let label = row.state.label { badge(label, .orange) }
                        if overlapCount > 0 { badge("\(overlapCount) overlap", .orange) }
                    }
                    if row.label != nil, let branch = row.branch {
                        Text(branch).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .frame(minWidth: 180, maxWidth: .infinity, alignment: .leading)
            Text(row.base.branch ?? "—").font(.callout.monospaced()).lineLimit(1).frame(width: 110, alignment: .leading)
            Group {
                if let stats = row.stats { Text("↑\(stats.ahead) ↓\(stats.behind)") } else { Text("—") }
            }
            .font(.callout.monospacedDigit()).frame(width: 90, alignment: .leading)
            Text(row.stats.map { "\($0.uncommittedCount)" } ?? "—")
                .font(.callout.monospacedDigit()).frame(width: 50, alignment: .trailing)
            Group {
                if let stats = row.stats {
                    HStack(spacing: 4) {
                        Text("+\(stats.addedLines)").foregroundStyle(.green)
                        Text("−\(stats.removedLines)").foregroundStyle(.red)
                    }
                } else { Text("—") }
            }
            .font(.callout.monospacedDigit()).frame(width: 90, alignment: .trailing)
            Group {
                if let date = row.stats?.lastModified { Text(date, style: .relative) } else { Text("—") }
            }
            .font(.callout).foregroundStyle(.secondary).frame(width: 90, alignment: .leading)
            Group {
                if let agent = row.agent {
                    VStack(alignment: .leading, spacing: 0) {
                        Label(agent.name, systemImage: "sparkles").lineLimit(1)
                        Text(agent.lastSeen, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Text("None").foregroundStyle(.tertiary)
                }
            }
            .font(.callout).frame(width: 150, alignment: .leading)
        }
        .padding(.vertical, 2)
    }

    private func badge(_ text: String, _ color: Color) -> some View {
        Text(text).font(.caption2.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 1)
            .background(color.opacity(0.14), in: Capsule())
    }
}

extension WorktreeDashboardRow: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(path) }
}
