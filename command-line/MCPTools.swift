// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum WorktreePathValidator {
    static func validateRelativePath(_ rawPath: String, in worktreeRoot: URL) throws -> String {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw RepositoryOpenError.message("Path must not be empty.")
        }
        guard !rawPath.contains("\0") else {
            throw RepositoryOpenError.message("Path contains invalid null byte.")
        }
        guard !rawPath.hasPrefix("/") else {
            throw RepositoryOpenError.message("Path must be relative to the bound repository worktree: \(rawPath)")
        }

        let rawComponents = rawPath.split(separator: "/", omittingEmptySubsequences: false)
        if rawComponents.contains("..") {
            throw RepositoryOpenError.message("Path escapes the bound repository worktree: \(rawPath)")
        }

        let canonicalRoot = worktreeRoot.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path == "/" ? "/" : canonicalRoot.path + "/"

        let candidate = canonicalRoot.appendingPathComponent(rawPath).standardizedFileURL
        guard candidate.path == canonicalRoot.path || candidate.path.hasPrefix(rootPrefix) else {
            throw RepositoryOpenError.message("Path escapes the bound repository worktree: \(rawPath)")
        }

        // Also check symlink resolution of the path or its deepest existing ancestor so a
        // symlink inside the repository cannot reach outside the bound worktree.
        let resolvedCandidate = resolveExistingAncestor(of: candidate)
        guard resolvedCandidate.path == canonicalRoot.path || resolvedCandidate.path.hasPrefix(rootPrefix) else {
            throw RepositoryOpenError.message("Path resolves outside the bound repository worktree: \(rawPath)")
        }

        let normalizedComponents = rawComponents
            .filter { !$0.isEmpty && $0 != "." }
            .map(String.init)
        return normalizedComponents.isEmpty ? "." : normalizedComponents.joined(separator: "/")
    }

    private static func resolveExistingAncestor(of url: URL) -> URL {
        let fm = FileManager.default
        var current = url
        var trailing: [String] = []
        while !fm.fileExists(atPath: current.path) {
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            trailing.append(current.lastPathComponent)
            current = parent
        }
        var resolved = current.resolvingSymlinksInPath().standardizedFileURL
        for component in trailing.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL
    }
}

nonisolated protocol AgentAppChannel: Sendable {
    func sendMutation(_ request: AgentRequest) async throws -> AgentResponse
    func notifyCheckpointsChanged(_ request: AgentRequest) async
}

