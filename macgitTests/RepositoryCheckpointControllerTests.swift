// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ start: Date = Date(timeIntervalSince1970: 1_700_000_000)) {
        self.current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock {
            current = current.addingTimeInterval(seconds)
        }
    }
}

@MainActor
private final class ManualTestScheduler {
    private struct ScheduledItem {
        let id: UUID
        let fireDate: Date
        let action: @MainActor () async -> Void
        var cancelled: Bool = false
    }

    let clock: FakeClock
    private var items: [ScheduledItem] = []

    init(clock: FakeClock) {
        self.clock = clock
    }

    func schedule(
        delay: TimeInterval,
        action: @escaping @MainActor () async -> Void
    ) -> Task<Void, Never> {
        let id = UUID()
        let fireDate = clock.now.addingTimeInterval(delay)
        items.append(ScheduledItem(id: id, fireDate: fireDate, action: action))
        return Task { @MainActor [weak self] in
            await withTaskCancellationHandler {
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 50_000_000)
                }
            } onCancel: {
                Task { @MainActor [weak self] in
                    self?.cancel(id: id)
                }
            }
        }
    }

    private func cancel(id: UUID) {
        if let index = items.firstIndex(where: { $0.id == id }) {
            items[index].cancelled = true
        }
    }

    func advance(by seconds: TimeInterval) async {
        // Yield briefly so any pending Task onCancel handlers propagate before evaluating due items.
        await Task.yield()
        clock.advance(by: seconds)
        while true {
            await Task.yield()
            let now = clock.now
            let nextIndex = items.enumerated()
                .filter { !$0.element.cancelled && $0.element.fireDate <= now }
                .min { $0.element.fireDate < $1.element.fireDate }?
                .offset
            guard let index = nextIndex else { break }
            let item = items.remove(at: index)
            await item.action()
        }
    }
}

private final class FakeCheckpointService: WorkingTreeCheckpointServing, @unchecked Sendable {
    struct CaptureCall: Equatable {
        let trigger: WorkingTreeCheckpointTrigger
        let label: String?
        let deduplicate: Bool
        let capturedAt: Date
    }

    private let lock = NSLock()
    var captureCalls: [CaptureCall] = []
    var pruneCount = 0
    var prunePolicies: [WorkingTreeCheckpointRetentionPolicy] = []
    var ignoredSet: Set<String> = []
    var appOriginatedFlag = false
    var automaticOverride: Bool? = nil
    var nextCaptureError: Error?
    var deduplicateNextCapture = false
    var storedCheckpoints: [WorkingTreeCheckpoint] = []
    var holdNextManualCapture = false
    private var heldCapture: CheckedContinuation<Void, Never>?

    var isHoldingCapture: Bool { lock.withLock { heldCapture != nil } }

