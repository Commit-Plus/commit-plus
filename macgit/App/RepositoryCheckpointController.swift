// SPDX-License-Identifier: AGPL-3.0-or-later
import Combine
import Foundation

extension Notification.Name {
    static let workingTreeCheckpointSettingsDidChange = Notification.Name("macgit.workingTreeCheckpointSettingsDidChange")
    static let createWorkingTreeCheckpoint = Notification.Name("macgit.createWorkingTreeCheckpoint")
    static let showWorkingTreeCheckpoints = Notification.Name("macgit.showWorkingTreeCheckpoints")
}

enum WorkingTreeCheckpointSettings {
    static let automaticEnabledKey = "checkpoints.automaticEnabled"

    static func isGlobalAutomaticEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: automaticEnabledKey) as? Bool ?? true
    }

    static func setGlobalAutomaticEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: automaticEnabledKey)
        NotificationCenter.default.post(name: .workingTreeCheckpointSettingsDidChange, object: nil)
    }

    static func restoreDefaults(in defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: automaticEnabledKey)
        NotificationCenter.default.post(name: .workingTreeCheckpointSettingsDidChange, object: nil)
    }
}

protocol WorkingTreeCheckpointServing: Sendable {
    func captureCheckpoint(
        in repositoryURL: URL,
        trigger: WorkingTreeCheckpointTrigger,
        label: String?,
        deduplicate: Bool,
        capturedAt: Date
    ) async throws -> WorkingTreeCheckpoint?

    func captureTransientWorkingTreeSnapshot(in repositoryURL: URL) async throws -> WorkingTreeTransientSnapshot
    func listCheckpoints(in repositoryURL: URL) async throws -> [WorkingTreeCheckpoint]
    func deleteCheckpoint(ref: String, in repositoryURL: URL) async throws

    @discardableResult
    func pruneCheckpoints(
        in repositoryURL: URL,
        policy: WorkingTreeCheckpointRetentionPolicy,
        now: Date
    ) async throws -> [String]

