// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

private enum CheckpointComparisonMode: String, CaseIterable, Identifiable {
    case workingTree = "vs Working Tree"
    case previousCheckpoint = "vs Previous"

    var id: String { rawValue }
}

struct WorkingTreeCheckpointsView: View {
    @ObservedObject var controller: RepositoryCheckpointController
    @ObservedObject var undoManager: GitUndoManager
    @ObservedObject var syncState: SyncState
    /// Runs Undo through the repository window, because Git undo menu commands only reach the key
    /// repository window and this auxiliary window has no repository scene of its own.
    var performGitUndo: () -> Void = {}

    @State private var selectedCheckpointID: String?
    @State private var comparisonMode: CheckpointComparisonMode = .workingTree
    @State private var comparisonSnapshot: ReferenceComparisonSnapshot?
    @State private var comparisonFiles: [CommitFileChange] = []
    @State private var lineCounts: [String: FileLineChangeCount] = [:]
    @State private var selectedFile: CommitFileChange?
    @State private var checkedRestorePaths: Set<String> = []
    @State private var patch: ReferenceComparisonPatch?
    @State private var isLoadingComparison = false
    @State private var isLoadingPatch = false
    @State private var comparisonError: String?
    @State private var patchError: String?

    @State private var showingCreateSheet = false
    @State private var pendingRestorePlan: WorkingTreeCheckpointRestorePlan?
    @State private var pendingDeleteCheckpoint: WorkingTreeCheckpoint?
    @State private var isPlanningRestore = false
    @State private var isRestoring = false
    @State private var statusBannerMessage: String?
    @State private var bannerOffersUndo = false
    @State private var actionErrorMessage: String?

    @State private var comparisonTask: Task<Void, Never>?
    @State private var patchTask: Task<Void, Never>?

    private var selectedCheckpoint: WorkingTreeCheckpoint? {
        guard let selectedCheckpointID else { return controller.checkpoints.first }
        return controller.checkpoints.first { $0.id == selectedCheckpointID }
    }

    private var previousCheckpoint: WorkingTreeCheckpoint? {
        guard let selectedCheckpoint else { return nil }
        return controller.previousCheckpoint(before: selectedCheckpoint)
    }