    func releaseHeldCapture() {
        let continuation = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            defer { heldCapture = nil }
            return heldCapture
        }
        continuation?.resume()
    }

    func captureCheckpoint(
        in repositoryURL: URL,
        trigger: WorkingTreeCheckpointTrigger,
        label: String?,
        deduplicate: Bool,
        capturedAt: Date
    ) async throws -> WorkingTreeCheckpoint? {
        let shouldHold = lock.withLock { () -> Bool in
            guard trigger == .manual, holdNextManualCapture else { return false }
            holdNextManualCapture = false
            return true
        }
        if shouldHold {
            await withCheckedContinuation { continuation in
                lock.withLock { heldCapture = continuation }
            }
        }
        return try lock.withLock {
            captureCalls.append(CaptureCall(trigger: trigger, label: label, deduplicate: deduplicate, capturedAt: capturedAt))
            if let error = nextCaptureError {
                nextCaptureError = nil
                throw error
            }
            if deduplicate && deduplicateNextCapture {
                deduplicateNextCapture = false
                return nil
            }
            let index = storedCheckpoints.count + 1
            let id = String(format: "%013lld-%d", Int64(capturedAt.timeIntervalSince1970 * 1000), index)
            let cp = WorkingTreeCheckpoint(
                id: id,
                ref: GitStatusService.checkpointRefPrefix + id,
                commitHash: String(format: "%040x", index),
                worktreeTreeHash: String(format: "%040x", index + 1000),
                indexTreeHash: String(format: "%040x", index + 2000),
                headHash: String(repeating: "a", count: 40),
                branchName: "main",
                trigger: trigger,
                label: label,
                skippedPaths: [],
                capturedAt: capturedAt
            )
            storedCheckpoints.insert(cp, at: 0)
            return cp
        }
    }

    func captureTransientWorkingTreeSnapshot(in repositoryURL: URL) async throws -> WorkingTreeTransientSnapshot {
        WorkingTreeTransientSnapshot(
            commitHash: String(repeating: "b", count: 40),
            worktreeTreeHash: String(repeating: "c", count: 40),
            indexTreeHash: nil,
            headHash: String(repeating: "a", count: 40),
            branchName: "main",
            skippedPaths: []
        )
    }

    func listCheckpoints(in repositoryURL: URL) async throws -> [WorkingTreeCheckpoint] {
        lock.withLock { storedCheckpoints }
    }

    func deleteCheckpoint(ref: String, in repositoryURL: URL) async throws {
        lock.withLock { storedCheckpoints.removeAll { $0.ref == ref } }
    }

    @discardableResult
    func pruneCheckpoints(
        in repositoryURL: URL,
        policy: WorkingTreeCheckpointRetentionPolicy,
        now: Date
    ) async throws -> [String] {
        lock.withLock {
            pruneCount += 1
            prunePolicies.append(policy)
        }
        return []
    }

    func checkpointDiffStat(
        from baseRevision: String,
        to targetRevision: String,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointDiffStat {
        WorkingTreeCheckpointDiffStat(filesChanged: 1, insertions: 2, deletions: 1)
    }

    func ignoredPaths(from relativePaths: [String], in repositoryURL: URL) async throws -> Set<String> {
        lock.withLock { ignoredSet.intersection(relativePaths) }
    }

    var reflogEntry: HeadReflogEntry?

    func latestHeadReflogEntry(in repositoryURL: URL) async -> HeadReflogEntry? {
        lock.withLock { reflogEntry }
    }

    func gitDirectoryURL(in repositoryURL: URL) async throws -> URL {
        repositoryURL.appendingPathComponent(".git", isDirectory: true)
    }

    func checkpointAutomaticOverride(in repositoryURL: URL) async -> Bool? {
        lock.withLock { automaticOverride }
    }

    func planCheckpointRestore(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestorePlan {
        WorkingTreeCheckpointRestorePlan(
            target: target,
            scope: scope,
            pathsToRestore: [],
            pathsToDelete: [],
            willRestoreIndex: true,
            headMismatchWarning: false,
            currentHeadHash: target.headHash
        )
    }

    func restoreCheckpoint(
        target: WorkingTreeCheckpoint,
        scope: WorkingTreeCheckpointRestoreScope,
        restoreIndex: Bool,
        in repositoryURL: URL
    ) async throws -> WorkingTreeCheckpointRestoreResult {
        WorkingTreeCheckpointRestoreResult(
            targetCheckpoint: target,
            beforeRestoreCheckpoint: target,
            scope: scope,
            restoredIndex: restoreIndex,
            restoredPaths: [],
            deletedPaths: []
        )
    }

    nonisolated func isWorkingTreeMutationAppOriginated(in repositoryURL: URL, at date: Date) -> Bool {
        lock.withLock { appOriginatedFlag }
    }
}

@MainActor
final class RepositoryCheckpointControllerTests: XCTestCase {
    private let repoURL = URL(fileURLWithPath: "/tmp/fake-checkpoint-repo", isDirectory: true)

    func testBaselineSettleDebounceAndMinimumInterval() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )

        // Start captures baseline at t = 0.
        controller.start()
        await controller.waitForStartup()
        XCTAssertEqual(service.captureCalls.count, 1)
        XCTAssertEqual(service.pruneCount, 1)

        // Advance past minAutoInterval (30 s) so settle timing is tested directly.
        await scheduler.advance(by: 35)

        // Burst of edits at t = 35 and t = 38 -> settle deadline is 38 + 5 = 43.
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["a.swift"], requiresRescan: false))
        await scheduler.advance(by: 3)
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["b.swift"], requiresRescan: false))

        // At t = 42 (4 s after last edit), capture has NOT fired yet.
        await scheduler.advance(by: 4)
        XCTAssertEqual(service.captureCalls.count, 1)

        // At t = 43 (5 s after last edit), capture fires.
        await scheduler.advance(by: 1)
        XCTAssertEqual(service.captureCalls.count, 2)

        // Immediate edit at t = 45 settles at t = 50, but minAutoInterval (30 s from t = 43 -> t = 73) holds it.
        await scheduler.advance(by: 2)
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["c.swift"], requiresRescan: false))
        await scheduler.advance(by: 20) // t = 65
        XCTAssertEqual(service.captureCalls.count, 2)

        await scheduler.advance(by: 8) // t = 73
        XCTAssertEqual(service.captureCalls.count, 3)

        controller.stop()
    }

    func testPruningUsesThePolicyForTheAccountPlan() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )
        controller.retentionPolicyProvider = { .free }

        controller.start()
        await controller.waitForStartup()

        XCTAssertEqual(service.prunePolicies, [.free])
        controller.stop()
    }

    func testRetentionIsShortOnFreeAndLongerOnPro() {
        XCTAssertEqual(WorkingTreeCheckpointRetentionPolicy.free.maxAge, 6 * 60 * 60)
        XCTAssertEqual(WorkingTreeCheckpointRetentionPolicy.pro.maxAge, 3 * 24 * 60 * 60)
        XCTAssertEqual(
            WorkingTreeCheckpointRetentionPolicy.forPlan(extendedRetention: .allowed, isPlanKnown: true), .pro
        )
        XCTAssertEqual(
            WorkingTreeCheckpointRetentionPolicy.forPlan(extendedRetention: .denied(.requiresPro), isPlanKnown: true), .free
        )
        // A Pro account can look like Free while it loads; never prune with the shorter policy then.
        XCTAssertEqual(
            WorkingTreeCheckpointRetentionPolicy.forPlan(extendedRetention: .denied(.requiresPro), isPlanKnown: false), .pro
        )
    }

    func testExternalGitCommandThatRewritesTheWorkingTreeIsCapturedRightAway() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        service.reflogEntry = HeadReflogEntry(commitHash: "a1", subject: "commit: start", date: clock.now)
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )
        controller.start()
        await controller.waitForStartup()
        XCTAssertEqual(service.captureCalls.count, 1)

        // A commit moves HEAD but does not rewrite files: no extra checkpoint.
        await scheduler.advance(by: 2)
        service.reflogEntry = HeadReflogEntry(commitHash: "a2", subject: "commit: more", date: clock.now)
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: [], requiresRescan: false, headChanged: true))
        await scheduler.advance(by: 1)
        XCTAssertEqual(service.captureCalls.count, 1)

        // reset --hard from a terminal or agent is captured within a second, even though the
        // 30-second minimum spacing between automatic checkpoints has not passed.
        service.reflogEntry = HeadReflogEntry(commitHash: "a1", subject: "reset: moving to HEAD~1", date: clock.now)
        controller.handleFileSystemEvents(
            WorkingTreeChangeBatch(relativePaths: ["src/App.swift"], requiresRescan: false, headChanged: true)
        )
        await scheduler.advance(by: 1)
        XCTAssertEqual(service.captureCalls.count, 2)
        XCTAssertEqual(service.captureCalls.last?.trigger, .afterGitCommand)
        XCTAssertEqual(service.captureCalls.last?.label, "After reset: moving to HEAD~1")
        XCTAssertEqual(controller.lastExternalGitCommand?.subject, "reset: moving to HEAD~1")

        // The same reflog entry is handled once.
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: [], requiresRescan: false, headChanged: true))
        await scheduler.advance(by: 1)
        XCTAssertEqual(service.captureCalls.filter { $0.trigger == .afterGitCommand }.count, 1)

        // A checkout made by Commit+ itself is not reported.
        service.appOriginatedFlag = true
        service.reflogEntry = HeadReflogEntry(commitHash: "b1", subject: "checkout: moving from main to topic", date: clock.now)
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: [], requiresRescan: false, headChanged: true))
        await scheduler.advance(by: 1)
        XCTAssertEqual(service.captureCalls.filter { $0.trigger == .afterGitCommand }.count, 1)

        controller.stop()
    }

    func testChangesSettlingDuringAnotherCaptureAreCapturedAfterwards() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )

        controller.start()
        await controller.waitForStartup()
        await scheduler.advance(by: 40)
        XCTAssertEqual(service.captureCalls.count, 1)

        // A manual capture is still running when the automatic capture comes due.
        service.holdNextManualCapture = true
        let manual = Task { @MainActor in try? await controller.createManualCheckpoint(label: "manual") }
        for _ in 0..<20 where !service.isHoldingCapture { await Task.yield() }
        XCTAssertTrue(controller.isCaptureInFlight)

        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["a.swift"], requiresRescan: false))
        await scheduler.advance(by: 5)
        XCTAssertEqual(service.captureCalls.count, 1)

        service.releaseHeldCapture()
        _ = await manual.value
        XCTAssertEqual(service.captureCalls.count, 2)
        XCTAssertFalse(controller.isCaptureInFlight)

        // The pending changes were kept and are captured on the retry.
        await scheduler.advance(by: 5)
        XCTAssertEqual(service.captureCalls.count, 3)
        XCTAssertEqual(service.captureCalls.last?.trigger, .automatic)
        controller.stop()
    }

    func testLongContinuousBurstCapturesAtMaxBurstInterval() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )

        controller.start()
        await controller.waitForStartup()
        XCTAssertEqual(service.captureCalls.count, 1)

        await scheduler.advance(by: 40) // Past minAutoInterval

        // Simulate continuous edits every 2 s for 60 s so the 5 s settle window never completes.
        for step in 0..<30 {
            controller.handleFileSystemEvents(
                WorkingTreeChangeBatch(relativePaths: ["file-\(step).swift"], requiresRescan: false)
            )
            await scheduler.advance(by: 2)
        }

        // At 60 s from burst start, maxBurstInterval forces a checkpoint even without quiet time.
        XCTAssertEqual(service.captureCalls.count, 2)
        controller.stop()
    }

    func testSelfChangeSuppressionAndIgnoredPathFilter() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )

        controller.start()
        await controller.waitForStartup()
        await scheduler.advance(by: 40)
        XCTAssertEqual(service.captureCalls.count, 1)

        // App-originated mutation is dropped immediately.
        service.appOriginatedFlag = true
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["edited-by-app.swift"], requiresRescan: false))
        await scheduler.advance(by: 10)
        XCTAssertEqual(service.captureCalls.count, 1)

        // Ignored-only external changes are dropped after git check-ignore.
        service.appOriginatedFlag = false
        service.ignoredSet = ["DerivedData/Build.o", "node_modules/pkg/index.js"]
        controller.handleFileSystemEvents(
            WorkingTreeChangeBatch(relativePaths: ["DerivedData/Build.o", "node_modules/pkg/index.js"], requiresRescan: false)
        )
        await scheduler.advance(by: 10)
        XCTAssertEqual(service.captureCalls.count, 1)

        // Mixed ignored + non-ignored triggers capture.
        controller.handleFileSystemEvents(
            WorkingTreeChangeBatch(relativePaths: ["DerivedData/Build.o", "Sources/Real.swift"], requiresRescan: false)
        )
        await scheduler.advance(by: 6)
        XCTAssertEqual(service.captureCalls.count, 2)

        controller.stop()
    }

    func testFailureIsNonBlockingAndRetriesLater() async {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        service.nextCaptureError = GitError.commandFailed("index.lock exists")

        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { true },
            startsWatcher: false
        )

        controller.start()
        await controller.waitForStartup()
        XCTAssertEqual(controller.lastAutomaticFailureMessage, "index.lock exists")
        XCTAssertEqual(service.captureCalls.count, 1)

        // Retry fires after retryInterval (15 s) and clears failure on success.
        await scheduler.advance(by: 15)
        XCTAssertNil(controller.lastAutomaticFailureMessage)
        XCTAssertEqual(service.captureCalls.count, 2)

        controller.stop()
    }

    func testGlobalAndPerRepositorySettingsHonoredAndManualStillWorks() async throws {
        let clock = FakeClock()
        let scheduler = ManualTestScheduler(clock: clock)
        let service = FakeCheckpointService()
        var globalEnabled = false

        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            now: { clock.now },
            scheduleDelay: { scheduler.schedule(delay: $0, action: $1) },
            readGlobalAutomaticEnabled: { globalEnabled },
            startsWatcher: false
        )

        // Global OFF, repo unset -> no baseline or automatic capture.
        controller.start()
        await controller.waitForStartup()
        XCTAssertFalse(controller.isAutomaticCaptureEffectivelyEnabled)
        XCTAssertEqual(service.captureCalls.count, 0)

        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["a.swift"], requiresRescan: false))
        await scheduler.advance(by: 10)
        XCTAssertEqual(service.captureCalls.count, 0)

        // Manual checkpoint still works when automatic checkpoints are off.
        let manual = try await controller.createManualCheckpoint(label: "Manual while disabled")
        XCTAssertEqual(manual.trigger, .manual)
        XCTAssertEqual(manual.label, "Manual while disabled")
        XCTAssertEqual(service.captureCalls.count, 1)

        // Global ON, repo override OFF -> still disabled for this repo.
        globalEnabled = true
        service.automaticOverride = false
        await controller.reloadSettings()
        XCTAssertFalse(controller.isAutomaticCaptureEffectivelyEnabled)
        controller.handleFileSystemEvents(WorkingTreeChangeBatch(relativePaths: ["b.swift"], requiresRescan: false))
        await scheduler.advance(by: 10)
        XCTAssertEqual(service.captureCalls.count, 1)

        // Repo override unset (follows global ON) -> enables and captures baseline.
        service.automaticOverride = nil
        await controller.reloadSettings()
        XCTAssertTrue(controller.isAutomaticCaptureEffectivelyEnabled)
        XCTAssertEqual(service.captureCalls.count, 2)

        controller.stop()
    }

    func testRegistrySharesControllerPerWorktreePath() {
        let registry = RepositoryCheckpointControllerRegistry()
        let pathA = URL(fileURLWithPath: "/tmp/shared-wt-test", isDirectory: true)
        let pathB = URL(fileURLWithPath: "/tmp/other-wt-test", isDirectory: true)
        let service = FakeCheckpointService()

        let c1 = registry.retainController(for: pathA) {
            RepositoryCheckpointController(repositoryURL: $0, service: service, startsWatcher: false)
        }
        let c2 = registry.retainController(for: pathA) {
            RepositoryCheckpointController(repositoryURL: $0, service: service, startsWatcher: false)
        }
        let c3 = registry.retainController(for: pathB) {
            RepositoryCheckpointController(repositoryURL: $0, service: service, startsWatcher: false)
        }

        XCTAssertTrue(c1 === c2)
        XCTAssertFalse(c1 === c3)

        registry.releaseController(for: pathA)
        XCTAssertTrue(registry.existingController(for: pathA) === c1)

        registry.releaseController(for: pathA)
        XCTAssertNil(registry.existingController(for: pathA))

        registry.releaseController(for: pathB)
        XCTAssertNil(registry.existingController(for: pathB))
    }

    func testRefreshSurfacesAgentCheckpointsWithSessionLabels() async {
        let repoURL = URL(fileURLWithPath: "/tmp/agent-cp-controller-test", isDirectory: true)
        let service = FakeCheckpointService()
        let agentCheckpoint = WorkingTreeCheckpoint(
            id: "1700000000000-agent",
            ref: GitStatusService.checkpointRefPrefix + "1700000000000-agent",
            commitHash: String(repeating: "a", count: 40),
            worktreeTreeHash: String(repeating: "b", count: 40),
            indexTreeHash: String(repeating: "c", count: 40),
            headHash: String(repeating: "d", count: 40),
            branchName: "main",
            trigger: .agent,
            label: "Before refactor",
            sessionLabel: "Codex session 10:15",
            skippedPaths: [],
            capturedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )
        service.storedCheckpoints = [agentCheckpoint]

        let controller = RepositoryCheckpointController(
            repositoryURL: repoURL,
            service: service,
            startsWatcher: false
        )
        await controller.refreshCheckpoints()
        XCTAssertEqual(controller.checkpoints.count, 1)
        XCTAssertEqual(controller.checkpoints.first?.trigger, .agent)
        XCTAssertEqual(controller.checkpoints.first?.sessionLabel, "Codex session 10:15")
        XCTAssertEqual(controller.checkpoints.first?.trigger.displayName, "Agent")
        XCTAssertTrue(controller.checkpoints.first?.trigger.isAutoPrunable == true)
    }
}
