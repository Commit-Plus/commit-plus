// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

private enum CheckpointComparisonMode: String, CaseIterable, Identifiable {
    case workingTree
    case previousCheckpoint
    case otherCheckpoint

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
    /// The second checkpoint of an "vs Checkpoint" comparison.
    @State private var otherCheckpointID: String?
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

    private var otherCheckpoint: WorkingTreeCheckpoint? {
        guard let otherCheckpointID, otherCheckpointID != selectedCheckpoint?.id else { return nil }
        return controller.checkpoints.first { $0.id == otherCheckpointID }
    }

    private static let workingTreeTarget = "comparison.working-tree"
    private static let previousCheckpointTarget = "comparison.previous-checkpoint"

    /// One menu for every comparison: the working tree, the previous checkpoint, or any other
    /// checkpoint (tagged by its ID).
    private var comparisonTarget: Binding<String> {
        Binding(
            get: {
                switch comparisonMode {
                case .workingTree: Self.workingTreeTarget
                case .previousCheckpoint: Self.previousCheckpointTarget
                case .otherCheckpoint:
                    // The previous checkpoint is listed once, under its own item.
                    if let other = otherCheckpoint {
                        other.id == previousCheckpoint?.id ? Self.previousCheckpointTarget : other.id
                    } else {
                        Self.workingTreeTarget
                    }
                }
            },
            set: { target in
                switch target {
                case Self.workingTreeTarget: comparisonMode = .workingTree
                case Self.previousCheckpointTarget: comparisonMode = .previousCheckpoint
                default:
                    otherCheckpointID = target
                    comparisonMode = .otherCheckpoint
                }
            }
        )
    }

    /// Checkpoints listed below the fixed menu items; the previous one already has its own item.
    private var otherComparableCheckpoints: [WorkingTreeCheckpoint] {
        comparableCheckpoints.filter { $0.id != previousCheckpoint?.id }
    }

    /// Checkpoints the selected one can be compared with, newest first.
    private var comparableCheckpoints: [WorkingTreeCheckpoint] {
        controller.checkpoints.filter { $0.id != selectedCheckpoint?.id }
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
            if comparisonMode == .otherCheckpoint && otherCheckpoint == nil {
                otherCheckpointID = defaultOtherCheckpointID
                if otherCheckpointID == nil { comparisonMode = .workingTree }
            }
            reloadComparison()
        }
        .onChange(of: comparisonMode) { _, newMode in
            if newMode == .otherCheckpoint && otherCheckpoint == nil {
                otherCheckpointID = defaultOtherCheckpointID
            }
            reloadComparison()
        }
        .onChange(of: otherCheckpointID) { _, _ in
            guard comparisonMode == .otherCheckpoint else { return }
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
                if checkpoint.trigger == .afterGitCommand {
                    externalGitCommandBanner
                    Divider()
                }
                comparisonContent
            }
        } else {
            VStack(spacing: 12) {
                EmptyStateView(
                    icon: "clock.arrow.circlepath",
                    message: "Select a checkpoint",
                    detail: "Inspect changes against the working tree or another checkpoint, or restore files."
                )
                Button("Create Checkpoint…") {
                    showingCreateSheet = true
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Explains an "After Git Command" checkpoint: the files the command replaced are in the
    /// checkpoint before it, because Git runs no hook before a command overwrites files.
    private var externalGitCommandBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            Text("A Git command run outside Commit+ replaced working-tree files. Your files from before it are in the previous checkpoint.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let previousCheckpoint {
                Button("What Changed") {
                    comparisonMode = .previousCheckpoint
                }
                .disabled(comparisonMode == .previousCheckpoint)
                Button("Open Previous Checkpoint") {
                    comparisonMode = .workingTree
                    selectedCheckpointID = previousCheckpoint.id
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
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
                        if let sessionLabel = checkpoint.sessionLabel, !sessionLabel.isEmpty {
                            Label(sessionLabel, systemImage: "sparkles")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.purple)
                                .lineLimit(1)
                        }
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
                Picker("Compare with", selection: comparisonTarget) {
                    Text("Working Tree").tag(Self.workingTreeTarget)
                    if previousCheckpoint != nil {
                        Text("Previous Checkpoint").tag(Self.previousCheckpointTarget)
                    }
                    if !otherComparableCheckpoints.isEmpty {
                        Divider()
                        ForEach(otherComparableCheckpoints) { other in
                            Text("\(other.displayTitle) · \(other.capturedAt.formatted(date: .abbreviated, time: .shortened))")
                                .tag(other.id)
                        }
                    }
                }
                .pickerStyle(.menu)
                .fixedSize()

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
        case .otherCheckpoint:
            guard let selectedCheckpoint, let otherCheckpoint else {
                return "Choose a checkpoint to compare with"
            }
            return WorkingTreeCheckpoint.chronological(selectedCheckpoint, otherCheckpoint).older == selectedCheckpoint
                ? "Changes from this checkpoint to the chosen one"
                : "Changes from the chosen checkpoint to this one"
        }
    }

    /// The previous checkpoint when there is one, otherwise the newest other checkpoint.
    private var defaultOtherCheckpointID: String? {
        previousCheckpoint?.id ?? comparableCheckpoints.first?.id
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
                detail: noDifferencesDetail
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

    private var noDifferencesDetail: String {
        switch comparisonMode {
        case .workingTree: "The working tree currently matches this checkpoint."
        case .previousCheckpoint: "This checkpoint has the same working-tree files as the previous checkpoint."
        case .otherCheckpoint: "Both checkpoints have the same working-tree files."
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
        let other = otherCheckpoint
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
                case .otherCheckpoint:
                    guard let other else {
                        isLoadingComparison = false
                        return
                    }
                    // Always show the change from the older checkpoint to the newer one.
                    let (older, newer) = WorkingTreeCheckpoint.chronological(checkpoint, other)
                    baseCommit = older.commitHash
                    targetCommit = newer.commitHash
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
        case .afterGitCommand: .red
        case .agent: .purple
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

            if let sessionLabel = checkpoint.sessionLabel, !sessionLabel.isEmpty {
                Text(sessionLabel)
                    .font(.caption2)
                    .foregroundStyle(.purple)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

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
        case .afterGitCommand: .red
        case .agent: .purple
        }
    }
}
