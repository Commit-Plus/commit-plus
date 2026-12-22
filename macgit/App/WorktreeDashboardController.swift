// SPDX-License-Identifier: AGPL-3.0-or-later
import Combine
import Foundation

extension Notification.Name {
    static let showWorktreeDashboard = Notification.Name("macgit.showWorktreeDashboard")
}

/// Coordinates the Worktree Dashboard of one repository: rows, selection, per-worktree watchers,
/// refresh coalescing, land actions, undo registration and repository notifications.
/// Views only present its state and call its methods.
@MainActor
final class WorktreeDashboardController: ObservableObject {
    struct Configuration: Sendable {
        /// How long a worktree counts as active after its last file change.
        var activeWindow: TimeInterval = 30
        /// At most one Git refresh per worktree in this interval.
        var minRefreshInterval: TimeInterval = 3
    }

    enum Banner: Equatable {
        case info(String)
        case error(String)
    }

    let repositoryURL: URL
    private let service: GitStatusService
    private let undoManager: GitUndoManager
    private let auditStore: RepositoryActionAuditStore
    private let configuration: Configuration
    private let now: () -> Date
    private let isPlanAllowed: () -> Bool
    private let onRequireUpgrade: () -> Void
    private let onConflictHandover: (URL) -> Void
    private let startsWatchers: Bool

    @Published private(set) var rows: [WorktreeDashboardRow] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isBusy = false
    @Published var selectedPath: URL?
    @Published private(set) var combinedDiff: WorktreeCombinedDiff?
    @Published private(set) var isLoadingDiff = false
    @Published private(set) var diffError: String?
    @Published private(set) var conflictPreview: WorktreeConflictPreview?
    @Published var banner: Banner?

    /// Reload generation; results from older generations are dropped.
    private(set) var generation = 0
    /// Number of per-worktree Git refreshes that ran, for tests.
    private(set) var worktreeRefreshCount = 0
    private var rowGenerations: [String: Int] = [:]
    private var activeUntil: [String: Date] = [:]
    private var lastRefresh: [String: Date] = [:]
    private var pendingRefresh: [String: Task<Void, Never>] = [:]
    private var expiryTasks: [String: Task<Void, Never>] = [:]
    private var watchers: [String: WorkingTreeChangeWatcher] = [:]
    private var observers: [NSObjectProtocol] = []
    private var diffTask: Task<Void, Never>?
    private var pendingReload: Task<Void, Never>?
    private var isStarted = false

    init(
        repositoryURL: URL,
        undoManager: GitUndoManager,
        service: GitStatusService = .shared,
        auditStore: RepositoryActionAuditStore = .shared,
        configuration: Configuration = Configuration(),
        now: @escaping () -> Date = Date.init,
        startsWatchers: Bool = true,
        isPlanAllowed: @escaping () -> Bool,
        onRequireUpgrade: @escaping () -> Void = {},
        onConflictHandover: @escaping (URL) -> Void = { _ in }
    ) {
        self.repositoryURL = repositoryURL
        self.undoManager = undoManager
        self.service = service
        self.auditStore = auditStore
        self.configuration = configuration
        self.now = now
        self.startsWatchers = startsWatchers
        self.isPlanAllowed = isPlanAllowed
        self.onRequireUpgrade = onRequireUpgrade
        self.onConflictHandover = onConflictHandover
    }