    func checkpointDiffStat(
        from baseRevision: String,
        to targetRevision: String,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointDiffStat

    func ignoredPaths(from relativePaths: [String], in repositoryURL: URL) async throws -> Set<String>
    func gitDirectoryURL(in repositoryURL: URL) async throws -> URL
    func latestHeadReflogEntry(in repositoryURL: URL) async -> HeadReflogEntry?
    func checkpointAutomaticOverride(in repositoryURL: URL) async -> Bool?

    func planCheckpointRestore(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestorePlan

    func restoreCheckpoint(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        restoreIndex: Bool,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestoreResult

    nonisolated func isWorkingTreeMutationAppOriginated(in repositoryURL: URL, at date: Date) -> Bool
}

extension GitStatusService: WorkingTreeCheckpointServing {
    func captureCheckpoint(
        in repositoryURL: URL,
        trigger: WorkingTreeCheckpointTrigger,
        label: String?,
        deduplicate: Bool,
        capturedAt: Date
    ) async throws -> WorkingTreeCheckpoint? {
        try await captureCheckpoint(
            in: repositoryURL,
            trigger: trigger,
            label: label,
            deduplicate: deduplicate,
            capturedAt: capturedAt,
            maxUntrackedFileSizeBytes: Self.defaultMaxUntrackedFileSizeBytes
        )
    }

    func captureTransientWorkingTreeSnapshot(in repositoryURL: URL) async throws -> WorkingTreeTransientSnapshot {
        try await captureTransientWorkingTreeSnapshot(
            in: repositoryURL,
            maxUntrackedFileSizeBytes: Self.defaultMaxUntrackedFileSizeBytes
        )
    }

    @discardableResult
    func pruneCheckpoints(
        in repositoryURL: URL,
        policy: WorkingTreeCheckpointRetentionPolicy,
        now: Date
    ) async throws -> [String] {
        try await pruneCheckpoints(
            in: repositoryURL,
            policy: policy,
            protectedRefs: nil,
            now: now
        )
    }

    nonisolated func isWorkingTreeMutationAppOriginated(in repositoryURL: URL, at date: Date) -> Bool {
        isWorkingTreeMutationAppOriginated(
            in: repositoryURL,
            at: date,
            graceWindow: GitWorktreeMutationTracker.defaultGraceWindow
        )
    }
}

/// Shares one `RepositoryCheckpointController` per worktree path across open windows so
/// duplicate windows for the same worktree do not run duplicate watchers or captures.
@MainActor
final class RepositoryCheckpointControllerRegistry {
    static let shared = RepositoryCheckpointControllerRegistry()

    private struct Entry {
        let controller: RepositoryCheckpointController
        var retainCount: Int
    }

    private var entries: [String: Entry] = [:]

    private static func key(for repositoryURL: URL) -> String {
        repositoryURL.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func retainController(
        for repositoryURL: URL,
        makeController: (@MainActor (URL) -> RepositoryCheckpointController)? = nil
    ) -> RepositoryCheckpointController {
        let key = Self.key(for: repositoryURL)
        if var existing = entries[key] {
            existing.retainCount += 1
            entries[key] = existing
            return existing.controller
        }
        let controller = makeController?(repositoryURL)
            ?? RepositoryCheckpointController(repositoryURL: repositoryURL)
        entries[key] = Entry(controller: controller, retainCount: 1)
        controller.start()
        return controller
    }

    func releaseController(for repositoryURL: URL) {
        let key = Self.key(for: repositoryURL)
        guard var existing = entries[key] else { return }
        if existing.retainCount <= 1 {
            existing.controller.stop()
            entries.removeValue(forKey: key)
        } else {
            existing.retainCount -= 1
            entries[key] = existing
        }
    }

    func existingController(for repositoryURL: URL) -> RepositoryCheckpointController? {
        entries[Self.key(for: repositoryURL)]?.controller
    }
}

@MainActor
final class RepositoryCheckpointController: ObservableObject {
    struct Configuration: Sendable {
        var settleInterval: TimeInterval = 5.0
        var maxBurstInterval: TimeInterval = 60.0
        var minAutoInterval: TimeInterval = 30.0
        var retryInterval: TimeInterval = 15.0
        /// How long to wait after HEAD changes before reading the reflog, so a command that
        /// writes several files has finished.
        var headChangeSettleInterval: TimeInterval = 1.0
        /// Used until a window provides the account's plan through `retentionPolicyProvider`.
        var retentionPolicy: WorkingTreeCheckpointRetentionPolicy = .pro
    }

    typealias DelayScheduler = @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () async -> Void) -> Task<Void, Never>

    let repositoryURL: URL

    @Published private(set) var checkpoints: [WorkingTreeCheckpoint] = []
    @Published private(set) var diffStatsByID: [String: WorkingTreeCheckpointDiffStat] = [:]
    @Published private(set) var isLoadingTimeline = false
    @Published private(set) var isCaptureInFlight = false
    @Published private(set) var lastAutomaticCaptureAt: Date?
    @Published private(set) var lastAutomaticFailureMessage: String?
    @Published private(set) var lastAutomaticFailureAt: Date?
    /// The last Git command run outside Commit+ that rewrote the working tree, if any this session.
    @Published private(set) var lastExternalGitCommand: HeadReflogEntry?
    @Published private(set) var repositoryAutomaticOverride: Bool?
    @Published private(set) var globalAutomaticEnabled: Bool

    /// Supplies the retention policy for the signed-in account's plan, read at each prune.
    var retentionPolicyProvider: (@MainActor () -> WorkingTreeCheckpointRetentionPolicy)?

    private var retentionPolicy: WorkingTreeCheckpointRetentionPolicy {
        retentionPolicyProvider?() ?? configuration.retentionPolicy
    }

    var isAutomaticCaptureEffectivelyEnabled: Bool {
        repositoryAutomaticOverride ?? globalAutomaticEnabled
    }

    private let service: any WorkingTreeCheckpointServing
    private let configuration: Configuration
    private let now: @Sendable () -> Date
    private let scheduleDelay: DelayScheduler
    private let readGlobalAutomaticEnabled: @MainActor () -> Bool
    private let startsWatcher: Bool

    private var isStarted = false
    private var watcher: WorkingTreeChangeWatcher?
    private var startupTask: Task<Void, Never>?
    private var pendingCaptureTask: Task<Void, Never>?
    private var pendingCaptureDeadline: Date?
    private var retryTask: Task<Void, Never>?
    private var headCheckTask: Task<Void, Never>?
    /// The newest HEAD reflog entry already accounted for, so each Git command is handled once.
    private var lastSeenReflogEntry: HeadReflogEntry?
    /// Whether a HEAD change since the last reflog check came from outside Commit+.
    private var pendingHeadChangeIsExternal = false
    private var diffStatTasks: [String: Task<Void, Never>] = [:]
    private var settingsObserver: NSObjectProtocol?
    private var repositoryChangeObserver: NSObjectProtocol?

    private var activeCaptureCount = 0 {
        didSet { isCaptureInFlight = activeCaptureCount > 0 }
    }

    private var pendingPaths: Set<String> = []
    private var pendingRequiresRescan = false
    private var firstPendingChangeAt: Date?
    private var lastPendingChangeAt: Date?

    init(
        repositoryURL: URL,
        service: any WorkingTreeCheckpointServing = GitStatusService.shared,
        configuration: Configuration = Configuration(),
        now: @escaping @Sendable () -> Date = { Date() },
        scheduleDelay: @escaping DelayScheduler = RepositoryCheckpointController.liveScheduler,
        readGlobalAutomaticEnabled: @escaping @MainActor () -> Bool = {
            WorkingTreeCheckpointSettings.isGlobalAutomaticEnabled()
        },
        startsWatcher: Bool = true
    ) {
        self.repositoryURL = repositoryURL
        self.service = service
        self.configuration = configuration
        self.now = now
        self.scheduleDelay = scheduleDelay
        self.readGlobalAutomaticEnabled = readGlobalAutomaticEnabled
        self.startsWatcher = startsWatcher
        self.globalAutomaticEnabled = readGlobalAutomaticEnabled()
    }

    deinit {
        startupTask?.cancel()
        pendingCaptureTask?.cancel()
        retryTask?.cancel()
        headCheckTask?.cancel()
        for task in diffStatTasks.values {
            task.cancel()
        }
        watcher?.stop()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
        }
        if let repositoryChangeObserver {
            NotificationCenter.default.removeObserver(repositoryChangeObserver)
        }
    }

    static func liveScheduler(
        delay: TimeInterval,
        action: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        Task { @MainActor in
            if delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return }
            await action()
        }
    }

    // MARK: - Lifecycle

    func start() {
        guard !isStarted else { return }
        isStarted = true

        settingsObserver = NotificationCenter.default.addObserver(
            forName: .workingTreeCheckpointSettingsDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.reloadSettings()
            }
        }

        // Undo/redo and other windows change checkpoints (for example a before-restore capture);
        // keep the timeline current when the repository reports a change.
        let observedRepository = repositoryURL.resolvingSymlinksInPath().standardizedFileURL
        repositoryChangeObserver = NotificationCenter.default.addObserver(
            forName: .repositoryDidChange,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let changedURL = notification.userInfo?["repositoryURL"] as? URL,
                  changedURL.resolvingSymlinksInPath().standardizedFileURL == observedRepository else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isStarted else { return }
                await self.refreshCheckpoints()
            }
        }

