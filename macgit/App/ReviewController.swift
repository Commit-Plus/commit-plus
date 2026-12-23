// SPDX-License-Identifier: AGPL-3.0-or-later
import Combine
import Foundation

extension Notification.Name {
    static let showReviewChanges = Notification.Name("macgit.showReviewChanges")
    /// Posted after the risk rules were saved, so open review windows evaluate again.
    static let reviewRiskRulesDidChange = Notification.Name("macgit.reviewRiskRulesDidChange")
}

/// Coordinates one Review Changes window: the loaded review, selection, reviewed marks, accept and
/// reject actions with their undo entries, the split plan and the AI helpers. Views only present
/// its state and call its methods.
@MainActor
final class ReviewController: ObservableObject {
    enum Banner: Equatable {
        case info(String)
        case error(String)
    }

    enum Mode: String, CaseIterable, Identifiable {
        case review
        case split

        var id: String { rawValue }
    }

    enum RiskFilter: String, CaseIterable, Identifiable {
        case all
        case withRisks
        case notReviewed

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All Changes"
            case .withRisks: "With Risks"
            case .notReviewed: "Not Reviewed"
            }
        }
    }

    struct SplitGroupDraft: Identifiable, Equatable {
        let id: UUID
        var message: String
        var unitIDs: [String]

        init(id: UUID = UUID(), message: String = "", unitIDs: [String] = []) {
            self.id = id
            self.message = message
            self.unitIDs = unitIDs
        }
    }

    struct AIPanel: Equatable {
        var title: String
        var text: String
        var isRunning: Bool
        var notice: String?
        var error: String?
    }

    struct SplitSummary: Equatable {
        let commitCount: Int
        let unassignedCount: Int
    }

    let repositoryURL: URL
    /// The branch a branch-scope review compares with, when one is known.
    @Published private(set) var baseBranch: String?

    private let service: GitStatusService
    private let undoManager: GitUndoManager
    private let aiProviderController: AIProviderController
    private let ruleStore: ReviewRiskRuleStore
    private let reloadDelay: TimeInterval
    private let startsWatcher: Bool
    private let isPlanAllowed: () -> Bool
    /// Asks about committing to a protected branch, like every other commit in the app.
    private let authorizeCommit: () async -> Bool
    private let onRequireUpgrade: () -> Void

    @Published private(set) var scope: ReviewScope
    @Published private(set) var snapshot: ReviewSnapshot?
    @Published private(set) var findings: [ReviewRiskFinding] = [] {
        didSet {
            findingsByUnit = Dictionary(grouping: findings.filter { $0.unitID != nil }, by: { $0.unitID ?? "" })
            findingsByPath = Dictionary(grouping: findings, by: \.path)
        }
    }
    @Published private(set) var reviewedIDs: Set<String> = []
    @Published private(set) var isLoading = false
    @Published private(set) var isBusy = false
    @Published private(set) var loadError: String?
    @Published var banner: Banner?
    @Published var mode: Mode = .review
    @Published var riskFilter: RiskFilter = .all
    @Published private(set) var selectedFilePath: String?
    @Published private(set) var selectedUnitID: String?
    @Published private(set) var focusToken = 0
    @Published private(set) var expectedArea: [String] = []

    @Published private(set) var groups: [SplitGroupDraft] = []
    @Published private(set) var planIsEdited = false
    /// AI groups that arrived after the plan was changed, waiting for the user's decision.
    @Published private(set) var pendingSuggestions: [ReviewGroupSuggestion]?
    @Published var skipHooks = false
    @Published var selectedGroupID: UUID?

    @Published private(set) var aiPanel: AIPanel?
    @Published private(set) var isAIRunning = false

    private(set) var findingsByUnit: [String: [ReviewRiskFinding]] = [:]
    private(set) var findingsByPath: [String: [ReviewRiskFinding]] = [:]
    /// Reload generation; results of older generations are dropped.
    private(set) var generation = 0
    /// Number of loads that ended up changing the published review, for tests.
    private(set) var publishCount = 0
    private var riskGeneration = 0
    private var pendingReload: Task<Void, Never>?
    private var persistTask: Task<Void, Never>?
    private var aiTask: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []
    private var watcher: WorkingTreeChangeWatcher?
    private var isStarted = false
    private var planWasStarted = false

    init(
        repositoryURL: URL,
        scope: ReviewScope = .uncommitted,
        baseBranch: String? = nil,
        undoManager: GitUndoManager,
        aiProviderController: AIProviderController,
        service: GitStatusService = .shared,
        ruleStore: ReviewRiskRuleStore = ReviewRiskRuleStore(),
        reloadDelay: TimeInterval = 0.6,
        startsWatcher: Bool = true,
        isPlanAllowed: @escaping () -> Bool,
        authorizeCommit: @escaping () async -> Bool = { true },
        onRequireUpgrade: @escaping () -> Void = {}
    ) {
        self.repositoryURL = repositoryURL
        self.scope = scope
        self.baseBranch = baseBranch
        self.undoManager = undoManager
        self.aiProviderController = aiProviderController
        self.service = service
        self.ruleStore = ruleStore
        self.reloadDelay = reloadDelay
        self.startsWatcher = startsWatcher
        self.isPlanAllowed = isPlanAllowed
        self.authorizeCommit = authorizeCommit
        self.onRequireUpgrade = onRequireUpgrade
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
        observers.append(center.addObserver(forName: .reviewRiskRulesDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.riskRulesDidChange() }
        })
        if startsWatcher {
            let watcher = WorkingTreeChangeWatcher { [weak self] batch in
                guard !batch.isEmpty else { return }
                Task { @MainActor in self?.scheduleReload() }
            }
            watcher.watch(worktreeURL: repositoryURL)
            self.watcher = watcher
        }
        Task { await reload() }
    }

    func stop() {
        isStarted = false
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
        watcher?.stop()
        watcher = nil
        pendingReload?.cancel()
        pendingReload = nil
        aiTask?.cancel()
        aiTask = nil
        generation += 1
    }

    private func riskRulesDidChange() {
        Task { await reevaluateRisks() }
    }

    private func repositoryNotification(for url: URL?) {
        guard isStarted else { return }
        if let url, WorktreeLabelStore.key(for: url) != WorktreeLabelStore.key(for: repositoryURL) { return }
        scheduleReload()
    }

    /// Open windows post a refresh notice after every local refresh, which happens on each file
    /// change; coalesce them into one load.
    func scheduleReload() {
        guard isStarted, pendingReload == nil else { return }
        pendingReload = Task { [weak self, delay = reloadDelay] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.pendingReload = nil
            await self.reload()
        }
    }

    // MARK: - Loading

    /// Loads the review. A load that finds exactly what is already shown publishes nothing.
    func reload() async {
        generation += 1
        let token = generation
        let requestedScope = scope
        isLoading = snapshot == nil
        do {
            let loaded = try await service.loadReview(scope: requestedScope, in: repositoryURL)
            guard token == generation else { return }
            let store = try await service.reviewStateStore(in: repositoryURL)
            let area = store.expectedArea
            if let current = snapshot, loadError == nil, Self.isSame(current, loaded), area == expectedArea {
                isLoading = false
                return
            }
            let rules = ruleStore.rules()
            let evaluated = try await Task.detached(priority: .userInitiated) {
                try ReviewRiskEvaluator.evaluate(files: loaded.files, rules: rules, expectedArea: area)
            }.value
            guard token == generation, requestedScope == scope else { return }
            publish(loaded, findings: evaluated, expectedArea: area, store: store)
        } catch is CancellationError {
            return
        } catch {
            guard token == generation else { return }
            loadError = error.localizedDescription
            isLoading = false
        }
    }

    nonisolated static func isSame(_ lhs: ReviewSnapshot, _ rhs: ReviewSnapshot) -> Bool {
        lhs.scope == rhs.scope && lhs.baseCommit == rhs.baseCommit
            && lhs.worktreeTreeHash == rhs.worktreeTreeHash && lhs.indexTreeHash == rhs.indexTreeHash
            && lhs.headHash == rhs.headHash
    }

    private func publish(_ loaded: ReviewSnapshot, findings evaluated: [ReviewRiskFinding], expectedArea area: [String], store: ReviewStateStore) {
        let previous = snapshot
        publishCount += 1
        loadError = nil
        isLoading = false
        snapshot = loaded
        findings = evaluated
        expectedArea = area

        let validIDs = Set(loaded.units.map(\.id))
        // Marks set in this window may still be on their way to the store.
        let stored = previous == nil ? store.reviewedUnitIDs(scope: loaded.scope) : reviewedIDs
        let kept = loaded.isTruncated ? stored : stored.intersection(validIDs)
        reviewedIDs = kept
        if kept != stored { schedulePersist() }

        reconcileSelection(previous: previous, loaded: loaded)
        reconcilePlan(with: loaded)
    }

    private func reconcileSelection(previous: ReviewSnapshot?, loaded: ReviewSnapshot) {
        guard !loaded.files.isEmpty else {
            selectedFilePath = nil
            selectedUnitID = nil
            return
        }
        if let path = selectedFilePath, loaded.file(at: path) != nil {
            // Keep the file; keep the unit when it still exists.
            if let id = selectedUnitID, loaded.unit(withID: id) != nil { return }
            selectedUnitID = loaded.file(at: path)?.units.first?.id
            return
        }
        let oldIndex = selectedFilePath.flatMap { path in previous?.files.firstIndex { $0.path == path } } ?? 0
        let file = loaded.files[min(oldIndex, loaded.files.count - 1)]
        selectedFilePath = file.path
        selectedUnitID = file.units.first?.id
    }

    func setScope(_ newScope: ReviewScope) {
        if case .branch(let base) = newScope { baseBranch = base }
        guard newScope != scope else { return }
        closeAI()
        scope = newScope
        snapshot = nil
        loadError = nil
        findings = []
        reviewedIDs = []
        selectedFilePath = nil
        selectedUnitID = nil
        groups = []
        pendingSuggestions = nil
        planIsEdited = false
        planWasStarted = false
        if newScope.isReadOnly { mode = .review }
        Task { await reload() }
    }

    // MARK: - Derived state

    var files: [ReviewFile] { snapshot?.files ?? [] }
    var isReadOnly: Bool { scope.isReadOnly }
    var units: [ReviewUnit] { snapshot?.units ?? [] }

    var selectedFile: ReviewFile? {
        selectedFilePath.flatMap { snapshot?.file(at: $0) }
    }

    var selectedUnit: ReviewUnit? {
        selectedUnitID.flatMap { snapshot?.unit(withID: $0) }
    }

    var visibleFiles: [ReviewFile] {
        switch riskFilter {
        case .all: files
        case .withRisks: files.filter { !(findingsByPath[$0.path] ?? []).isEmpty }
        case .notReviewed: files.filter { file in file.units.contains { !reviewedIDs.contains($0.id) } }
        }
    }

    var reviewedCount: Int { units.filter { reviewedIDs.contains($0.id) }.count }
    var totalCount: Int { units.count }

    func isReviewed(_ unit: ReviewUnit) -> Bool { reviewedIDs.contains(unit.id) }
    func isAccepted(_ unit: ReviewUnit) -> Bool { snapshot?.acceptedUnitIDs.contains(unit.id) ?? false }

    func findings(forUnit id: String) -> [ReviewRiskFinding] { findingsByUnit[id] ?? [] }
    func findings(forFile path: String) -> [ReviewRiskFinding] { findingsByPath[path] ?? [] }
    /// Findings that concern the whole file, not one of its hunks.
    func fileLevelFindings(_ path: String) -> [ReviewRiskFinding] {
        // A whole-file unit has no controls of its own, so its findings belong to the file header.
        let wholeFileIDs = Set((snapshot?.file(at: path)?.units ?? []).filter(\.isWholeFile).map(\.id))
        return (findingsByPath[path] ?? []).filter { finding in finding.unitID.map(wholeFileIDs.contains) ?? true }
    }

    func highestSeverity(forFile path: String) -> ReviewRiskSeverity? {
        ReviewRiskEvaluator.highestSeverity(of: findings(forFile: path))
    }

    var riskRules: [ReviewRiskRule] { ruleStore.rules() }

    // MARK: - Selection

    func selectFile(_ path: String?) {
        guard path != selectedFilePath else { return }
        selectedFilePath = path
        selectedUnitID = path.flatMap { snapshot?.file(at: $0)?.units.first?.id }
    }

    func selectUnit(_ id: String?) {
        guard let id, let file = snapshot?.file(containing: id) else {
            selectedUnitID = nil
            return
        }
        selectedFilePath = file.path
        selectedUnitID = id
    }

    /// The next change after the selection that is not reviewed yet, wrapping around.
    func nextUnreviewedUnitID() -> String? {
        let ordered = units
        guard !ordered.isEmpty else { return nil }
        let start = selectedUnitID.flatMap { id in ordered.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        for offset in 0..<ordered.count {
            let unit = ordered[(start + offset) % ordered.count]
            if !reviewedIDs.contains(unit.id) { return unit.id }
        }
        return nil
    }

    @discardableResult
    func goToNextUnreviewed() -> Bool {
        guard let id = nextUnreviewedUnitID() else {
            banner = .info("Everything is reviewed.")
            return false
        }
        selectUnit(id)
        focusToken += 1
        return true
    }

    // MARK: - Reviewed marks

    func setReviewed(_ ids: Set<String>, reviewed: Bool) async {
        if reviewed { reviewedIDs.formUnion(ids) } else { reviewedIDs.subtract(ids) }
        schedulePersist()
        await flushPersistence()
    }

    func toggleReviewed(_ unitID: String) async {
        await setReviewed([unitID], reviewed: !reviewedIDs.contains(unitID))
    }

    func setFileReviewed(_ path: String, reviewed: Bool) async {
        guard let file = snapshot?.file(at: path) else { return }
        await setReviewed(Set(file.units.map(\.id)), reviewed: reviewed)
    }

    private func schedulePersist() {
        let previous = persistTask
        let service = service
        let url = repositoryURL
        // Captured now: a later scope change must not write these marks to the other scope.
        let ids = reviewedIDs
        let scope = scope
        let valid: Set<String>? = snapshot.flatMap { $0.isTruncated ? nil : Set($0.units.map(\.id)) }
        persistTask = Task {
            await previous?.value
            guard let store = try? await service.reviewStateStore(in: url) else { return }
            try? store.setReviewedUnitIDs(ids, scope: scope, validUnitIDs: valid)
        }
    }

    func flushPersistence() async {
        await persistTask?.value
    }

    func setExpectedArea(_ paths: [String]) async {
        do {
            let store = try await service.reviewStateStore(in: repositoryURL)
            try store.setExpectedArea(paths)
            expectedArea = store.expectedArea
            await reevaluateRisks()
        } catch {
            banner = .error(error.localizedDescription)
        }
    }

    func reevaluateRisks() async {
        guard let current = snapshot else { return }
        riskGeneration += 1
        let token = riskGeneration
        let rules = ruleStore.rules()
        let area = expectedArea
        let files = current.files
        guard let evaluated = try? await Task.detached(priority: .userInitiated, operation: {
            try ReviewRiskEvaluator.evaluate(files: files, rules: rules, expectedArea: area)
        }).value, token == riskGeneration, evaluated != findings else { return }
        findings = evaluated
    }

    func saveRiskRules(_ rules: [ReviewRiskRule]) throws {
        try ruleStore.save(rules)
        NotificationCenter.default.post(name: .reviewRiskRulesDidChange, object: nil)
    }

    func restoreDefaultRiskRules() {
        ruleStore.resetToDefaults()
        NotificationCenter.default.post(name: .reviewRiskRulesDidChange, object: nil)
    }

    // MARK: - Accept and reject

    func accept(unit id: String) async {
        guard let unit = snapshot?.unit(withID: id) else { return }
        await mutate(reviewing: [id]) { service, snapshot, url in
            try await service.acceptReviewUnit(unit, in: snapshot, repositoryURL: url)
        }
    }

    func unaccept(unit id: String) async {
        guard let unit = snapshot?.unit(withID: id) else { return }
        await mutate { service, snapshot, url in
            try await service.unacceptReviewUnit(unit, in: snapshot, repositoryURL: url)
        }
    }

    func reject(unit id: String) async {
        guard let unit = snapshot?.unit(withID: id) else { return }
        await mutate { service, snapshot, url in
            try await service.rejectReviewUnit(unit, in: snapshot, repositoryURL: url)
        }
    }

    func accept(file path: String) async {
        guard let file = snapshot?.file(at: path) else { return }
        await mutate(reviewing: Set(file.units.map(\.id))) { service, snapshot, url in
            try await service.acceptReviewFile(file, in: snapshot, repositoryURL: url)
        }
    }

    func unaccept(file path: String) async {
        guard let file = snapshot?.file(at: path) else { return }
        await mutate { service, snapshot, url in
            try await service.unacceptReviewFile(file, in: snapshot, repositoryURL: url)
        }
    }

    func reject(file path: String) async {
        guard let file = snapshot?.file(at: path) else { return }
        await mutate { service, snapshot, url in
            try await service.rejectReviewFile(file, in: snapshot, repositoryURL: url)
        }
    }

    /// Runs one mutation against the loaded review. Undo is registered only after it succeeded.
    private func mutate(
        reviewing: Set<String> = [],
        _ operation: (GitStatusService, ReviewSnapshot, URL) async throws -> GitUndoEntry?
    ) async {
        guard let snapshot else { return }
        guard isPlanAllowed() else {
            onRequireUpgrade()
            return
        }
        guard !isBusy else { return }
        guard !snapshot.scope.isReadOnly else {
            banner = .error(ReviewError.readOnly.localizedDescription)
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            let entry = try await operation(service, snapshot, repositoryURL)
            if let entry { undoManager.register(entry) }
            if !reviewing.isEmpty {
                reviewedIDs.formUnion(reviewing)
                schedulePersist()
            }
            banner = nil
            postRepositoryDidChange()
            await reload()
        } catch {
            if error is CancellationError { return }
            banner = .error(error.localizedDescription)
            if let reviewError = error as? ReviewError {
                switch reviewError {
                case .changedSinceReview, .stagedChanged, .unknownUnit, .alreadyAccepted, .notAccepted:
                    await reload()
                default:
                    break
                }
            }
        }
    }

    /// Shows the result of an undo or redo started from this window.
    func showUndoResult(_ message: String, isError: Bool) {
        banner = isError ? .error(message) : .info(message)
        scheduleReload()
    }

    private func postRepositoryDidChange() {
        NotificationCenter.default.post(name: .repositoryDidChange, object: nil, userInfo: ["repositoryURL": repositoryURL])
    }

    // MARK: - Split plan

    var unassignedUnitIDs: [String] {
        let assigned = Set(groups.flatMap(\.unitIDs))
        return units.map(\.id).filter { !assigned.contains($0) }
    }

    var splitSummary: SplitSummary {
        SplitSummary(commitCount: groups.filter { !$0.unitIDs.isEmpty }.count, unassignedCount: unassignedUnitIDs.count)
    }

    /// The first time the plan is shown: one commit with what is accepted, or nothing assigned.
    func startPlanIfNeeded() {
        guard !planWasStarted, let snapshot else { return }
        planWasStarted = true
        let accepted = snapshot.units.map(\.id).filter { snapshot.acceptedUnitIDs.contains($0) }
        groups = accepted.isEmpty ? [] : [SplitGroupDraft(unitIDs: accepted)]
        planIsEdited = false
    }

    /// Keeps assignments by unit id and drops units that no longer exist.
    private func reconcilePlan(with loaded: ReviewSnapshot) {
        guard planWasStarted else { return }
        let valid = Set(loaded.units.map(\.id))
        var vanished = 0
        for index in groups.indices {
            let kept = groups[index].unitIDs.filter { valid.contains($0) }
            vanished += groups[index].unitIDs.count - kept.count
            if kept != groups[index].unitIDs { groups[index].unitIDs = kept }
        }
        if vanished > 0 {
            banner = .info("\(vanished) change\(vanished == 1 ? "" : "s") assigned to a commit no longer exist\(vanished == 1 ? "s" : "") and \(vanished == 1 ? "was" : "were") removed from the plan.")
        }
    }

    @discardableResult
    func addGroup(message: String = "") -> UUID {
        let group = SplitGroupDraft(message: message)
        groups.append(group)
        planIsEdited = true
        selectedGroupID = group.id
        return group.id
    }

    func deleteGroup(_ id: UUID) {
        groups.removeAll { $0.id == id }
        planIsEdited = true
    }

    func moveGroup(_ id: UUID, by offset: Int) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard groups.indices.contains(target) else { return }
        groups.swapAt(index, target)
        planIsEdited = true
    }

    func setMessage(_ message: String, for id: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == id }), groups[index].message != message else { return }
        groups[index].message = message
        planIsEdited = true
    }

    /// Moves units to a commit, or to Unassigned with a nil target.
    func move(units ids: [String], to groupID: UUID?) {
        let valid = Set(units.map(\.id))
        let moving = ids.filter { valid.contains($0) }
        guard !moving.isEmpty else { return }
        let movingSet = Set(moving)
        for index in groups.indices {
            groups[index].unitIDs.removeAll { movingSet.contains($0) }
        }
        if let groupID, let index = groups.firstIndex(where: { $0.id == groupID }) {
            groups[index].unitIDs.append(contentsOf: moving)
        }
        planIsEdited = true
    }

    func applyGrouping(_ suggestions: [ReviewGroupSuggestion]) {
        let valid = Set(units.map(\.id))
        var used = Set<String>()
        groups = suggestions.compactMap { suggestion in
            let ids = suggestion.unitIDs.filter { valid.contains($0) && used.insert($0).inserted }
            return ids.isEmpty ? nil : SplitGroupDraft(message: suggestion.title, unitIDs: ids)
        }
        planWasStarted = true
        planIsEdited = false
    }

    func replacePlan(with suggestions: [ReviewGroupSuggestion]) {
        pendingSuggestions = nil
        applyGrouping(suggestions)
        aiPanel?.text = "Suggested \(suggestions.count) commit\(suggestions.count == 1 ? "" : "s"). Review the plan on the left."
    }

    func dismissPendingSuggestions() { pendingSuggestions = nil }

    func groupByKind() {
        applyGrouping(ReviewGrouping.groups(for: files))
    }

    func unit(_ id: String) -> ReviewUnit? { snapshot?.unit(withID: id) }

    /// Creates the planned commits. Returns the number created.
    @discardableResult
    func createCommits() async -> Int {
        guard let snapshot else { return 0 }
        guard isPlanAllowed() else {
            onRequireUpgrade()
            return 0
        }
        guard !isBusy else { return 0 }
        let active = groups.filter { !$0.unitIDs.isEmpty }
        guard !active.isEmpty else {
            banner = .error("Assign at least one change to a commit.")
            return 0
        }
        if active.contains(where: { $0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            banner = .error("Write a message for every commit.")
            return 0
        }
        isBusy = true
        defer { isBusy = false }
        guard await authorizeCommit() else { return 0 }
        do {
            let result = try await service.splitReview(
                snapshot,
                groups: active.map { ReviewSplitGroup(message: $0.message, unitIDs: $0.unitIDs) },
                noVerify: skipHooks,
                in: repositoryURL
            )
            undoManager.register(result.undoEntry)
            groups = []
            planIsEdited = false
            planWasStarted = false
            postRepositoryDidChange()
            banner = .info("Created \(result.commits.count) commit\(result.commits.count == 1 ? "" : "s"). Undo moves the branch back.")
            await reload()
            return result.commits.count
        } catch {
            if !(error is CancellationError) { banner = .error(error.localizedDescription) }
            return 0
        }
    }

    // MARK: - AI

    /// Why AI actions are unavailable, or nil when the selected provider is ready.
    var aiUnavailableReason: String? {
        let availability = aiProviderController.selectedProviderAvailability
        return availability.isAvailable ? nil : availability.detail
    }

    /// Starts one AI task in the background. A second request while one runs is ignored.
    func startAI(_ work: @escaping (ReviewController) async -> Void) {
        guard aiTask == nil, !isAIRunning else { return }
        aiTask = Task { [weak self] in
            guard let self else { return }
            await work(self)
            self.aiTask = nil
        }
    }

    /// Waits for the running AI task, if any. For tests.
    func waitForAI() async {
        await aiTask?.value
    }

    func stopAI() {
        aiTask?.cancel()
        aiProviderController.cancelCommitMessageGeneration()
        if aiPanel?.isRunning == true { aiPanel?.isRunning = false }
    }

    func closeAI() {
        stopAI()
        aiPanel = nil
    }

    func explain(unit id: String) async {
        guard let unit = snapshot?.unit(withID: id) else { return }
        await ask(title: "Explain \(unit.path)", units: [unit], question: { context in
            context.unitIDsByNumber.first { $0.value == id }.map { ReviewAIPrompts.explainUnit(number: $0.key) }
        })
    }

    func explain(file path: String) async {
        guard let file = snapshot?.file(at: path) else { return }
        await ask(title: "Explain \(path)", units: file.units, question: { context in
            let numbers = context.unitIDsByNumber.filter { entry in file.units.contains { $0.id == entry.value } }.keys.sorted()
            return ReviewAIPrompts.explainFile(path: path, unitNumbers: numbers)
        })
    }

    func summarizeChanges() async {
        guard let snapshot else { return }
        await ask(title: "Summary of Changes", units: snapshot.units, question: { _ in ReviewAIPrompts.summary })
    }

    func suggestGroups() async {
        guard let snapshot, !isAIRunning else { return }
        pendingSuggestions = nil
        let planAtStart = groups
        await ask(
            title: "Suggested Commits", units: snapshot.units, question: { _ in ReviewAIPrompts.groups },
            toolName: ReviewAIContextBuilder.groupToolName, streams: false
        ) { [weak self] text, context in
            guard let self else { return }
            guard let suggestions = ReviewGroupResponseDecoder.suggestions(from: text, context: context), !suggestions.isEmpty else {
                self.aiPanel = AIPanel(title: "Suggested Commits", text: "", isRunning: false, notice: nil,
                                       error: "The AI answer could not be read as a list of commits. Try again.")
                return
            }
            guard self.groups == planAtStart else {
                self.pendingSuggestions = suggestions
                self.aiPanel?.text = "You changed the plan while the AI was working, so it was kept."
                return
            }
            self.replacePlan(with: suggestions)
        }
    }

    /// Writes messages for commits that have none, one commit after another.
    func writeMessages() async {
        guard let snapshot, !isAIRunning else { return }
        if let reason = aiUnavailableReason {
            banner = .error(reason)
            return
        }
        let targets = groups.filter { $0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.unitIDs.isEmpty }
        guard !targets.isEmpty else {
            banner = .info("Every commit already has a message.")
            return
        }
        isAIRunning = true
        defer { isAIRunning = false }
        let fingerprint = ReviewAIContextBuilder.fingerprint(of: snapshot)
        let budget = aiProviderController.selectedDescriptor.inputCharacterBudget
        var withheld = 0
        var written = 0
        aiPanel = AIPanel(title: "Write Messages", text: "", isRunning: true, notice: nil, error: nil)
        let service = service
        let url = repositoryURL
        let base = snapshot.baseCommit
        do {
            for (position, target) in targets.enumerated() {
                try Task.checkCancellation()
                aiPanel?.text = "Writing message \(position + 1) of \(targets.count)…"
                let groupUnits = target.unitIDs.compactMap { snapshot.unit(withID: $0) }
                withheld += groupUnits.filter(ReviewSecretRedactor.shouldWithhold).count
                let input = ReviewAIContextBuilder.commitSnapshot(units: groupUnits, fingerprint: fingerprint, characterBudget: budget)
                let generated = try await aiProviderController.generateCommitMessage(
                    repositoryURL: url,
                    branchName: snapshot.branchName,
                    changeSource: .workingTree,
                    snapshot: input,
                    currentFingerprint: { try await Self.currentFingerprint(service, url, base) },
                    recentCommitSubjects: []
                )
                try Task.checkCancellation()
                if let index = groups.firstIndex(where: { $0.id == target.id }),
                   groups[index].message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    groups[index].message = generated.text
                    written += 1
                }
            }
            aiPanel = AIPanel(
                title: "Write Messages", text: "Wrote \(written) message\(written == 1 ? "" : "s").", isRunning: false,
                notice: Self.withheldNotice(withheld), error: nil
            )
        } catch {
            if error is CancellationError {
                aiPanel = AIPanel(title: "Write Messages", text: "Stopped after \(written) message\(written == 1 ? "" : "s").",
                                  isRunning: false, notice: Self.withheldNotice(withheld), error: nil)
            } else {
                aiPanel = AIPanel(title: "Write Messages", text: "", isRunning: false, notice: nil, error: error.localizedDescription)
            }
        }
    }

    nonisolated static func withheldNotice(_ count: Int) -> String? {
        count == 0 ? nil : "\(count) change\(count == 1 ? " was" : "s were") not sent to the AI because \(count == 1 ? "it" : "they") may contain secrets."
    }

    nonisolated static func currentFingerprint(_ service: GitStatusService, _ url: URL, _ base: String) async throws -> String {
        let transient = try await RepositoryActionAudit.$isSuppressed.withValue(true) {
            try await service.captureTransientWorkingTreeSnapshot(in: url)
        }
        return "\(base):\(transient.worktreeTreeHash)"
    }

    private func appendAIText(_ delta: String) {
        aiPanel?.text += delta
    }

    private func ask(
        title: String,
        units: [ReviewUnit],
        question: (ReviewAIContext) -> String?,
        toolName: String = "review_changes",
        streams: Bool = true,
        onFinish: ((String, ReviewAIContext) -> Void)? = nil
    ) async {
        guard let snapshot, !isAIRunning else { return }
        if let reason = aiUnavailableReason {
            banner = .error(reason)
            return
        }
        isAIRunning = true
        defer { isAIRunning = false }
        let budget = aiProviderController.selectedDescriptor.inputCharacterBudget
        let context = ReviewAIContextBuilder.build(units: units, files: snapshot.files, characterBudget: budget)
        let notice = Self.withheldNotice(context.withheldUnitIDs.count)
        guard context.includedUnitIDs.count > context.withheldUnitIDs.count, let prompt = question(context) else {
            aiPanel = AIPanel(title: title, text: "", isRunning: false, notice: notice,
                              error: "There is nothing to send: the selected changes may contain secrets, so they were withheld.")
            return
        }
        aiPanel = AIPanel(title: title, text: "", isRunning: true, notice: notice, error: nil)
        let fingerprint = ReviewAIContextBuilder.fingerprint(of: snapshot)
        let result = ReviewAIContextBuilder.toolResult(context: context, fingerprint: fingerprint, title: title, toolName: toolName)
        let service = service
        let url = repositoryURL
        let base = snapshot.baseCommit
        do {
            var onTextDelta: (@Sendable (String) async -> Void)?
            if streams {
                onTextDelta = { [weak self] delta in await self?.appendAIText(delta) }
            }
            let answer = try await aiProviderController.answerRepositoryAnalysisQuestion(
                repositoryURL: url,
                branchName: snapshot.branchName,
                question: prompt,
                result: result,
                currentFingerprint: { try await Self.currentFingerprint(service, url, base) },
                onTextDelta: onTextDelta
            )
            aiPanel?.text = answer.text
            aiPanel?.isRunning = false
            onFinish?(answer.text, context)
        } catch {
            if error is CancellationError {
                aiPanel?.isRunning = false
            } else {
                aiPanel = AIPanel(title: title, text: aiPanel?.text ?? "", isRunning: false, notice: notice, error: error.localizedDescription)
            }
        }
    }
}