    // MARK: - Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true
        let center = NotificationCenter.default
        for name in [Notification.Name.repositoryDidChange, .repositoryLocalStateDidRefresh] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let url = note.userInfo?["repositoryURL"] as? URL
                MainActor.assumeIsolated { self?.repositoryNotification(for: url) }
            })
        }
        Task { await service.pruneDiscardedWorktreeRefs(in: repositoryURL) }
        Task { await reload() }
    }

    func stop() {
        isStarted = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        watchers.values.forEach { $0.stop() }
        watchers.removeAll()
        pendingRefresh.values.forEach { $0.cancel() }
        pendingRefresh.removeAll()
        expiryTasks.values.forEach { $0.cancel() }
        expiryTasks.removeAll()
        diffTask?.cancel()
        pendingReload?.cancel()
        pendingReload = nil
        generation += 1
    }

    private func repositoryNotification(for url: URL?) {
        guard isStarted else { return }
        if let url {
            let key = WorktreeLabelStore.key(for: url)
            guard rows.contains(where: { WorktreeLabelStore.key(for: $0.path) == key }) else { return }
        }
        // Open repository windows post a refresh notice after every local refresh, which happens on each
        // file change an agent makes. Coalesce them so a busy worktree does not reload every row each time.
        guard pendingReload == nil else { return }
        pendingReload = Task { [weak self, interval = configuration.minRefreshInterval] in
            try? await Task.sleep(for: .seconds(interval))
            guard !Task.isCancelled, let self else { return }
            self.pendingReload = nil
            await self.reload()
        }
    }

    // MARK: - Loading

    /// Reloads every row. Repository notifications call this because the worktree list can change.
    func reload() async {
        generation += 1
        let token = generation
        isLoading = rows.isEmpty
        let loaded = await service.worktreeDashboardRows(in: repositoryURL, auditStore: auditStore)
        guard token == generation else { return }
        rows = loaded
        for key in loaded.map({ WorktreeLabelStore.key(for: $0.path) }) { rowGenerations[key] = token }
        isLoading = false
        syncWatchers()
        if let selectedPath, !rows.contains(where: { $0.path == selectedPath }) {
            self.selectedPath = nil
            combinedDiff = nil
        }
        if selectedPath == nil, let first = rows.first(where: { $0.hasStats }) ?? rows.first {
            select(first.path)
        } else if selectedPath != nil {
            loadDiff()
        }
    }

    private func refresh(key: String) async {
        let token = generation
        worktreeRefreshCount += 1
        lastRefresh[key] = now()
        let updated = await service.worktreeDashboardRows(in: repositoryURL, onlyPaths: [key], auditStore: auditStore)
        // A full reload that started meanwhile wins.
        guard token == generation, let row = updated.first,
              let index = rows.firstIndex(where: { WorktreeLabelStore.key(for: $0.path) == key }) else { return }
        rows[index] = row
        if let selectedPath, WorktreeLabelStore.key(for: selectedPath) == key { loadDiff() }
    }

    // MARK: - Activity

    func isActive(_ row: WorktreeDashboardRow) -> Bool {
        guard let until = activeUntil[WorktreeLabelStore.key(for: row.path)] else { return false }
        return until > now()
    }

    /// Records a file change in a worktree: marks it active and schedules a coalesced refresh.
    func noteFileActivity(in path: URL) {
        let key = WorktreeLabelStore.key(for: path)
        activeUntil[key] = now().addingTimeInterval(configuration.activeWindow)
        objectWillChange.send()
        expiryTasks[key]?.cancel()
        expiryTasks[key] = Task { [weak self, window = configuration.activeWindow] in
            try? await Task.sleep(for: .seconds(window))
            guard !Task.isCancelled else { return }
            self?.objectWillChange.send()
        }
        scheduleRefresh(key: key)
    }

    private func scheduleRefresh(key: String) {
        guard pendingRefresh[key] == nil else { return }
        let elapsed = lastRefresh[key].map { now().timeIntervalSince($0) } ?? .infinity
        let delay = max(0, configuration.minRefreshInterval - elapsed)
        pendingRefresh[key] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.pendingRefresh[key] = nil
            await self.refresh(key: key)
        }
    }

    private func syncWatchers() {
        guard startsWatchers else { return }
        let wanted = Dictionary(
            rows.filter { $0.state != .missing && $0.state != .prunable }
                .map { (WorktreeLabelStore.key(for: $0.path), $0.path) },
            uniquingKeysWith: { first, _ in first }
        )
        for key in watchers.keys where wanted[key] == nil {
            watchers[key]?.stop()
            watchers[key] = nil
        }
        for (key, path) in wanted where watchers[key] == nil {
            let watcher = WorkingTreeChangeWatcher { [weak self] batch in
                guard !batch.isEmpty else { return }
                let headChanged = batch.headChanged
                let hasFileChanges = !batch.relativePaths.isEmpty || batch.requiresRescan
                Task { @MainActor in
                    if hasFileChanges {
                        self?.noteFileActivity(in: path)
                    } else if headChanged {
                        self?.scheduleRefresh(key: WorktreeLabelStore.key(for: path))
                    }
                }
            }
            watcher.watch(worktreeURL: path)
            watchers[key] = watcher
        }
    }

    // MARK: - Derived state

    var overlaps: [WorktreeOverlap] {
        WorktreeOverlapDetector.overlaps(in: rows.compactMap { row in
            row.stats.map { (row.path, $0.changedPaths) }
        })
    }

    /// Overlapping files that the given worktree changes.
    func overlaps(for row: WorktreeDashboardRow) -> [WorktreeOverlap] {
        overlaps.filter { $0.worktrees.contains(row.path) }
    }

    func displayName(for url: URL) -> String {
        rows.first { WorktreeLabelStore.key(for: $0.path) == WorktreeLabelStore.key(for: url) }?.displayTitle
            ?? url.lastPathComponent
    }

    var selectedRow: WorktreeDashboardRow? {
        guard let selectedPath else { return nil }
        return rows.first { $0.path == selectedPath }
    }

    // MARK: - Selection and diff

    func select(_ path: URL?) {
        selectedPath = path
        combinedDiff = nil
        diffError = nil
        loadDiff()
    }

    private func loadDiff() {
        diffTask?.cancel()
        guard let row = selectedRow, row.hasStats else {
            isLoadingDiff = false
            return
        }
        isLoadingDiff = true
        let service = service
        let repositoryURL = repositoryURL
        diffTask = Task { [weak self] in
            do {
                let diff = try await service.worktreeCombinedDiff(at: row.path, base: row.base.branch, in: repositoryURL)
                guard !Task.isCancelled, let self, self.selectedPath == row.path else { return }
                self.combinedDiff = diff
                self.diffError = nil
            } catch {
                guard !Task.isCancelled, let self, self.selectedPath == row.path else { return }
                self.combinedDiff = nil
                self.diffError = error.localizedDescription
            }
            self?.isLoadingDiff = false
        }
    }

    // MARK: - Base branch

    var localBranchesForBase: [String] = []

    func loadBaseChoices() async {
        localBranchesForBase = await service.localBranches(in: repositoryURL)
    }

    func setBase(_ base: String?, for row: WorktreeDashboardRow) async {
        guard let branch = row.branch else { return }
        do {
            try await service.setWorktreeBaseOverride(base, for: branch, in: repositoryURL)
            await reload()
        } catch {
            banner = .error(error.localizedDescription)
        }
    }

    // MARK: - Conflict preview

    func previewConflicts(left: WorktreeConflictSide, right: WorktreeConflictSide) async {
        conflictPreview = nil
        isBusy = true
        defer { isBusy = false }
        conflictPreview = await service.previewWorktreeConflicts(left: left, right: right, in: repositoryURL)
    }

    func clearConflictPreview() { conflictPreview = nil }

    // MARK: - Land actions

    /// The commits of the row's branch that its base lacks, newest first, for the cherry-pick picker.
    func commitsAhead(of row: WorktreeDashboardRow) async -> [WorktreeCommitSummary] {
        guard let branch = row.branch, let base = row.base.branch else { return [] }
        let output = (try? await service.runGit(
            arguments: ["log", "--format=%H%x1f%an%x1f%ct%x1f%s", "refs/heads/\(base)..refs/heads/\(branch)"],
            in: repositoryURL
        )) ?? ""
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\u{1f}", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { return nil }
            return WorktreeCommitSummary(hash: fields[0], author: fields[1], date: Date(timeIntervalSince1970: TimeInterval(fields[2]) ?? 0), subject: fields[3])
        }
    }

    func defaultSquashMessage(for row: WorktreeDashboardRow) async -> String {
        guard let branch = row.branch, let base = row.base.branch else { return "" }
        let output = (try? await service.runGit(
            arguments: ["log", "--reverse", "--format=%s", "refs/heads/\(base)..refs/heads/\(branch)"],
            in: repositoryURL
        )) ?? ""
        let subjects = output.split(whereSeparator: \.isNewline).map(String.init)
        guard let first = subjects.first else { return "" }
        return subjects.count == 1 ? first : first + "\n\n" + subjects.map { "- \($0)" }.joined(separator: "\n")
    }

    /// Checks a land action's preconditions before the user is asked to confirm it. Returns false and
    /// shows the refusal, or the upgrade prompt, when the action cannot run.
    func canStartLand(_ kind: WorktreeLandKind, row: WorktreeDashboardRow) async -> Bool {
        guard isPlanAllowed() else {
            onRequireUpgrade()
            return false
        }
        let request = WorktreeLandRequest(kind: kind, sourcePath: row.path, sourceBranch: row.branch, base: row.base.branch)
        do {
            _ = try await service.worktreeLandPlan(for: request, checkingSelection: false, in: repositoryURL)
            banner = nil
            return true
        } catch {
            banner = .error(error.localizedDescription)
            return false
        }
    }

    /// Shows the result of an undo or redo started from the dashboard.
    func showUndoResult(_ message: String, isError: Bool) {
        banner = isError ? .error(message) : .info(message)
    }

    @discardableResult
    func land(_ kind: WorktreeLandKind, row: WorktreeDashboardRow, message: String = "", commits: [String] = []) async -> WorktreeLandOutcome? {
        guard isPlanAllowed() else {
            onRequireUpgrade()
            return nil
        }
        let request = WorktreeLandRequest(
            kind: kind, sourcePath: row.path, sourceBranch: row.branch, base: row.base.branch,
            squashMessage: message, commits: commits
        )
        isBusy = true
        defer { isBusy = false }
        do {
            let outcome = try await service.landWorktree(request, in: repositoryURL)
            switch outcome {
            case .landed(let success):
                undoManager.register(GitUndoEntryFactory.worktreeLand(success))
                postRepositoryDidChange(success.affectedWorktrees)
                banner = .info("\(success.label) done.")
            case .conflicted(let worktree, _):
                postRepositoryDidChange([worktree, row.path])
                banner = .error("Stopped on conflicts. Resolve them in the \(displayName(for: worktree)) window.")
                onConflictHandover(worktree)
            }
            await reload()
            return outcome
        } catch {
            banner = .error(error.localizedDescription)
            return nil
        }
    }

    /// Checks that a discard may start before the user is asked to confirm it. Returns false and shows the refusal.
    func canStartDiscard(row: WorktreeDashboardRow) async -> Bool {
        guard isPlanAllowed() else {
            onRequireUpgrade()
            return false
        }
        if await OpenRepositoryRegistry.shared.isOpen(row.path) {
            banner = .error("Close the worktree window before discarding it.")
            return false
        }
        banner = nil
        return true
    }

    func discard(row: WorktreeDashboardRow, acknowledgedUnkeptPaths: [String] = []) async {
        guard await canStartDiscard(row: row) else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            let success = try await service.discardWorktree(
                at: row.path, branch: row.branch, base: row.base.branch, in: repositoryURL,
                acknowledgedUnkeptPaths: acknowledgedUnkeptPaths
            )
            undoManager.register(GitUndoEntryFactory.worktreeDiscard(success))
            postRepositoryDidChange([success.mainWorktree])
            banner = .info("Discarded \(row.displayTitle). Undo restores it.")
            await reload()
        } catch {
            banner = .error(error.localizedDescription)
        }
    }

    func discardPreview(for row: WorktreeDashboardRow) async -> WorktreeDiscardPreview {
        await service.worktreeDiscardPreview(path: row.path, branch: row.branch, base: row.base.branch, in: repositoryURL)
    }

    private func postRepositoryDidChange(_ urls: [URL]) {
        var seen: Set<String> = []
        for url in urls where seen.insert(WorktreeLabelStore.key(for: url)).inserted {
            NotificationCenter.default.post(name: .repositoryDidChange, object: nil, userInfo: ["repositoryURL": url])
        }
    }
}