        startupTask = Task { @MainActor [weak self] in
            await self?.performStartup()
        }
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        startupTask?.cancel()
        startupTask = nil
        pendingCaptureTask?.cancel()
        pendingCaptureTask = nil
        pendingCaptureDeadline = nil
        retryTask?.cancel()
        retryTask = nil
        headCheckTask?.cancel()
        headCheckTask = nil
        pendingHeadChangeIsExternal = false
        for task in diffStatTasks.values {
            task.cancel()
        }
        diffStatTasks.removeAll()
        watcher?.stop()
        watcher = nil
        clearPendingChangeState()
        if let settingsObserver {
            NotificationCenter.default.removeObserver(settingsObserver)
            self.settingsObserver = nil
        }
        if let repositoryChangeObserver {
            NotificationCenter.default.removeObserver(repositoryChangeObserver)
            self.repositoryChangeObserver = nil
        }
    }

    func waitForStartup() async {
        await startupTask?.value
    }

    private func performStartup() async {
        globalAutomaticEnabled = readGlobalAutomaticEnabled()
        repositoryAutomaticOverride = await service.checkpointAutomaticOverride(in: repositoryURL)
        guard isStarted, !Task.isCancelled else { return }

        if startsWatcher {
            let gitDir = try? await service.gitDirectoryURL(in: repositoryURL)
            guard isStarted, !Task.isCancelled else { return }
            let watcher = WorkingTreeChangeWatcher { [weak self] batch in
                Task { @MainActor [weak self] in
                    self?.handleFileSystemEvents(batch)
                }
            }
            watcher.watch(worktreeURL: repositoryURL, gitDirectoryURL: gitDir)
            self.watcher = watcher
        }

        lastSeenReflogEntry = await service.latestHeadReflogEntry(in: repositoryURL)
        guard isStarted, !Task.isCancelled else { return }

        await refreshCheckpoints()
        guard isStarted, !Task.isCancelled else { return }

        if isAutomaticCaptureEffectivelyEnabled {
            await performAutomaticCapture(isBaseline: true)
        } else {
            _ = try? await service.pruneCheckpoints(
                in: repositoryURL,
                policy: retentionPolicy,
                now: now()
            )
            await refreshCheckpoints()
        }
    }

    func reloadSettings() async {
        let wasEnabled = isAutomaticCaptureEffectivelyEnabled
        globalAutomaticEnabled = readGlobalAutomaticEnabled()
        repositoryAutomaticOverride = await service.checkpointAutomaticOverride(in: repositoryURL)
        let isNowEnabled = isAutomaticCaptureEffectivelyEnabled

        if !isNowEnabled {
            pendingCaptureTask?.cancel()
            pendingCaptureTask = nil
            pendingCaptureDeadline = nil
            retryTask?.cancel()
            retryTask = nil
            clearPendingChangeState()
        } else if !wasEnabled, isStarted {
            // Git commands run while capture was off are not reported afterwards.
            lastSeenReflogEntry = await service.latestHeadReflogEntry(in: repositoryURL)
            await performAutomaticCapture(isBaseline: true)
        }
    }

    // MARK: - Watcher Event Handling & Debounce State Machine

    func handleFileSystemEvents(_ batch: WorkingTreeChangeBatch, at eventDate: Date? = nil) {
        guard isStarted, !batch.isEmpty else { return }
        guard isAutomaticCaptureEffectivelyEnabled else { return }

        let timestamp = eventDate ?? now()
        let isAppOriginated = service.isWorkingTreeMutationAppOriginated(in: repositoryURL, at: timestamp)
        if batch.headChanged {
            scheduleHeadCheck(isExternal: !isAppOriginated)
        }
        if isAppOriginated {
            return
        }
        guard batch.requiresRescan || !batch.relativePaths.isEmpty else { return }

        if batch.requiresRescan {
            pendingRequiresRescan = true
        }
        pendingPaths.formUnion(batch.relativePaths)

        if firstPendingChangeAt == nil {
            firstPendingChangeAt = timestamp
        }
        lastPendingChangeAt = timestamp

        schedulePendingCapture(relativeTo: timestamp)
    }

    // MARK: - Git Commands Run Outside Commit+

    private func scheduleHeadCheck(isExternal: Bool) {
        if isExternal { pendingHeadChangeIsExternal = true }
        headCheckTask?.cancel()
        headCheckTask = scheduleDelay(configuration.headChangeSettleInterval) { [weak self] in
            await self?.checkHeadReflog()
        }
    }

    /// Captures a checkpoint right after a Git command run outside Commit+, such as
    /// `reset --hard` or a checkout, replaced working-tree files. Git offers no hook before such a
    /// command overwrites files, so the checkpoint before this one holds the replaced state.
    private func checkHeadReflog() async {
        headCheckTask = nil
        guard isStarted else { return }
        guard !isCaptureInFlight else {
            // Keep the pending change and check again once the running capture has finished.
            scheduleHeadCheck(isExternal: pendingHeadChangeIsExternal)
            return
        }
        let isExternal = pendingHeadChangeIsExternal
        pendingHeadChangeIsExternal = false

        guard let entry = await service.latestHeadReflogEntry(in: repositoryURL),
              entry != lastSeenReflogEntry else { return }
        lastSeenReflogEntry = entry
        guard isExternal, entry.rewritesWorkingTree,
              isStarted, isAutomaticCaptureEffectivelyEnabled else { return }

        lastExternalGitCommand = entry
        await performAutomaticCapture(
            isBaseline: false,
            trigger: .afterGitCommand,
            label: "After \(entry.subject)"
        )
    }

    private func schedulePendingCapture(relativeTo currentTime: Date) {
        guard let firstChange = firstPendingChangeAt,
              let lastChange = lastPendingChangeAt else {
            return
        }

        let settleDeadline = lastChange.addingTimeInterval(configuration.settleInterval)
        let maxBurstDeadline = firstChange.addingTimeInterval(configuration.maxBurstInterval)
        let minSpacingDeadline = lastAutomaticCaptureAt?
            .addingTimeInterval(configuration.minAutoInterval) ?? .distantPast

        let targetFireDate = max(min(settleDeadline, maxBurstDeadline), minSpacingDeadline)
        let delay = max(0, targetFireDate.timeIntervalSince(currentTime))

        if let existingDeadline = pendingCaptureDeadline,
           abs(existingDeadline.timeIntervalSince(targetFireDate)) < 0.01,
           pendingCaptureTask != nil {
            return
        }

        pendingCaptureTask?.cancel()
        pendingCaptureDeadline = targetFireDate
        pendingCaptureTask = scheduleDelay(delay) { [weak self] in
            await self?.fireScheduledAutomaticCapture()
        }
    }

    private func fireScheduledAutomaticCapture() async {
        pendingCaptureTask = nil
        pendingCaptureDeadline = nil

        guard isStarted, isAutomaticCaptureEffectivelyEnabled else {
            clearPendingChangeState()
            return
        }

        guard !isCaptureInFlight else {
            // Never run two captures for one worktree at once, but keep the pending changes and
            // try again once the running capture has had time to finish, so the end state of a
            // burst is still captured.
            let retryDate = now().addingTimeInterval(configuration.settleInterval)
            pendingCaptureDeadline = retryDate
            pendingCaptureTask = scheduleDelay(configuration.settleInterval) { [weak self] in
                await self?.fireScheduledAutomaticCapture()
            }
            return
        }

        let capturedPaths = Array(pendingPaths)
        let requiresRescan = pendingRequiresRescan
        clearPendingChangeState()

        if !requiresRescan, !capturedPaths.isEmpty {
            if let ignored = try? await service.ignoredPaths(from: capturedPaths, in: repositoryURL),
               capturedPaths.allSatisfy({ ignored.contains($0) }) {
                return
            }
        }

        await performAutomaticCapture(isBaseline: false)
    }

    private func performAutomaticCapture(
        isBaseline: Bool,
        trigger: WorkingTreeCheckpointTrigger = .automatic,
        label: String? = nil
    ) async {
        guard isStarted, isAutomaticCaptureEffectivelyEnabled else { return }
        guard !isCaptureInFlight else { return }

        retryTask?.cancel()
        retryTask = nil
        activeCaptureCount += 1
        defer { activeCaptureCount -= 1 }

        let captureTime = now()
        do {
            let captured = try await service.captureCheckpoint(
                in: repositoryURL,
                trigger: trigger,
                label: label,
                deduplicate: true,
                capturedAt: captureTime
            )
            lastAutomaticFailureMessage = nil
            lastAutomaticFailureAt = nil
            if captured != nil {
                lastAutomaticCaptureAt = captureTime
                _ = try? await service.pruneCheckpoints(
                    in: repositoryURL,
                    policy: retentionPolicy,
                    now: now()
                )
                await refreshCheckpoints()
            } else if isBaseline {
                // Still prune stale checkpoints on startup even when baseline was deduplicated.
                _ = try? await service.pruneCheckpoints(
                    in: repositoryURL,
                    policy: retentionPolicy,
                    now: now()
                )
                await refreshCheckpoints()
            }
        } catch {
            // Spec: automatic checkpoint failures are non-blocking, recorded where the user can
            // see them, and retried later without modal interruption.
            lastAutomaticFailureMessage = error.localizedDescription
            lastAutomaticFailureAt = now()
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard isStarted, isAutomaticCaptureEffectivelyEnabled else { return }
        retryTask?.cancel()
        retryTask = scheduleDelay(configuration.retryInterval) { [weak self] in
            guard let self else { return }
            self.retryTask = nil
            await self.performAutomaticCapture(isBaseline: false)
        }
    }

    private func clearPendingChangeState() {
        pendingPaths.removeAll()
        pendingRequiresRescan = false
        firstPendingChangeAt = nil
        lastPendingChangeAt = nil
    }

    // MARK: - Timeline & User Actions

    func refreshCheckpoints() async {
        isLoadingTimeline = true
        defer { isLoadingTimeline = false }
        if let listed = try? await service.listCheckpoints(in: repositoryURL) {
            let validIDs = Set(listed.map(\.id))
            diffStatsByID = diffStatsByID.filter { validIDs.contains($0.key) }
            checkpoints = listed
        }
    }

    /// Creates a manual checkpoint even when automatic checkpoints are turned off.
    @discardableResult
    func createManualCheckpoint(label: String?) async throws -> WorkingTreeCheckpoint {
        activeCaptureCount += 1
        defer { activeCaptureCount -= 1 }

        guard let checkpoint = try await service.captureCheckpoint(
            in: repositoryURL,
            trigger: .manual,
            label: label,
            deduplicate: false,
            capturedAt: now()
        ) else {
            throw GitError.commandFailed("Could not create checkpoint.")
        }
        await refreshCheckpoints()
        return checkpoint
    }

    func deleteCheckpoint(_ checkpoint: WorkingTreeCheckpoint) async throws {
        try await service.deleteCheckpoint(ref: checkpoint.ref, in: repositoryURL)
        diffStatsByID.removeValue(forKey: checkpoint.id)
        await refreshCheckpoints()
    }

    func previousCheckpoint(before checkpoint: WorkingTreeCheckpoint) -> WorkingTreeCheckpoint? {
        guard let index = checkpoints.firstIndex(where: { $0.id == checkpoint.id }),
              index + 1 < checkpoints.count else {
            return nil
        }
        return checkpoints[index + 1]
    }

    func loadDiffStatIfNeeded(for checkpoint: WorkingTreeCheckpoint) {
        guard diffStatsByID[checkpoint.id] == nil,
              diffStatTasks[checkpoint.id] == nil,
              let previous = previousCheckpoint(before: checkpoint) else {
            return
        }
        let checkpointID = checkpoint.id
        let baseTree = previous.worktreeTreeHash
        let targetTree = checkpoint.worktreeTreeHash
        diffStatTasks[checkpointID] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.diffStatTasks.removeValue(forKey: checkpointID) }
            if let stat = try? await self.service.checkpointDiffStat(
                from: baseTree,
                to: targetTree,
                in: self.repositoryURL
            ), !Task.isCancelled {
                self.diffStatsByID[checkpointID] = stat
            }
        }
    }

    func planRestore(
        checkpoint: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope
    ) async throws -> WorkingTreeCheckpointRestorePlan {
        try await service.planCheckpointRestore(
            target: checkpoint,
            scope: scope,
            in: repositoryURL
        )
    }

    func restore(
        checkpoint: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        undoManager: GitUndoManager?,
        syncState: SyncState?,
        actor: GitUndoActor? = nil
    ) async throws -> WorkingTreeCheckpointRestoreResult {
        let result = try await service.restoreCheckpoint(
            target: checkpoint,
            scope: scope,
            restoreIndex: true,
            in: repositoryURL
        )

        // Register undo only after restore succeeds.
        if let undoManager {
            undoManager.register(
                GitUndoEntryFactory.restoreCheckpoint(
                    repositoryURL: repositoryURL,
                    result: result,
                    actor: actor
                )
            )
        } else {
            RepositoryWindowContext.registerTransferredUndo(
                GitUndoEntryFactory.restoreCheckpoint(
                    repositoryURL: repositoryURL,
                    result: result,
                    actor: actor
                )
            )
        }

        await refreshCheckpoints()
        await GitStatusService.shared.invalidateBranchListCache(in: repositoryURL)

        if let syncState {
            await syncState.refresh(repositoryURL: repositoryURL, force: true)
        }
        await RepositoryWindowContext.refreshRepository(at: repositoryURL, force: true)

        NotificationCenter.default.post(
            name: .repositoryDidChange,
            object: nil,
            userInfo: ["repositoryURL": repositoryURL]
        )
        NotificationCenter.default.post(
            name: .repositoryLocalStateDidRefresh,
            object: nil,
            userInfo: ["repositoryURL": repositoryURL]
        )

        return result
    }
}
