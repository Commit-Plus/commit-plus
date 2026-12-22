// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Read-only list of a worktree's changed files against its base, with the selected file's diff.
struct WorktreeCombinedDiffView: View {
    @ObservedObject var controller: WorktreeDashboardController
    let row: WorktreeDashboardRow

    @State private var selectedFile: CommitFileChange?
    @State private var patch: ReferenceComparisonPatch?
    @State private var patchError: String?
    @State private var isLoadingPatch = false
    @State private var counts: [String: FileLineChangeCount] = [:]
    @State private var patchTask: Task<Void, Never>?

    var body: some View {
        Group {
            if controller.isLoadingDiff && controller.combinedDiff == nil {
                ProgressView("Loading changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = controller.diffError {
                EmptyStateView(icon: "exclamationmark.triangle", message: "Could not load changes", detail: error)
            } else if let diff = controller.combinedDiff {
                if diff.files.isEmpty {
                    EmptyStateView(icon: "checkmark.circle", message: "No changes against \(row.base.branch ?? "the base")")
                } else {
                    HSplitView {
                        fileList(diff).frame(minWidth: 200, idealWidth: 260, maxWidth: 320)
                        diffPane(diff).frame(minWidth: 320, maxWidth: .infinity)
                    }
                }
            } else {
                EmptyStateView(icon: "doc.text", message: "No diff yet")
            }
        }
        .onChange(of: controller.combinedDiff?.snapshot.target) { _, _ in resetSelection() }
        .task(id: controller.combinedDiff?.snapshot.target) { await loadCounts() }
    }

    private func fileList(_ diff: WorktreeCombinedDiff) -> some View {
        List(diff.files, selection: Binding(get: { selectedFile }, set: { selectedFile = $0; loadPatch(diff) })) { file in
            HStack(spacing: 6) {
                Text(file.status.rawValue).font(.caption.monospaced().weight(.bold)).frame(width: 14)
                Text(file.path).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if overlappingPaths.contains(file.path) {
                    Image(systemName: "square.on.square.dashed").foregroundStyle(.orange).help("Also changed in another worktree")
                }
                if let count = counts[file.path] {
                    Text("+\(count.added)").foregroundStyle(.green).font(.caption2.monospacedDigit())
                    Text("−\(count.removed)").foregroundStyle(.red).font(.caption2.monospacedDigit())
                }
            }
            .tag(file)
        }
        .listStyle(.inset)
    }

    private var overlappingPaths: Set<String> {
        Set(controller.overlaps(for: row).map(\.path))
    }

    @ViewBuilder
    private func diffPane(_ diff: WorktreeCombinedDiff) -> some View {
        if selectedFile == nil {
            EmptyStateView(icon: "doc.text", message: "Select a file", detail: "Click a file to view its diff.")
        } else if isLoadingPatch {
            ProgressView("Loading diff…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let patchError {
            EmptyStateView(icon: "exclamationmark.triangle", message: "Could not load file diff", detail: patchError)
        } else if let patch, let file = selectedFile {
            if patch.isBinary {
                EmptyStateView(icon: "doc", message: "Binary file changed", detail: "A text diff is not available for this file.")
            } else if patch.hunks.isEmpty {
                EmptyStateView(icon: "doc", message: "No text changes")
            } else {
                VStack(spacing: 0) {
                    if patch.isTruncated {
                        Label("Large diff: showing the first 2 MB of output.", systemImage: "exclamationmark.triangle")
                            .font(.caption).padding(6)
                    }
                    DiffView(hunks: patch.hunks, repositoryURL: row.path, filePath: file.path)
                }
            }
        }
    }

    private func resetSelection() {
        patchTask?.cancel()
        selectedFile = controller.combinedDiff?.files.first
        patch = nil
        if let diff = controller.combinedDiff { loadPatch(diff) }
    }

    private func loadPatch(_ diff: WorktreeCombinedDiff) {
        patchTask?.cancel()
        patch = nil
        patchError = nil
        guard let file = selectedFile else { return }
        isLoadingPatch = true
        let path = row.path
        patchTask = Task { @MainActor in
            do {
                let loaded = try await GitStatusService.shared.comparisonPatch(file: file, snapshot: diff.snapshot, mode: .tips, in: path)
                guard !Task.isCancelled else { return }
                patch = loaded
            } catch {
                guard !Task.isCancelled else { return }
                patchError = error.localizedDescription
            }
            isLoadingPatch = false
        }
    }

    private func loadCounts() async {
        guard let diff = controller.combinedDiff else { counts = [:]; return }
        counts = (try? await GitStatusService.shared.comparisonLineChangeCounts(snapshot: diff.snapshot, mode: .tips, in: row.path)) ?? [:]
    }
}
