// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct WorktreeSquashSheet: View {
    @ObservedObject var controller: WorktreeDashboardController
    let row: WorktreeDashboardRow
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Squash \(row.branch ?? row.displayTitle) into \(row.base.branch ?? "base")").font(.headline)
            Text("All \(row.stats?.ahead ?? 0) commits land as one new commit on the base. The branch itself is unchanged. You can undo it afterwards.")
                .font(.callout).foregroundStyle(.secondary)
            TextEditor(text: $message)
                .font(.body.monospaced())
                .frame(minWidth: 460, minHeight: 140)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.3)))
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Squash") {
                    let text = message
                    dismiss()
                    Task { await controller.land(.squash, row: row, message: text) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
        .task { message = await controller.defaultSquashMessage(for: row) }
    }
}

struct WorktreeCherryPickSheet: View {
    @ObservedObject var controller: WorktreeDashboardController
    let row: WorktreeDashboardRow
    @Environment(\.dismiss) private var dismiss
    @State private var commits: [WorktreeCommitSummary] = []
    @State private var selected: Set<String> = []
    @State private var isLoading = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Cherry-pick from \(row.branch ?? row.displayTitle) onto \(row.base.branch ?? "base")").font(.headline)
            Text("Select commits the base lacks. They are applied in their original order. You can undo it afterwards.")
                .font(.callout).foregroundStyle(.secondary)
            if isLoading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            } else if commits.isEmpty {
                Text("No commits to pick.").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(commits, selection: $selected) { commit in
                    HStack {
                        Text(commit.shortHash).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Text(commit.subject).lineLimit(1)
                        Spacer()
                        Text(commit.date, style: .relative).font(.caption).foregroundStyle(.secondary)
                    }
                    .tag(commit.hash)
                }
                .frame(minWidth: 520, minHeight: 200)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Cherry-pick \(selected.count)") {
                    let hashes = commits.filter { selected.contains($0.hash) }.map(\.hash).reversed()
                    dismiss()
                    Task { await controller.land(.cherryPick, row: row, commits: Array(hashes)) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty)
            }
        }
        .padding(16)
        .task {
            commits = await controller.commitsAhead(of: row)
            isLoading = false
        }
    }
}

struct WorktreeConflictPreviewSheet: View {
    @ObservedObject var controller: WorktreeDashboardController
    let row: WorktreeDashboardRow
    @Environment(\.dismiss) private var dismiss
    @State private var otherPath: URL?
    @State private var comparesWithBase = true

    private var others: [WorktreeDashboardRow] {
        controller.rows.filter { $0.path != row.path && $0.stats != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Preview conflicts for \(row.displayTitle)").font(.headline)
            Text("Shows files that would conflict if both sides were merged, including uncommitted changes. Nothing is checked out or changed.")
                .font(.callout).foregroundStyle(.secondary)
            Picker("Compare with", selection: $otherPath) {
                if let base = row.base.branch { Text("Base branch (\(base))").tag(URL?.none) }
                ForEach(others) { other in Text(other.displayTitle).tag(Optional(other.path)) }
            }
            .onChange(of: otherPath) { _, _ in controller.clearConflictPreview() }
            result
            HStack {
                Button("Preview") { Task { await run() } }.disabled(controller.isBusy)
                if controller.isBusy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { controller.clearConflictPreview(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(minWidth: 480, minHeight: 260)
        .onAppear { controller.clearConflictPreview() }
    }

    @ViewBuilder
    private var result: some View {
        switch controller.conflictPreview {
        case nil:
            Spacer(minLength: 0)
        case .clean:
            Label("No conflicts.", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
        case .conflicts(let paths):
            VStack(alignment: .leading, spacing: 4) {
                Label("\(paths.count) conflicting file\(paths.count == 1 ? "" : "s")", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                List(paths, id: \.self) { Text($0).font(.callout.monospaced()) }.frame(minHeight: 100)
            }
        case .unavailable(let message):
            Label(message, systemImage: "info.circle").foregroundStyle(.secondary)
        }
    }

    private func run() async {
        let right: WorktreeConflictSide
        if let otherPath { right = .worktree(otherPath) }
        else if let base = row.base.branch { right = .revision("refs/heads/\(base)") }
        else { return }
        await controller.previewConflicts(left: .worktree(row.path), right: right)
    }
}