nonisolated final class LiveMCPToolBackend: MCPToolBackend, @unchecked Sendable {
    static let statusEntryLimit = 500
    static let diffByteLimit = 200 * 1024
    static let defaultLogCount = 50
    static let maxLogCount = 200
    static let maxCheckpointListCount = 100
    static let automaticCheckpointsKey = "checkpoints.automaticEnabled"

    private let explicitDirectory: URL?
    private let workingDirectory: URL
    private let gitService: GitStatusService
    private let runtime: GitRuntimeManager
    private let appDefaults: UserDefaults
    private let appChannel: any AgentAppChannel
    private let logError: @Sendable (String) -> Void
    private let lock = NSLock()
    private var boundRepositoryURL: URL?
    private var inFlightBindingTask: Task<URL?, Never>?
    private var sessionCheckpointTask: Task<Void, Never>?

    /// Convenience initializer bound directly to a known repository URL (primarily for tests).
    convenience init(
        repositoryURL: URL,
        gitService: GitStatusService,
        appDefaults: UserDefaults,
        appChannel: any AgentAppChannel,
        logError: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data("commit mcp: \(message)\n".utf8))
        }
    ) {
        self.init(
            explicitDirectory: repositoryURL,
            workingDirectory: repositoryURL,
            gitService: gitService,
            runtime: gitService.runtimeManager,
            appDefaults: appDefaults,
            appChannel: appChannel,
            logError: logError
        )
    }

    init(
        explicitDirectory: URL?,
        workingDirectory: URL,
        gitService: GitStatusService,
        runtime: GitRuntimeManager,
        appDefaults: UserDefaults,
        appChannel: any AgentAppChannel,
        logError: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data("commit mcp: \(message)\n".utf8))
        }
    ) {
        self.explicitDirectory = explicitDirectory?.standardizedFileURL
        self.workingDirectory = workingDirectory.standardizedFileURL
        self.gitService = gitService
        self.runtime = runtime
        self.appDefaults = appDefaults
        self.appChannel = appChannel
        self.logError = logError
    }

    var currentBoundRepositoryURL: URL? {
        lock.withLock { boundRepositoryURL }
    }

    func didInitialize(session: AgentSessionIdentity, context: MCPSessionContext) async {
        let task = Task<Void, Never> { [weak self] in
            guard let self else { return }
            guard let repoURL = await self.resolveRepositoryBinding(context: context) else { return }
            await self.captureSessionStartCheckpointIfEnabled(in: repoURL, session: session)
        }
        lock.withLock {
            sessionCheckpointTask = task
        }
    }

    func waitForSessionCheckpoint() async {
        let task = lock.withLock { sessionCheckpointTask }
        await task?.value
    }

    func callTool(
        name: String,
        arguments: [String: JSONValue],
        session: AgentSessionIdentity,
        context: MCPSessionContext
    ) async -> MCPToolResult {
        guard AgentSettings.isMCPServerEnabled(in: appDefaults) else {
            return .failure(
                "The Commit+ MCP server is turned off. Enable \"MCP server\" in Commit+ Settings → MCP to use Commit+ tools."
            )
        }

        guard let repositoryURL = await resolveRepositoryBinding(context: context) else {
            return .failure(
                "No Git repository is open for this MCP session. Open a folder inside a Git repository and try again."
            )
        }

        // The "Before <session>" checkpoint must hold the state from before the agent's first change.
        if ["commit", "restore_checkpoint", "undo_last"].contains(name) {
            await waitForSessionCheckpoint()
        }

        do {
            switch name {
            case "status":
                return try await handleStatus(in: repositoryURL)
            case "diff":
                return try await handleDiff(arguments: arguments, in: repositoryURL)
            case "log":
                return try await handleLog(arguments: arguments, in: repositoryURL)
            case "create_checkpoint":
                return try await handleCreateCheckpoint(arguments: arguments, in: repositoryURL, session: session)
            case "list_checkpoints":
                return try await handleListCheckpoints(arguments: arguments, in: repositoryURL)
            case "commit":
                return try await handleCommit(arguments: arguments, in: repositoryURL, session: session)
            case "restore_checkpoint":
                return try await handleRestoreCheckpoint(arguments: arguments, in: repositoryURL, session: session)
            case "undo_last":
                return try await handleUndoLast(in: repositoryURL, session: session)
            default:
                return .failure("Unknown tool: \(name)")
            }
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    // MARK: - Lazy Repository Binding

    /// Resolves and caches the session's repository binding once a Git worktree is found:
    /// 1. explicit folder argument (if provided),
    /// 2. first `file://` root from client `roots/list` inside a Git repository,
    /// 3. server working directory.
    /// If no repository is found, leaves binding unset so the next tool call tries again.
    private func resolveRepositoryBinding(context: MCPSessionContext) async -> URL? {
        if let existing = lock.withLock({ boundRepositoryURL }) {
            return existing
        }

        let task: Task<URL?, Never> = lock.withLock {
            if let existingTask = inFlightBindingTask {
                return existingTask
            }
            let created = Task<URL?, Never> { [weak self] in
                guard let self else { return nil }
                return await self.performBindingLookup(context: context)
            }
            inFlightBindingTask = created
            return created
        }

        let resolved = await task.value
        lock.withLock {
            if let resolved {
                boundRepositoryURL = resolved
            }
            if inFlightBindingTask == task {
                inFlightBindingTask = nil
            }
        }
        return resolved
    }

    private func performBindingLookup(context: MCPSessionContext) async -> URL? {
        let resolver = RepositoryPathResolver()

        if let explicitDirectory {
            return try? await resolver.root(at: explicitDirectory, runtime: runtime)
        }

        if context.clientSupportsRoots {
            let roots = await context.listRoots()
            for rootCandidate in roots {
                if let repoRoot = try? await resolver.root(at: rootCandidate, runtime: runtime) {
                    return repoRoot
                }
            }
        }

        return try? await resolver.root(at: workingDirectory, runtime: runtime)
    }

    // MARK: - Session Checkpoint

    private func isAutomaticCheckpointsEnabled(in repositoryURL: URL) async -> Bool {
        if let repoOverride = await gitService.checkpointAutomaticOverride(in: repositoryURL) {
            return repoOverride
        }
        return appDefaults.object(forKey: Self.automaticCheckpointsKey) as? Bool ?? true
    }

    private func captureSessionStartCheckpointIfEnabled(
        in repositoryURL: URL,
        session: AgentSessionIdentity
    ) async {
        guard AgentSettings.isMCPServerEnabled(in: appDefaults) else { return }
        guard await isAutomaticCheckpointsEnabled(in: repositoryURL) else { return }
        do {
            _ = try await gitService.captureCheckpoint(
                in: repositoryURL,
                trigger: .agent,
                label: "Before \(session.label)",
                sessionLabel: session.label,
                deduplicate: false
            )
            let notifyRequest = AgentRequest(
                repositoryPath: repositoryURL.path,
                session: session,
                tool: .checkpointsChanged
            )
            await appChannel.notifyCheckpointsChanged(notifyRequest)
        } catch {
            logError("Failed to capture session checkpoint: \(AgentOutputRedactor.redact(error.localizedDescription))")
        }
    }

    // MARK: - Read-only Tools

    private func handleStatus(in repositoryURL: URL) async throws -> MCPToolResult {
        let gitStatus = try await gitService.status(for: repositoryURL)
        let branchData = try? await gitService.runGitRaw(
            arguments: ["--no-optional-locks", "symbolic-ref", "--quiet", "--short", "HEAD"],
            in: repositoryURL,
            environment: GitStatusService.statusReadEnvironment,
            successExitCodes: [0, 1]
        )
        let rawBranch = branchData.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        let branch = (rawBranch?.isEmpty == false) ? rawBranch : nil

        let headData = try? await gitService.runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL,
            environment: GitStatusService.statusReadEnvironment,
            successExitCodes: [0, 1]
        )
        let rawHead = headData.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) }
        let head = (rawHead?.isEmpty == false) ? rawHead : nil
        let unborn = (head == nil)
        let detached = (!unborn && branch == nil)

        var seenConflicts = Set<String>()
        var conflictedAll: [String] = []
        for file in gitStatus.staged + gitStatus.unstaged where file.status == .conflict {
            if seenConflicts.insert(file.path).inserted {
                conflictedAll.append(file.path)
            }
        }
        conflictedAll.sort()

        let stagedAll = gitStatus.staged.filter { $0.status != .conflict }
        let unstagedAll = gitStatus.unstaged.filter { $0.status != .conflict }
        let untrackedAll = gitStatus.untracked.filter { $0.status != .conflict }

        let totalEntries = conflictedAll.count + stagedAll.count + unstagedAll.count + untrackedAll.count
        var remaining = Self.statusEntryLimit

        func take<T>(_ items: [T]) -> [T] {
            guard remaining > 0 else { return [] }
            let slice = Array(items.prefix(remaining))
            remaining -= slice.count
            return slice
        }

        let conflicted = take(conflictedAll)
        let staged = take(stagedAll)
        let unstaged = take(unstagedAll)
        let untracked = take(untrackedAll)
        let truncated = totalEntries > Self.statusEntryLimit

        func encodeFile(_ file: StatusFile) -> JSONValue {
            var dict: [String: JSONValue] = [
                "path": .string(AgentOutputRedactor.redact(file.path)),
                "status": .string(file.status.rawValue)
            ]
            if let originalPath = file.originalPath {
                dict["original_path"] = .string(AgentOutputRedactor.redact(originalPath))
            }
            return .object(dict)
        }

        var lines: [String] = []
        if let branch {
            lines.append(unborn ? "Branch: \(branch) (unborn)" : "Branch: \(branch)")
        } else if let head {
            lines.append("HEAD detached at \(String(head.prefix(7)))")
        } else {
            lines.append("HEAD: unborn")
        }
        if !conflicted.isEmpty {
            lines.append("Conflicted (\(conflictedAll.count)): " + conflicted.joined(separator: ", "))
        }
        if !staged.isEmpty {
            lines.append("Staged (\(stagedAll.count)): " + staged.map { "\($0.status.rawValue) \($0.path)" }.joined(separator: ", "))
        }
        if !unstaged.isEmpty {
            lines.append("Unstaged (\(unstagedAll.count)): " + unstaged.map { "\($0.status.rawValue) \($0.path)" }.joined(separator: ", "))
        }
        if !untracked.isEmpty {
            lines.append("Untracked (\(untrackedAll.count)): " + untracked.map(\.path).joined(separator: ", "))
        }
        if totalEntries == 0 {
            lines.append("Working tree clean.")
        }
        if truncated {
            lines.append("Output truncated at \(Self.statusEntryLimit) entries (total \(totalEntries)).")
        }

        let structured: [String: JSONValue] = [
            "branch": branch.map { .string(AgentOutputRedactor.redact($0)) } ?? .null,
            "head": head.map { .string($0) } ?? .null,
            "detached": .bool(detached),
            "unborn": .bool(unborn),
            "staged": .array(staged.map(encodeFile)),
            "unstaged": .array(unstaged.map(encodeFile)),
            "untracked": .array(untracked.map { .string(AgentOutputRedactor.redact($0.path)) }),
            "conflicted": .array(conflicted.map { .string(AgentOutputRedactor.redact($0)) }),
            "total_entries": .integer(Int64(totalEntries)),
            "truncated": .bool(truncated)
        ]
        return .success(text: lines.joined(separator: "\n"), structured: structured)
    }

    private func handleDiff(arguments: [String: JSONValue], in repositoryURL: URL) async throws -> MCPToolResult {
        let staged = arguments["staged"]?.boolValue ?? false
        let validatedPath: String?
        if let rawPath = arguments["path"]?.stringValue, !rawPath.isEmpty {
            validatedPath = try WorktreePathValidator.validateRelativePath(rawPath, in: repositoryURL)
        } else {
            validatedPath = nil
        }

        var gitArgs = [
            "--no-optional-locks",
            "-c", "diff.external=",
            "-c", "core.pager=cat",
            "diff",
            "--no-ext-diff",
            "--no-textconv",
            "--no-color"
        ]
        if staged {
            gitArgs.append("--cached")
        }
        if let validatedPath {
            gitArgs.append(contentsOf: ["--", validatedPath])
        }

        let bounded = try await gitService.runGitBounded(
            arguments: gitArgs,
            in: repositoryURL,
            environment: GitStatusService.statusReadEnvironment,
            outputByteLimit: Self.diffByteLimit
        )
        // Enforce byte limit before redaction so redaction never scans beyond the cap.
        let rawBytes = Data(bounded.text.utf8)
        let truncated = bounded.isTruncated || rawBytes.count > Self.diffByteLimit
        let limitedText = rawBytes.count > Self.diffByteLimit
            ? String(decoding: rawBytes.prefix(Self.diffByteLimit), as: UTF8.self)
            : bounded.text
        let redactedDiff = AgentOutputRedactor.redact(limitedText)
        var text = redactedDiff.isEmpty ? "No differences." : redactedDiff
        if truncated {
            text += "\n\n[Output truncated at \(Self.diffByteLimit) bytes.]"
        }

        let structured: [String: JSONValue] = [
            "diff": .string(redactedDiff),
            "staged": .bool(staged),
            "path": validatedPath.map { .string($0) } ?? .null,
            "truncated": .bool(truncated),
            "byte_limit": .integer(Int64(Self.diffByteLimit))
        ]
        return MCPToolResult(text: text, structured: structured, isError: false)
    }

    private func handleLog(arguments: [String: JSONValue], in repositoryURL: URL) async throws -> MCPToolResult {
        let requestedCount = arguments["count"]?.intValue
        let clampedByMax = (requestedCount ?? Self.defaultLogCount) > Self.maxLogCount
        let limit = min(Self.maxLogCount, max(1, requestedCount ?? Self.defaultLogCount))

        // Check unborn HEAD so we return empty log cleanly instead of a fatal git error.
        let headCheck = try? await gitService.runGitRaw(
            arguments: ["--no-optional-locks", "rev-parse", "--verify", "--quiet", "HEAD"],
            in: repositoryURL,
            environment: GitStatusService.statusReadEnvironment,
            successExitCodes: [0, 1]
        )
        let hasHead = headCheck.map { !String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
        guard hasHead else {
            return .success(
                text: "No commits yet.",
                structured: [
                    "commits": .array([]),
                    "count": .integer(0),
                    "limit": .integer(Int64(limit)),
                    "truncated": .bool(false)
                ]
            )
        }

        let data = try await gitService.runGitRaw(
            arguments: [
                "--no-optional-locks",
                "-c", "diff.external=",
                "-c", "core.pager=cat",
                "log",
                "--no-ext-diff",
                "--no-textconv",
                "--no-patch",
                "-n", "\(limit + 1)",
                "--format=%H%x00%h%x00%an%x00%ae%x00%aI%x00%s%x00%D%x1e"
            ],
            in: repositoryURL,
            environment: GitStatusService.statusReadEnvironment
        )

        let raw = String(decoding: data, as: UTF8.self)
        let records = raw.split(separator: "\u{1E}", omittingEmptySubsequences: true)
        var commits: [JSONValue] = []
        var lines: [String] = []
        var hasMore = false

        for (index, record) in records.enumerated() {
            if index >= limit {
                hasMore = true
                break
            }
            let cleaned = record.trimmingCharacters(in: .newlines)
            let fields = cleaned.split(separator: "\u{00}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 6 else { continue }
            let hash = fields[0]
            let shortHash = fields[1]
            let authorName = AgentOutputRedactor.redact(fields[2])
            let authorEmail = AgentOutputRedactor.redact(fields[3])
            let date = fields[4]
            let subject = AgentOutputRedactor.redact(fields[5])
            let refs = fields.count > 6 ? AgentOutputRedactor.redact(fields[6]) : ""

            var commitDict: [String: JSONValue] = [
                "hash": .string(hash),
                "short_hash": .string(shortHash),
                "author_name": .string(authorName),
                "author_email": .string(authorEmail),
                "date": .string(date),
                "subject": .string(subject)
            ]
            if !refs.isEmpty {
                commitDict["refs"] = .string(refs)
            }
            commits.append(.object(commitDict))
            let refSuffix = refs.isEmpty ? "" : " (\(refs))"
            lines.append("\(shortHash) \(date) \(authorName): \(subject)\(refSuffix)")
        }

        let truncated = hasMore || clampedByMax
        if truncated {
            lines.append("[Truncated at \(limit) commits.]")
        }

        return .success(
            text: lines.isEmpty ? "No commits yet." : lines.joined(separator: "\n"),
            structured: [
                "commits": .array(commits),
                "count": .integer(Int64(commits.count)),
                "limit": .integer(Int64(limit)),
                "truncated": .bool(truncated)
            ]
        )
    }

    // MARK: - Checkpoint Tools (CLI-side)

    private func handleCreateCheckpoint(
        arguments: [String: JSONValue],
        in repositoryURL: URL,
        session: AgentSessionIdentity
    ) async throws -> MCPToolResult {
        let label = arguments["label"]?.stringValue
        guard let checkpoint = try await gitService.captureCheckpoint(
            in: repositoryURL,
            trigger: .agent,
            label: label,
            sessionLabel: session.label,
            deduplicate: false
        ) else {
            return .failure("Could not capture checkpoint.")
        }

        // Best-effort notify running app without launching it.
        await appChannel.notifyCheckpointsChanged(AgentRequest(
            repositoryPath: repositoryURL.path,
            session: session,
            tool: .checkpointsChanged
        ))

        let iso = ISO8601DateFormatter()
        let capturedAt = iso.string(from: checkpoint.capturedAt)
        let structured: [String: JSONValue] = [
            "id": .string(checkpoint.id),
            "ref": .string(checkpoint.ref),
            "commit_hash": .string(checkpoint.commitHash),
            "trigger": .string(checkpoint.trigger.rawValue),
            "label": checkpoint.label.map { .string(AgentOutputRedactor.redact($0)) } ?? .null,
            "session": checkpoint.sessionLabel.map { .string($0) } ?? .null,
            "branch": checkpoint.branchName.map { .string(AgentOutputRedactor.redact($0)) } ?? .null,
            "captured_at": .string(capturedAt),
            "skipped_paths": .array(checkpoint.skippedPaths.map { .string(AgentOutputRedactor.redact($0)) })
        ]
        let text = "Created agent checkpoint \(checkpoint.id) (\(checkpoint.displayTitle))."
        return .success(text: text, structured: structured)
    }

    private func handleListCheckpoints(
        arguments: [String: JSONValue],
        in repositoryURL: URL
    ) async throws -> MCPToolResult {
        let requestedLimit = arguments["limit"]?.intValue
        let clampedByMax = (requestedLimit ?? Self.maxCheckpointListCount) > Self.maxCheckpointListCount
        let limit = min(Self.maxCheckpointListCount, max(1, requestedLimit ?? Self.maxCheckpointListCount))

        let all = try await gitService.listCheckpoints(in: repositoryURL)
        let slice = Array(all.prefix(limit))
        let truncated = all.count > limit || clampedByMax
        let iso = ISO8601DateFormatter()

        var items: [JSONValue] = []
        var lines: [String] = []
        for cp in slice {
            let capturedAt = iso.string(from: cp.capturedAt)
            items.append(.object([
                "id": .string(cp.id),
                "captured_at": .string(capturedAt),
                "trigger": .string(cp.trigger.rawValue),
                "label": cp.label.map { .string(AgentOutputRedactor.redact($0)) } ?? .null,
                "session": cp.sessionLabel.map { .string($0) } ?? .null,
                "branch": cp.branchName.map { .string(AgentOutputRedactor.redact($0)) } ?? .null,
                "commit_hash": .string(cp.commitHash)
            ]))
            let branchText = cp.branchName ?? "detached"
            let sessionSuffix = cp.sessionLabel.map { " [\($0)]" } ?? ""
            lines.append("\(cp.id) | \(capturedAt) | \(cp.trigger.rawValue) | \(branchText) | \(cp.displayTitle)\(sessionSuffix)")
        }
        if truncated {
            lines.append("[Truncated at \(limit) checkpoints (total \(all.count)).]")
        }
        let text = lines.isEmpty ? "No checkpoints." : lines.joined(separator: "\n")
        return .success(text: text, structured: [
            "checkpoints": .array(items),
            "count": .integer(Int64(items.count)),
            "total": .integer(Int64(all.count)),
            "truncated": .bool(truncated)
        ])
    }

    // MARK: - Mutating Tools (Forwarded to Commit+)

    private func handleCommit(
        arguments: [String: JSONValue],
        in repositoryURL: URL,
        session: AgentSessionIdentity
    ) async throws -> MCPToolResult {
        guard let message = arguments["message"]?.stringValue else {
            return .failure("Missing required argument: message.")
        }
        let commitAll = arguments["all"]?.boolValue ?? false
        let request = AgentRequest(
            repositoryPath: repositoryURL.path,
            session: session,
            tool: .commit,
            message: message,
            commitAll: commitAll
        )
        let response = try await appChannel.sendMutation(request)
        return toolResult(from: response)
    }

    private func handleRestoreCheckpoint(
        arguments: [String: JSONValue],
        in repositoryURL: URL,
        session: AgentSessionIdentity
    ) async throws -> MCPToolResult {
        guard let checkpointID = arguments["checkpoint_id"]?.stringValue,
              !checkpointID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .failure("Missing required argument: checkpoint_id.")
        }
        var validatedPaths: [String]? = nil
        if let rawPathsValue = arguments["paths"] {
            guard let rawArray = rawPathsValue.arrayValue else {
                return .failure("Invalid argument: paths must be an array of strings.")
            }
            var checked: [String] = []
            for element in rawArray {
                guard let pathString = element.stringValue else {
                    return .failure("Invalid argument: paths must contain only strings.")
                }
                checked.append(try WorktreePathValidator.validateRelativePath(pathString, in: repositoryURL))
            }
            validatedPaths = checked
        }
        let request = AgentRequest(
            repositoryPath: repositoryURL.path,
            session: session,
            tool: .restoreCheckpoint,
            checkpointID: checkpointID,
            paths: validatedPaths
        )
        let response = try await appChannel.sendMutation(request)
        return toolResult(from: response)
    }

    private func handleUndoLast(
        in repositoryURL: URL,
        session: AgentSessionIdentity
    ) async throws -> MCPToolResult {
        let request = AgentRequest(
            repositoryPath: repositoryURL.path,
            session: session,
            tool: .undoLast
        )
        let response = try await appChannel.sendMutation(request)
        return toolResult(from: response)
    }

    private func toolResult(from response: AgentResponse) -> MCPToolResult {
        if response.ok {
            return .success(
                text: response.text,
                structured: response.structured ?? ["message": .string(AgentOutputRedactor.redact(response.text))]
            )
        } else {
            return .failure(response.error ?? response.text)
        }
    }
}
