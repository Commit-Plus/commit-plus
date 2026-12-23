// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// The Review Changes window content. Presentation only: all work goes through the controller.
struct ReviewView: View {
    @ObservedObject var controller: ReviewController
    @ObservedObject var undoManager: GitUndoManager
    @ObservedObject var aiProviderController: AIProviderController
    var performGitUndo: (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void = { _, _ in }

    @State private var showingRules = false
    @State private var showingArea = false
    @State private var rejectFilePath: String?
    @State private var showingCreateConfirmation = false
    @State private var pendingReplacement: PlanReplacement?

    enum PlanReplacement: Identifiable {
        case suggest
        case kind

        var id: Int { self == .suggest ? 0 : 1 }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let banner = controller.banner {
                ReviewBannerView(banner: banner) { controller.banner = nil }
            }
            Divider()
            content
            if let panel = controller.aiPanel {
                Divider()
                ReviewAIPanel(panel: panel, stop: controller.stopAI, close: controller.closeAI)
                    .frame(height: 210)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showingRules) { ReviewRiskRulesSheet(controller: controller) }
        .sheet(isPresented: $showingArea) { ReviewExpectedAreaSheet(controller: controller) }
        .confirmationDialog(
            "Reject \(rejectFilePath.map { ($0 as NSString).lastPathComponent } ?? "file")?",
            isPresented: Binding(get: { rejectFilePath != nil }, set: { if !$0 { rejectFilePath = nil } }),
            titleVisibility: .visible, presenting: rejectFilePath
        ) { path in
            Button("Reject File", role: .destructive) { Task { await controller.reject(file: path) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its changes are removed from the working tree. Undo brings them back.")
        }
        .confirmationDialog(
            splitConfirmationTitle, isPresented: $showingCreateConfirmation, titleVisibility: .visible
        ) {
            Button(splitConfirmationButton) { Task { await controller.createCommits() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(splitConfirmationMessage)
        }
        .confirmationDialog(
            "Replace your commit plan?", isPresented: Binding(get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }),
            titleVisibility: .visible, presenting: pendingReplacement
        ) { replacement in
            Button("Replace Plan", role: .destructive) { runReplacement(replacement) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You edited the plan. A new grouping replaces your commits and messages.")
        }
        .confirmationDialog(
            "Replace your commit plan with the AI's?",
            isPresented: Binding(
                get: { controller.pendingSuggestions != nil },
                set: { if !$0 { controller.dismissPendingSuggestions() } }
            ),
            titleVisibility: .visible, presenting: controller.pendingSuggestions
        ) { suggestions in
            Button("Replace Plan", role: .destructive) { controller.replacePlan(with: suggestions) }
            Button("Keep My Plan", role: .cancel) {}
        } message: { _ in
            Text("You changed the plan while the AI was working. Its suggestion replaces your commits and messages.")
        }
        .task { await aiProviderController.refreshAvailability(selectedOnly: true) }
    }

    // MARK: Header

    private var header: some View {
        ViewThatFits(in: .horizontal) {
            headerRow(compact: false)
            headerRow(compact: true)
        }
        .labelStyle(.iconOnly)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func headerRow(compact: Bool) -> some View {
        HStack(spacing: 10) {
            scopePicker
            progress(showsBar: !compact)
            filterMenu(showsTitle: !compact || controller.riskFilter != .all)
            Spacer(minLength: 8)
            if controller.isBusy || controller.isLoading { ProgressView().controlSize(.small) }
            if !controller.isReadOnly {
                Picker("Mode", selection: $controller.mode) {
                    Text("Review").tag(ReviewController.Mode.review)
                    Text("Split into Commits").tag(ReviewController.Mode.split)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .onChange(of: controller.mode) { _, mode in if mode == .split { controller.startPlanIfNeeded() } }
            }
            Button { performGitUndo(.undo, controller.showUndoResult) } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!undoManager.canUndo).help(undoManager.undoTitle)
            Button { performGitUndo(.redo, controller.showUndoResult) } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!undoManager.canRedo).help(undoManager.redoTitle)
            aiMenu
            moreMenu
        }
    }

    private var scopePicker: some View {
        Group {
            if let base = controller.baseBranch {
                Picker("Scope", selection: Binding(get: { controller.scope }, set: { controller.setScope($0) })) {
                    Text("Uncommitted Changes").tag(ReviewScope.uncommitted)
                    Text("Branch vs \(base)").tag(ReviewScope.branch(base: base))
                }
                .labelsHidden().pickerStyle(.menu)
            } else {
                Label("Uncommitted Changes", systemImage: "checklist").labelStyle(.titleAndIcon).font(.headline)
            }
        }
        .fixedSize()
    }

    private func progress(showsBar: Bool) -> some View {
        HStack(spacing: 6) {
            Text("\(controller.reviewedCount) of \(controller.totalCount) reviewed")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary).lineLimit(1).fixedSize()
            if showsBar {
                ProgressView(value: Double(controller.reviewedCount), total: Double(max(controller.totalCount, 1)))
                    .progressViewStyle(.linear).frame(width: 80)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func filterMenu(showsTitle: Bool) -> some View {
        Menu {
            Picker("Show", selection: $controller.riskFilter) {
                ForEach(ReviewController.RiskFilter.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            if showsTitle {
                Label(controller.riskFilter.title, systemImage: "line.3.horizontal.decrease.circle")
                    .labelStyle(.titleAndIcon)
            } else {
                Label("Filter", systemImage: "line.3.horizontal.decrease.circle")
            }
        }
        .menuStyle(.button).fixedSize().help("Filter the file list")
    }

    private var aiMenu: some View {
        Menu {
            Button("Summarize Changes") { controller.startAI { await $0.summarizeChanges() } }
        } label: {
            Label("AI", systemImage: "sparkles")
        }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize()
        .disabled(controller.aiUnavailableReason != nil || controller.isAIRunning || controller.snapshot == nil)
        .help(controller.aiUnavailableReason ?? "Ask AI about these changes")
    }

    private var moreMenu: some View {
        Menu {
            Button("Expected Area…") { showingArea = true }
            Button("Edit Risk Rules…") { showingRules = true }
            Divider()
            Button("Refresh") { Task { await controller.reload() } }
        } label: {
            Label("More", systemImage: "ellipsis")
        }
        .menuStyle(.button).menuIndicator(.hidden).fixedSize().help("More actions")
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if let error = controller.loadError, controller.snapshot == nil || controller.files.isEmpty {
            EmptyStateView(icon: "exclamationmark.triangle", message: "Could not load the review", detail: error)
        } else if controller.snapshot == nil {
            ProgressView("Loading changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if controller.files.isEmpty {
            EmptyStateView(icon: "checkmark.circle", message: "No changes to review",
                           detail: controller.isReadOnly ? "The branch has no changes against its base." : "The working tree is clean.")
        } else {
            VStack(spacing: 0) {
                notices
                if controller.mode == .split && !controller.isReadOnly {
                    ReviewSplitView(
                        controller: controller, onCreate: { showingCreateConfirmation = true },
                        onReplace: requestReplacement
                    )
                } else {
                    HSplitView {
                        ReviewFileList(controller: controller, onReject: { rejectFilePath = $0 })
                            .frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                        ReviewDetailView(controller: controller, onReject: { rejectFilePath = $0 })
                            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var notices: some View {
        if let error = controller.loadError {
            HStack(spacing: 8) {
                Label("Could not refresh, so these changes may be out of date: \(error)", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).lineLimit(1).truncationMode(.tail).help(error)
                Spacer(minLength: 8)
                Button("Try Again") { Task { await controller.reload() } }
                    .buttonStyle(.link).pointingHandCursor()
            }
            .font(.caption)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Color.orange.opacity(0.1))
        }
        if let snapshot = controller.snapshot {
            if !snapshot.skippedPaths.isEmpty {
                noticeRow(
                    "\(snapshot.skippedPaths.count) file\(snapshot.skippedPaths.count == 1 ? " was" : "s were") skipped (too large or unreadable): "
                        + snapshot.skippedPaths.prefix(3).joined(separator: ", ")
                        + (snapshot.skippedPaths.count > 3 ? " and \(snapshot.skippedPaths.count - 3) more" : "")
                )
            }
            if snapshot.isTruncated {
                noticeRow("This review is large. Some changes are shown only as whole files.")
            }
        }
    }

    private func noticeRow(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(Color.secondary.opacity(0.08))
    }

    // MARK: Split confirmation

    private var splitConfirmationTitle: String {
        let count = controller.splitSummary.commitCount
        return "Create \(count) commit\(count == 1 ? "" : "s")?"
    }

    private var splitConfirmationButton: String {
        let count = controller.splitSummary.commitCount
        return "Create \(count) Commit\(count == 1 ? "" : "s")"
    }

    private var splitConfirmationMessage: String {
        let subjects = controller.groups.filter { !$0.unitIDs.isEmpty }.enumerated().map { index, group in
            "\(index + 1). \(CommitMessageDraft(message: group.message).subject)"
        }.joined(separator: "\n")
        let left = controller.splitSummary.unassignedCount
        var text = subjects
        if left > 0 {
            text += "\n\n\(left) change\(left == 1 ? "" : "s") \(left == 1 ? "stays" : "stay") uncommitted in your files and \(left == 1 ? "is" : "are") no longer staged."
        }
        return text + (controller.skipHooks ? "\nCommit hooks are skipped." : "")
    }

    private func requestReplacement(_ replacement: PlanReplacement) {
        if controller.planIsEdited { pendingReplacement = replacement } else { runReplacement(replacement) }
    }

    private func runReplacement(_ replacement: PlanReplacement) {
        switch replacement {
        case .suggest: controller.startAI { await $0.suggestGroups() }
        case .kind: controller.groupByKind()
        }
    }
}

// MARK: - File list

struct ReviewFileList: View {
    @ObservedObject var controller: ReviewController
    var onReject: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(controller.visibleFiles) { file in
                    let isSelected = controller.selectedFilePath == file.path
                    ReviewFileRow(
                        file: file,
                        findings: controller.findings(forFile: file.path),
                        reviewedCount: file.units.filter { controller.reviewedIDs.contains($0.id) }.count,
                        acceptedCount: file.units.filter { controller.isAccepted($0) }.count
                    )
                    .padding(.horizontal, 8)
                    .background(isSelected ? Color.accentColor.opacity(0.2) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                    .padding(.horizontal, 4)
                    .contentShape(Rectangle())
                    .onTapGesture { controller.selectFile(file.path) }
                    .contextMenu { menu(for: file) }
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) { moveSelection(-1) }
        .onKeyPress(.downArrow) { moveSelection(1) }
        .overlay {
            if controller.visibleFiles.isEmpty {
                Text("No files match the filter").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func moveSelection(_ step: Int) -> KeyPress.Result {
        let files = controller.visibleFiles
        guard !files.isEmpty else { return .ignored }
        let current = files.firstIndex { $0.path == controller.selectedFilePath } ?? (step > 0 ? -1 : files.count)
        let next = min(max(current + step, 0), files.count - 1)
        controller.selectFile(files[next].path)
        return .handled
    }

    @ViewBuilder
    private func menu(for file: ReviewFile) -> some View {
        let allAccepted = !file.units.isEmpty && file.units.allSatisfy { controller.isAccepted($0) }
        let allReviewed = file.units.allSatisfy { controller.reviewedIDs.contains($0.id) }
        if !controller.isReadOnly {
            if allAccepted {
                Button("Unaccept File") { Task { await controller.unaccept(file: file.path) } }
            } else {
                Button("Accept File") { Task { await controller.accept(file: file.path) } }
            }
            Button("Reject File…") { onReject(file.path) }
            Divider()
        }
        Button(allReviewed ? "Mark as Not Reviewed" : "Mark as Reviewed") {
            Task { await controller.setFileReviewed(file.path, reviewed: !allReviewed) }
        }
        Button("Explain File") { controller.startAI { await $0.explain(file: file.path) } }
            .disabled(controller.aiUnavailableReason != nil)
    }
}

struct ReviewFileRow: View {
    let file: ReviewFile
    let findings: [ReviewRiskFinding]
    let reviewedCount: Int
    let acceptedCount: Int

    var body: some View {
        HStack(spacing: 6) {
            Text(file.status.letter)
                .font(.caption.monospaced().weight(.bold)).foregroundStyle(file.status.color).frame(width: 14)
            Text("\(name)\(folder.isEmpty ? "" : "  ")\(Text(folder).foregroundStyle(.tertiary))")
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Text("+\(file.addedCount)").foregroundStyle(.green).fixedSize()
            Text("−\(file.removedCount)").foregroundStyle(.red).fixedSize()
            if let severity = ReviewRiskEvaluator.highestSeverity(of: findings) {
                Image(systemName: severity.symbol).foregroundStyle(severity.color).imageScale(.small)
            }
            stateIcon.frame(width: 14)
        }
        .font(.callout)
        .frame(height: 22)
        .help(tooltip)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(file.path), \(stateDescription)\(findings.isEmpty ? "" : ", \(findings.count) risks")")
    }

    private var name: String { (file.path as NSString).lastPathComponent }
    private var folder: String { (file.path as NSString).deletingLastPathComponent }

    private var isAccepted: Bool { !file.units.isEmpty && acceptedCount == file.units.count }
    private var isReviewed: Bool { !file.units.isEmpty && reviewedCount == file.units.count }

    @ViewBuilder
    private var stateIcon: some View {
        if file.isPartlyStaged {
            Image(systemName: "square.dashed").foregroundStyle(.orange)
        } else if isAccepted {
            Image(systemName: "checkmark.square.fill").foregroundStyle(Color.accentColor)
        } else if isReviewed {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        } else if acceptedCount > 0 {
            Image(systemName: "checkmark.square").foregroundStyle(Color.accentColor)
        }
    }

    private var stateDescription: String {
        if file.isPartlyStaged { return "partly staged" }
        if isAccepted { return "accepted" }
        if isReviewed { return "reviewed" }
        if acceptedCount > 0 { return "partly accepted" }
        return "not reviewed"
    }

    private var tooltip: String {
        var text = file.path
        if let old = file.oldPath, old != file.path { text += "\nRenamed from \(old)" }
        text += "\n\(stateDescription.capitalized)"
        let names = ReviewRiskBadges.unique(findings).map { "\($0.ruleName) (\($0.severity.title))" }
        if !names.isEmpty { text += "\nRisks: " + names.joined(separator: ", ") }
        return text
    }
}