    var body: some View {
        HSplitView {
            timelineSidebar
                .frame(minWidth: 230, idealWidth: 270, maxWidth: 360)
            detailPane
                .frame(minWidth: 500, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear {
            Task {
                await controller.refreshCheckpoints()
                syncSelection()
            }
        }
        .onDisappear {
            comparisonTask?.cancel()
            patchTask?.cancel()
        }
        .onChange(of: controller.checkpoints) { _, _ in
            syncSelection()
        }
        .onChange(of: selectedCheckpointID) { _, _ in
            if comparisonMode == .previousCheckpoint && previousCheckpoint == nil {
                comparisonMode = .workingTree
            }
            reloadComparison()
        }
        .onChange(of: comparisonMode) { _, _ in
            reloadComparison()
        }
        .onChange(of: selectedFile) { _, newFile in
            loadPatch(for: newFile)
        }
        .sheet(isPresented: $showingCreateSheet) {
            CreateCheckpointSheet(
                repositoryName: controller.repositoryURL.lastPathComponent
            ) { label in
                let created = try await controller.createManualCheckpoint(label: label)
                selectedCheckpointID = created.id
                bannerOffersUndo = false
                statusBannerMessage = "Created checkpoint \(created.displayTitle)."
            }
        }
        .confirmationDialog(
            restoreDialogTitle,
            isPresented: Binding(
                get: { pendingRestorePlan != nil },
                set: { if !$0 { pendingRestorePlan = nil } }
            ),
            presenting: pendingRestorePlan
        ) { plan in
            Button(
                plan.pathsToDelete.isEmpty ? "Restore" : "Restore and Delete \(plan.pathsToDelete.count) File\(plan.pathsToDelete.count == 1 ? "" : "s")",
                role: plan.pathsToDelete.isEmpty ? nil : .destructive
            ) {
                pendingRestorePlan = nil
                executeRestore(plan: plan)
            }
            Button("Cancel", role: .cancel) {
                pendingRestorePlan = nil
            }
        } message: { plan in
            Text(restoreDialogMessage(for: plan))
        }
        .confirmationDialog(
            "Delete Checkpoint?",
            isPresented: Binding(
                get: { pendingDeleteCheckpoint != nil },
                set: { if !$0 { pendingDeleteCheckpoint = nil } }
            ),
            presenting: pendingDeleteCheckpoint
        ) { checkpoint in
            Button("Delete Checkpoint", role: .destructive) {
                pendingDeleteCheckpoint = nil
                executeDelete(checkpoint)
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteCheckpoint = nil
            }
        } message: { checkpoint in
            Text("Delete checkpoint \"\(checkpoint.displayTitle)\" from \(checkpoint.capturedAt.formatted(date: .abbreviated, time: .shortened))? This removes the checkpoint reference; its Git objects will be reclaimed by Git garbage collection.")
        }
        .alert(
            "Checkpoint Action Failed",
            isPresented: Binding(
                get: { actionErrorMessage != nil },
                set: { if !$0 { actionErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                actionErrorMessage = nil
            }
        } message: {
            Text(actionErrorMessage ?? "")
        }
    }

    // MARK: - Timeline Sidebar

    private var timelineSidebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Checkpoints")
                    .font(.headline)
                if !controller.checkpoints.isEmpty {
                    Text("\(controller.checkpoints.count)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                }
                Spacer()
                Button("Create…", systemImage: "plus") {
                    showingCreateSheet = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Create a manual checkpoint")

                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task {
                        await controller.refreshCheckpoints()
                        reloadComparison()
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Refresh checkpoints")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            if controller.checkpoints.isEmpty {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    message: "No checkpoints yet",
                    detail: "Create a manual checkpoint or wait for external working-tree edits to settle."
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(controller.checkpoints, selection: $selectedCheckpointID) { checkpoint in
                    CheckpointTimelineRow(
                        checkpoint: checkpoint,
                        diffStat: controller.diffStatsByID[checkpoint.id],
                        isOldest: controller.previousCheckpoint(before: checkpoint) == nil
                    )
                    .tag(checkpoint.id)
                    .onAppear {
                        controller.loadDiffStatIfNeeded(for: checkpoint)
                    }
                }
                .listStyle(.sidebar)
            }

            Divider()
            timelineFooter
        }
    }

    private var timelineFooter: some View {
        HStack(spacing: 6) {
            if let failure = controller.lastAutomaticFailureMessage {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Auto capture failed: \(failure)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .help(failure)
            } else if controller.isCaptureInFlight {
                ProgressView()
                    .controlSize(.mini)
                Text("Capturing checkpoint…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if !controller.isAutomaticCaptureEffectivelyEnabled {
                Image(systemName: "pause.circle")
                    .foregroundStyle(.secondary)
                Text("Automatic checkpoints off")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let lastAuto = controller.lastAutomaticCaptureAt {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text("Last auto: \(lastAuto.formatted(date: .omitted, time: .shortened))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(lastAuto.formatted(date: .abbreviated, time: .standard))
            } else {
                Image(systemName: "eye")
                    .foregroundStyle(.secondary)
                Text("Watching for external changes")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: - Detail Pane

    @ViewBuilder
    private var detailPane: some View {
        if let checkpoint = selectedCheckpoint {
            VStack(spacing: 0) {
                detailHeader(for: checkpoint)
                Divider()
                if let statusBannerMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                        Text(statusBannerMessage)
                            .font(.callout)
                        Spacer()
                        if bannerOffersUndo, undoManager.canUndo {
                            Button("Undo") {
                                bannerOffersUndo = false
                                self.statusBannerMessage = nil
                                performGitUndo()
                            }
                        }
                        Button("Dismiss", systemImage: "xmark") {
                            self.statusBannerMessage = nil
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color.green.opacity(0.08))
                    Divider()
                }
                comparisonContent
            }
        } else {
            VStack(spacing: 12) {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    message: "Select a checkpoint",
                    detail: "Inspect changes against the working tree or previous checkpoint, or restore files."
                )
                Button("Create Checkpoint…") {
                    showingCreateSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func detailHeader(for checkpoint: WorkingTreeCheckpoint) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(checkpoint.displayTitle)
                            .font(.headline)
                            .lineLimit(2)
                        Text(checkpoint.trigger.displayName)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(triggerColor(checkpoint.trigger))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(triggerColor(checkpoint.trigger).opacity(0.14), in: Capsule())
                    }
                    HStack(spacing: 10) {
                        Label(checkpoint.branchName ?? "Detached HEAD", systemImage: "arrow.triangle.branch")
                        Text(checkpoint.capturedAt.formatted(date: .abbreviated, time: .standard))
                        Text(checkpoint.shortCommitHash)
                            .font(.caption.monospaced())
                        if !checkpoint.canRestoreIndex {
                            Label("Index not restorable", systemImage: "exclamationmark.circle")
                                .foregroundStyle(.orange)
                        }
                        if !checkpoint.skippedPaths.isEmpty {
                            Label(
                                "\(checkpoint.skippedPaths.count) oversized file\(checkpoint.skippedPaths.count == 1 ? "" : "s") skipped",
                                systemImage: "exclamationmark.triangle"
                            )
                            .foregroundStyle(.orange)
                            .help(checkpoint.skippedPaths.joined(separator: "\n"))
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 8)

                HStack(spacing: 8) {
                    Button("Restore All…") {
                        beginRestore(checkpoint: checkpoint, scope: .all)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isPlanningRestore || isRestoring)

                    Button(restoreSelectedButtonTitle) {
                        let paths = Array(checkedRestorePaths).sorted()
                        guard !paths.isEmpty else { return }
                        beginRestore(checkpoint: checkpoint, scope: .paths(paths))
                    }
                    .buttonStyle(.bordered)
                    .disabled(checkedRestorePaths.isEmpty || isPlanningRestore || isRestoring)

                    Button("Delete", systemImage: "trash", role: .destructive) {
                        pendingDeleteCheckpoint = checkpoint
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .disabled(isPlanningRestore || isRestoring)
                    .help("Delete this checkpoint")
                }
            }

            HStack(spacing: 12) {
                Picker("Compare", selection: $comparisonMode) {
                    Text(CheckpointComparisonMode.workingTree.rawValue)
                        .tag(CheckpointComparisonMode.workingTree)
                    Text(CheckpointComparisonMode.previousCheckpoint.rawValue)
                        .tag(CheckpointComparisonMode.previousCheckpoint)
                        .disabled(previousCheckpoint == nil)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 260)

                Text(comparisonDirectionSubtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer()

                if isPlanningRestore || isRestoring {
                    ProgressView()
                        .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(.bar)
    }

    private var restoreSelectedButtonTitle: String {
        checkedRestorePaths.isEmpty
            ? "Restore Selected…"
            : "Restore Selected (\(checkedRestorePaths.count))…"
    }

    private var comparisonDirectionSubtitle: String {
        switch comparisonMode {
        case .workingTree:
            return "Changes from this checkpoint to the current working tree"
        case .previousCheckpoint:
            return previousCheckpoint == nil
                ? "No earlier checkpoint to compare against"
                : "Changes introduced since the previous checkpoint"
        }
    }

    @ViewBuilder
    private var comparisonContent: some View {
        if isLoadingComparison {
            ProgressView("Comparing files…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let comparisonError {
            VStack(spacing: 10) {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    message: "Could not compare checkpoint",
                    detail: comparisonError
                )
                Button("Retry") {
                    reloadComparison()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if comparisonFiles.isEmpty {
            EmptyStateView(
                icon: "checkmark.circle",
                message: "No file differences",
                detail: comparisonMode == .workingTree
                    ? "The working tree currently matches this checkpoint."
                    : "This checkpoint has the same working-tree files as the previous checkpoint."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                changedFilesPane
                    .frame(minWidth: 190, idealWidth: 240, maxWidth: 360)
                diffDetailPane
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var changedFilesPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("\(comparisonFiles.count) file\(comparisonFiles.count == 1 ? "" : "s")")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                if checkedRestorePaths.count < comparisonFiles.count {
                    Button("Select All") {
                        checkedRestorePaths = Set(comparisonFiles.map(\.path))
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
                if !checkedRestorePaths.isEmpty {
                    Button("Clear") {
                        checkedRestorePaths.removeAll()
                    }
                    .buttonStyle(.borderless)
                    .font(.caption)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.bar)

            Divider()

            List(comparisonFiles, id: \.self, selection: $selectedFile) { file in
                HStack(spacing: 8) {
                    Button {
                        toggleCheckedPath(file.path)
                    } label: {
                        Image(systemName: checkedRestorePaths.contains(file.path) ? "checkmark.square.fill" : "square")
                            .foregroundStyle(checkedRestorePaths.contains(file.path) ? Color.accentColor : Color.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Select \(file.path) for restore")

                    Text(file.status.rawValue)
                        .font(.caption2.monospaced().weight(.bold))
                        .foregroundStyle(fileStatusColor(file.status))
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 1) {
                        Text((file.path as NSString).lastPathComponent)
                            .font(.callout)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        let dir = (file.path as NSString).deletingLastPathComponent
                        if !dir.isEmpty {
                            Text(dir)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }

                    Spacer(minLength: 4)

                    if let counts = lineCounts[file.path] {
                        HStack(spacing: 4) {
                            if counts.added > 0 {
                                Text("+\(counts.added)").foregroundStyle(.green)
                            }
                            if counts.removed > 0 {
                                Text("-\(counts.removed)").foregroundStyle(.red)
                            }
                        }
                        .font(.caption2.monospacedDigit())
                    }
                }
                .padding(.vertical, 2)
                .tag(file)
                .help(file.path)
            }
            .listStyle(.inset)
        }
    }

    @ViewBuilder
    private var diffDetailPane: some View {
        if let file = selectedFile {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    RevisionTreeIcon(path: file.path, isDirectory: false)
                    Text(file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(file.path)
                    Spacer(minLength: 0)
                    if let counts = lineCounts[file.path] {
                        HStack(spacing: 6) {
                            Text("+\(counts.added)").foregroundStyle(.green)
                            Text("−\(counts.removed)").foregroundStyle(.red)
                        }
                        .font(.caption.monospacedDigit().weight(.semibold))
                    }
                    Text(file.status.displayText)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(fileStatusColor(file.status))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(fileStatusColor(file.status).opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)

                Divider()

                if isLoadingPatch {
                    ProgressView("Loading diff…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let patchError {
                    VStack(spacing: 10) {
                        EmptyStateView(
                            icon: "exclamationmark.triangle",
                            message: "Could not load file diff",
                            detail: patchError
                        )
                        Button("Retry") { loadPatch(for: file) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let patch {
                    if patch.isTruncated {
                        Label("Large diff: showing the first 2 MB of output.", systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .padding(8)
                    }
                    if patch.isBinary {
                        EmptyStateView(
                            icon: "doc",
                            message: "Binary file changed",
                            detail: "A text diff is not available for this file."
                        )
                    } else if patch.hunks.isEmpty {
                        EmptyStateView(
                            icon: "doc",
                            message: "No text changes",
                            detail: "The change affects file metadata or an empty file."
                        )
                    } else {
                        DiffView(
                            hunks: patch.hunks,
                            repositoryURL: controller.repositoryURL,
                            filePath: file.path
                        )
                    }
                }
            }
        } else {
            EmptyStateView(
                icon: "doc.text",
                message: "Select a file",
                detail: "Click a file to view its diff."
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: - Comparison Loading

    private func syncSelection() {
        if let selectedCheckpointID,
           controller.checkpoints.contains(where: { $0.id == selectedCheckpointID }) {
            return
        }
        selectedCheckpointID = controller.checkpoints.first?.id
        reloadComparison()
    }

    private func reloadComparison() {
        comparisonTask?.cancel()
        patchTask?.cancel()
        comparisonError = nil
        patchError = nil
        comparisonSnapshot = nil
        comparisonFiles = []
        lineCounts = [:]
        selectedFile = nil
        patch = nil
        checkedRestorePaths.removeAll()

        guard let checkpoint = selectedCheckpoint else {
            isLoadingComparison = false
            return
        }

        let mode = comparisonMode
        let previous = previousCheckpoint
        let repoURL = controller.repositoryURL

        isLoadingComparison = true
        comparisonTask = Task { @MainActor in
            do {
                let baseCommit: String
                let targetCommit: String
                switch mode {
                case .workingTree:
                    let transient = try await GitStatusService.shared.captureTransientWorkingTreeSnapshot(in: repoURL)
                    guard !Task.isCancelled else { return }
                    baseCommit = checkpoint.commitHash
                    targetCommit = transient.commitHash
                case .previousCheckpoint:
                    guard let previous else {
                        isLoadingComparison = false
                        return
                    }
                    baseCommit = previous.commitHash
                    targetCommit = checkpoint.commitHash
                }

                let snapshot = ReferenceComparisonSnapshot(
                    base: baseCommit,
                    target: targetCommit,
                    mergeBases: [],
                    baseOnlyCount: 0,
                    targetOnlyCount: 0
                )
                async let counts = try? GitStatusService.shared.comparisonLineChangeCounts(
                    snapshot: snapshot,
                    mode: .tips,
                    in: repoURL
                )
                let files = try await GitStatusService.shared.comparisonFiles(
                    snapshot: snapshot,
                    mode: .tips,
                    in: repoURL
                )
                guard !Task.isCancelled else { return }
                comparisonSnapshot = snapshot
                comparisonFiles = files
                isLoadingComparison = false
                selectedFile = files.first
                if let loadedCounts = await counts, !Task.isCancelled {
                    lineCounts = loadedCounts
                }
            } catch {
                guard !Task.isCancelled else { return }
                comparisonError = error.localizedDescription
                isLoadingComparison = false
            }
        }
    }

    private func loadPatch(for file: CommitFileChange?) {
        patchTask?.cancel()
        patch = nil
        patchError = nil
        isLoadingPatch = false
        guard let file, let snapshot = comparisonSnapshot else { return }

        let repoURL = controller.repositoryURL
        isLoadingPatch = true
        patchTask = Task { @MainActor in
            do {
                let loaded = try await GitStatusService.shared.comparisonPatch(
                    file: file,
                    snapshot: snapshot,
                    mode: .tips,
                    in: repoURL
                )
                guard !Task.isCancelled else { return }
                patch = loaded
                isLoadingPatch = false
            } catch {
                guard !Task.isCancelled else { return }
                patchError = error.localizedDescription
                isLoadingPatch = false
            }
        }
    }

    // MARK: - Restore & Delete Actions

    private func beginRestore(checkpoint: WorkingTreeCheckpoint, scope: WorkingTreeCheckpointRestoreScope) {
        isPlanningRestore = true
        actionErrorMessage = nil
        statusBannerMessage = nil
        Task { @MainActor in
            defer { isPlanningRestore = false }
            do {
                let plan = try await controller.planRestore(checkpoint: checkpoint, scope: scope)
                guard plan.hasChanges else {
                    statusBannerMessage = "No differences to restore in the selected scope."
                    return
                }
                pendingRestorePlan = plan
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    private func executeRestore(plan: WorkingTreeCheckpointRestorePlan) {
        isRestoring = true
        actionErrorMessage = nil
        statusBannerMessage = nil
        Task { @MainActor in
            defer { isRestoring = false }
            do {
                let result = try await controller.restore(
                    checkpoint: plan.target,
                    scope: plan.scope,
                    undoManager: undoManager,
                    syncState: syncState
                )
                checkedRestorePaths.removeAll()
                let totalFiles = result.restoredPaths.count + result.deletedPaths.count
                statusBannerMessage = "Restored \(totalFiles) file\(totalFiles == 1 ? "" : "s") from checkpoint."
                bannerOffersUndo = true
                reloadComparison()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    private func executeDelete(_ checkpoint: WorkingTreeCheckpoint) {
        Task { @MainActor in
            do {
                try await controller.deleteCheckpoint(checkpoint)
                bannerOffersUndo = false
                statusBannerMessage = "Deleted checkpoint."
                syncSelection()
                reloadComparison()
            } catch {
                actionErrorMessage = error.localizedDescription
            }
        }
    }

    private var restoreDialogTitle: String {
        guard let plan = pendingRestorePlan else { return "Restore Checkpoint?" }
        switch plan.scope {
        case .all:
            return "Restore All Files from Checkpoint?"
        case .paths(let paths):
            return "Restore \(paths.count) Selected File\(paths.count == 1 ? "" : "s")?"
        }
    }

    private func restoreDialogMessage(for plan: WorkingTreeCheckpointRestorePlan) -> String {
        var lines: [String] = []
        if !plan.pathsToRestore.isEmpty {
            let count = plan.pathsToRestore.count
            lines.append("\(count) file\(count == 1 ? "" : "s") will be written to match the checkpoint.")
        }
        if !plan.pathsToDelete.isEmpty {
            let count = plan.pathsToDelete.count
            let previewLimit = 10
            let preview = plan.pathsToDelete.prefix(previewLimit).joined(separator: "\n")
            let suffix = count > previewLimit ? "\n…and \(count - previewLimit) more" : ""
            lines.append("\(count) file\(count == 1 ? "" : "s") created after the checkpoint will be deleted:\n\(preview)\(suffix)")
        }
        if plan.headMismatchWarning {
            lines.append("Warning: HEAD has moved since this checkpoint was captured. Only working-tree files will be restored; the staged index and HEAD will be left unchanged.")
        } else if plan.willRestoreIndex {
            lines.append("The staged index will also be restored. HEAD and branches will not move.")
        } else {
            lines.append("HEAD, branches, and the staged index will not be changed.")
        }
        lines.append("A \"Before Restore\" safety checkpoint will be captured first. You can undo the restore from this window or with ⌘Z in the repository window.")
        return lines.joined(separator: "\n\n")
    }

    // MARK: - Helpers

    private func toggleCheckedPath(_ path: String) {
        if checkedRestorePaths.contains(path) {
            checkedRestorePaths.remove(path)
        } else {
            checkedRestorePaths.insert(path)
        }
    }

    private func triggerColor(_ trigger: WorkingTreeCheckpointTrigger) -> Color {
        switch trigger {
        case .manual: .blue
        case .automatic: .secondary
        case .beforeRestore: .orange
        }
    }

    private func fileStatusColor(_ status: CommitFileStatus) -> Color {
        switch status {
        case .added: .green
        case .modified: .orange
        case .deleted: .red
        case .renamed: .blue
        case .copied: .purple
        }
    }
}

private struct CheckpointTimelineRow: View {
    let checkpoint: WorkingTreeCheckpoint
    let diffStat: WorkingTreeCheckpointDiffStat?
    let isOldest: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: checkpoint.trigger.systemImage)
                    .font(.caption)
                    .foregroundStyle(triggerTint)
                Text(checkpoint.displayTitle)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !checkpoint.skippedPaths.isEmpty {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .help("Skipped oversized files: \(checkpoint.skippedPaths.joined(separator: ", "))")
                }
            }

            HStack(spacing: 6) {
                Text(checkpoint.capturedAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(checkpoint.branchName ?? "Detached")
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 6) {
                if isOldest {
                    Text("Baseline")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                } else if let diffStat {
                    if diffStat.isEmpty {
                        Text("No file changes")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    } else {
                        Text("\(diffStat.filesChanged) file\(diffStat.filesChanged == 1 ? "" : "s")")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        if diffStat.insertions > 0 {
                            Text("+\(diffStat.insertions)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.green)
                        }
                        if diffStat.deletions > 0 {
                            Text("-\(diffStat.deletions)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.red)
                        }
                    }
                } else {
                    Text("Calculating…")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var triggerTint: Color {
        switch checkpoint.trigger {
        case .manual: .blue
        case .automatic: .secondary
        case .beforeRestore: .orange
        }
    }
}
