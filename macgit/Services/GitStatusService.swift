//
//  GitStatusService.swift
//  macgit
//

//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//
import Foundation

nonisolated struct GitBoundedOutput: Sendable {
    let text: String
    let isTruncated: Bool
}

nonisolated private struct GitProcessResult: Sendable {
    let data: Data
    let isTruncated: Bool
    /// Kept on success for the action audit; Git reports fetch and push results here.
    let standardError: Data
}

/// Classifies a failed `Process.run()`: a missing working directory means the repository
/// was moved or deleted, not that Git is missing. `SyncState` tells the window.
nonisolated func gitLaunchError(_ error: Error, executable: String, directory: URL) -> GitError {
    let fileManager = FileManager.default
    if !fileManager.fileExists(atPath: directory.path) {
        return .repositoryUnavailable(directory.path)
    }
    if !fileManager.isExecutableFile(atPath: executable) {
        return .gitNotFound
    }
    return .commandFailed(error.localizedDescription)
}

nonisolated private final class GitProcessExecution: @unchecked Sendable {
    private let executable: String
    private let arguments: [String]
    private let directory: URL
    private let environment: [String: String]
    private let outputByteLimit: Int?
    private let inputData: Data?
    private let successExitCodes: Set<Int32>
    private let lock = NSLock()
    private let outputLock = NSLock()
    private let outputGroup = DispatchGroup()

    private var task: Process?
    private var stdout: Pipe?
    private var stderr: Pipe?
    private var stdoutData = Data()
    private var stderrData = Data()
    private var continuation: CheckedContinuation<GitProcessResult, Error>?
    private var didResume = false
    private var wasCancelled = false
    private var isOutputTruncated = false

    init(
        executable: String,
        arguments: [String],
        directory: URL,
        environment: [String: String],
        outputByteLimit: Int? = nil,
        inputData: Data? = nil,
        successExitCodes: Set<Int32> = [0]
    ) {
        self.successExitCodes = successExitCodes
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
        self.environment = environment
        self.outputByteLimit = outputByteLimit
        self.inputData = inputData
    }

    func run() async throws -> GitProcessResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(continuation: continuation)
            }
        } onCancel: {
            cancel()
        }
    }

    private func start(continuation: CheckedContinuation<GitProcessResult, Error>) {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: executable)
        task.arguments = arguments
        task.currentDirectoryURL = directory
        task.environment = environment

        let stdout = Pipe()
        let stderr = Pipe()
        task.standardOutput = stdout
        task.standardError = stderr
        let stdin = inputData == nil ? nil : Pipe()
        if let stdin { task.standardInput = stdin }

        lock.lock()
        self.task = task
        self.stdout = stdout
        self.stderr = stderr
        self.continuation = continuation
        let cancelledBeforeStart = wasCancelled
        lock.unlock()
        if cancelledBeforeStart { resume(throwing: CancellationError()); return }

        outputGroup.enter()
        outputGroup.enter()
        task.terminationHandler = { [weak self, outputGroup] process in
            outputGroup.notify(queue: .global(qos: .utility)) {
                self?.finish(process: process)
            }
        }

        do {
            try task.run()
            if let stdin, let inputData {
                DispatchQueue.global(qos: .utility).async {
                    defer { try? stdin.fileHandleForWriting.close() }
                    try? stdin.fileHandleForWriting.write(contentsOf: inputData)
                }
            }
            drain(stdout.fileHandleForReading, intoStandardError: false)
            drain(stderr.fileHandleForReading, intoStandardError: true)
            lock.lock()
            let cancelled = wasCancelled
            lock.unlock()
            if cancelled { cancel() }
        } catch {
            stdout.fileHandleForWriting.closeFile()
            stderr.fileHandleForWriting.closeFile()
            outputGroup.leave()
            outputGroup.leave()
            resume(throwing: gitLaunchError(error, executable: executable, directory: directory))
        }
    }

    private func drain(_ handle: FileHandle, intoStandardError: Bool) {
        let outputGroup = outputGroup
        DispatchQueue.global(qos: .utility).async { [weak self, outputGroup] in
            defer { outputGroup.leave() }
            while true {
                let data = handle.availableData
                guard !data.isEmpty else { return }
                guard let self else { return }
                append(data, intoStandardError: intoStandardError)
            }
        }
    }

    private func append(_ data: Data, intoStandardError: Bool) {
        outputLock.lock()
        defer { outputLock.unlock() }

        guard let outputByteLimit else {
            if intoStandardError {
                stderrData.append(data)
            } else {
                stdoutData.append(data)
            }
            return
        }

        let capturedCount = stdoutData.count + stderrData.count
        let remaining = max(0, outputByteLimit - capturedCount)
        let captured = data.prefix(remaining)
        if intoStandardError {
            stderrData.append(contentsOf: captured)
        } else {
            stdoutData.append(contentsOf: captured)
        }
        if captured.count < data.count {
            isOutputTruncated = true
        }
    }

    private func finish(process: Process) {
        outputLock.lock()
        let outData = stdoutData
        let errData = stderrData
        let isTruncated = isOutputTruncated
        outputLock.unlock()
        let errorOutput = String(decoding: errData, as: UTF8.self)

        lock.lock()
        let cancelled = wasCancelled
        lock.unlock()
        if cancelled {
            resume(throwing: CancellationError())
        } else if !successExitCodes.contains(process.terminationStatus) {
            let output = String(decoding: outData, as: UTF8.self)
            // Git can write progress to stderr and the actual failure (such as merge conflicts) to stdout.
            let message = [errorOutput, output]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
            resume(throwing: GitError.commandFailed(message))
        } else {
            resume(returning: GitProcessResult(data: outData, isTruncated: isTruncated, standardError: errData))
        }
    }

    private func cancel() {
        lock.lock()
        wasCancelled = true
        let process = task
        lock.unlock()
        guard let process, process.isRunning else { return }
        Self.terminateChildren(of: process.processIdentifier)
        process.terminate()
        // Completion waits for process exit and pipe draining before callers release credentials.
    }

    private static func terminateChildren(of pid: Int32) {
        var children = [Int32](repeating: 0, count: 4096)
        let capacity = Int32(children.count * MemoryLayout<Int32>.size)
        let count = children.withUnsafeMutableBytes { proc_listchildpids(pid, $0.baseAddress, capacity) }
        guard count > 0 else { return }
        for child in children.prefix(min(Int(count), children.count)) where child > 0 && child != pid {
            terminateChildren(of: child)
            kill(child, SIGTERM)
        }
    }

    private func resume(returning result: GitProcessResult) {
        complete { continuation in
            continuation.resume(returning: result)
        }
    }

    private func resume(throwing error: Error) {
        complete { continuation in
            continuation.resume(throwing: error)
        }
    }

    private func complete(_ resume: (CheckedContinuation<GitProcessResult, Error>) -> Void) {
        lock.lock()
        guard !didResume, let continuation else {
            lock.unlock()
            return
        }
        didResume = true
        self.continuation = nil
        self.task = nil
        self.stdout = nil
        self.stderr = nil
        lock.unlock()

        resume(continuation)
    }
}

/// Tracks Commit+-initiated working-tree mutations per worktree so automatic checkpoint
/// watchers can suppress FSEvents triggered by Commit+ itself.
nonisolated final class GitWorktreeMutationTracker: @unchecked Sendable {
    static let defaultGraceWindow: TimeInterval = 2.0

    private struct WorktreeState {
        var inFlightCount: Int = 0
        var lastMutationEnd: Date?
    }

    private let lock = NSLock()
    private var states: [String: WorktreeState] = [:]

    static func normalizedKey(for directory: URL) -> String {
        directory.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func beginMutation(in directory: URL) {
        let key = Self.normalizedKey(for: directory)
        lock.withLock {
            states[key, default: WorktreeState()].inFlightCount += 1
        }
    }

    func endMutation(in directory: URL, at date: Date = Date()) {
        let key = Self.normalizedKey(for: directory)
        lock.withLock {
            var state = states[key, default: WorktreeState()]
            state.inFlightCount = max(0, state.inFlightCount - 1)
            state.lastMutationEnd = date
            states[key] = state
        }
    }

    func recordDirectMutation(in directory: URL, at date: Date = Date()) {
        let key = Self.normalizedKey(for: directory)
        lock.withLock {
            var state = states[key, default: WorktreeState()]
            state.lastMutationEnd = date
            states[key] = state
        }
    }

    func isAppOriginated(
        in directory: URL,
        at date: Date = Date(),
        graceWindow: TimeInterval = defaultGraceWindow
    ) -> Bool {
        let key = Self.normalizedKey(for: directory)
        return lock.withLock {
            guard let state = states[key] else { return false }
            if state.inFlightCount > 0 { return true }
            guard let lastEnd = state.lastMutationEnd else { return false }
            let elapsed = date.timeIntervalSince(lastEnd)
            return elapsed >= 0 && elapsed <= graceWindow
        }
    }
}

actor GitStatusService {
    static let shared = GitStatusService()

    static let credentialHelperFallbackKey = "git.credentialHelperFallback"

    private let runner: (any GitCommandRunning)?
    let userDefaults: UserDefaults
    let runtimeManager: GitRuntimeManager
    let lfsRuntime: GitLFSRuntime
    let branchListCache = BranchListCache()
    nonisolated let mutationTracker = GitWorktreeMutationTracker()
    var lfsMutations = Set<String>()
    private var gitCorePaths: [String: Task<String, Error>] = [:]
    // Prevent two selected-patch operations from interleaving across windows for the same checkout.
    var activeCommitPatchRepositories: Set<String> = []

    init(
        runner: (any GitCommandRunning)? = nil,
        userDefaults: UserDefaults = .standard,
        runtimeManager: GitRuntimeManager = .shared,
        lfsRuntime: GitLFSRuntime = .shared
    ) {
        self.runner = runner
        self.userDefaults = userDefaults
        self.runtimeManager = runtimeManager
        self.lfsRuntime = lfsRuntime
    }

    func gitExecutable() async throws -> String {
        try await runtimeManager.executableURL().path
    }

    /// Unknown commands retain LFS setup because they may invoke filters or hooks.
    nonisolated static func requiresLFSRuntime(arguments: [String]) -> Bool {
        switch arguments.first {
        case "rev-parse", "rev-list", "merge-base", "for-each-ref", "show-ref", "check-ref-format":
            return false
        case "config":
            return arguments.contains("--edit") || arguments.contains("-e")
        case "branch":
            return arguments != ["branch", "--show-current"]
        case "remote":
            return arguments.count != 1 && arguments.dropFirst().first != "get-url"
        case "log":
            // Require the final option to suppress diffs, so textconv/external diff
            // drivers cannot invoke LFS. Do not mistake a path for this option.
            return arguments.last != "--no-patch" || arguments.contains("--")
        default:
            return true
        }
    }

    func gitExecutionContext(
        requiresLFS: Bool = true,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async throws -> (executable: String, environment: [String: String]) {
        let executableURL = try await runtimeManager.executableURL()
        var resolvedEnvironment = await runtimeManager.environment(
            for: executableURL,
            inheriting: environment
        )
        resolvedEnvironment["PATH"] = executableURL.deletingLastPathComponent().path + ":" + (resolvedEnvironment["PATH"] ?? "/usr/bin:/bin")
        guard requiresLFS else { return (executableURL.path, resolvedEnvironment) }
        if resolvedEnvironment["GIT_EXEC_PATH"] == nil {
            let pathTask: Task<String, Error>
            if let cached = gitCorePaths[executableURL.path] {
                pathTask = cached
            } else {
                // Share the in-flight lookup across the Welcome screen's concurrent
                // repository reads, as well as caching its completed result.
                let processEnvironment = resolvedEnvironment
                pathTask = Task {
                    do {
                        let result = try await GitProcessExecution(executable: executableURL.path, arguments: ["--exec-path"],
                            directory: FileManager.default.temporaryDirectory, environment: processEnvironment, outputByteLimit: 16_384).run()
                        return String(decoding: result.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    } catch {
                        gitCorePaths[executableURL.path] = nil
                        throw error
                    }
                }
                gitCorePaths[executableURL.path] = pathTask
            }
            resolvedEnvironment["GIT_EXEC_PATH"] = try await pathTask.value
        }
        return (executableURL.path, try await lfsRuntime.environment(inheriting: resolvedEnvironment))
    }

    func runGit(arguments: [String], in directory: URL) async throws -> String {
        if let runner {
            let startedAt = Date()
            do {
                let output = try await runner.runGit(arguments: arguments, in: directory)
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date().timeIntervalSince(startedAt),
                    error: nil
                )
                return output
            } catch {
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date().timeIntervalSince(startedAt),
                    error: error
                )
                throw error
            }
        }
        let data = try await runGitRaw(arguments: arguments, in: directory)
        return String(decoding: data, as: UTF8.self)
    }

    func runGit(arguments: [String], in directory: URL, environment: [String: String]) async throws -> String {
        if let runner {
            let startedAt = Date()
            do {
                let output = try await runner.runGit(
                    arguments: arguments,
                    in: directory,
                    environment: environment
                )
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date().timeIntervalSince(startedAt),
                    error: nil
                )
                return output
            } catch {
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date().timeIntervalSince(startedAt),
                    error: error
                )
                throw error
            }
        }
        let data = try await runGitRaw(arguments: arguments, in: directory, environment: environment)
        return String(decoding: data, as: UTF8.self)
    }

    func runGitBounded(
        arguments: [String],
        in directory: URL,
        environment: [String: String],
        outputByteLimit: Int
    ) async throws -> GitBoundedOutput {
        let limit = max(1, outputByteLimit)
        if let runner {
            let startedAt = Date.now
            do {
                let output = try await runner.runGit(
                    arguments: arguments,
                    in: directory,
                    environment: environment
                )
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date.now.timeIntervalSince(startedAt),
                    error: nil
                )
                let bytes = Data(output.utf8)
                return GitBoundedOutput(
                    text: String(decoding: bytes.prefix(limit), as: UTF8.self),
                    isTruncated: bytes.count > limit
                )
            } catch {
                await GitCommandLogStore.shared.record(
                    arguments: arguments,
                    directory: directory,
                    duration: Date.now.timeIntervalSince(startedAt),
                    error: error
                )
                throw error
            }
        }

        let startedAt = Date.now
        let tracksMutation = !RepositoryActionAudit.isSuppressed
            && RepositoryActionAudit.mayWriteWorkingTree(arguments: arguments)
        if tracksMutation { mutationTracker.beginMutation(in: directory) }
        defer { if tracksMutation { mutationTracker.endMutation(in: directory) } }
        do {
            let context = try await gitExecutionContext(
                requiresLFS: Self.requiresLFSRuntime(arguments: arguments), environment: environment
            )
            let execution = GitProcessExecution(
                executable: context.executable,
                arguments: arguments,
                directory: directory,
                environment: context.environment,
                outputByteLimit: limit
            )
            let result = try await execution.run()
            await GitCommandLogStore.shared.record(
                arguments: arguments,
                directory: directory,
                duration: Date.now.timeIntervalSince(startedAt),
                error: nil
            )
            await recordAudit(arguments: arguments, directory: directory, startedAt: startedAt, result: .success(result))
            return GitBoundedOutput(
                text: String(decoding: result.data, as: UTF8.self),
                isTruncated: result.isTruncated
            )
        } catch {
            await GitCommandLogStore.shared.record(
                arguments: arguments,
                directory: directory,
                duration: Date.now.timeIntervalSince(startedAt),
                error: error
            )
            await recordAudit(arguments: arguments, directory: directory, startedAt: startedAt, result: .failure(error))
            throw error
        }
    }

    func runGitRaw(arguments: [String], in directory: URL) async throws -> Data {
        try await runGitRaw(
            arguments: arguments,
            in: directory,
            environment: ProcessInfo.processInfo.environment
        )
    }

    func runGitRaw(arguments: [String], in directory: URL, environment: [String: String], outputByteLimit: Int? = nil, inputData: Data? = nil, successExitCodes: Set<Int32> = [0]) async throws -> Data {
        let startedAt = Date()
        let tracksMutation = !RepositoryActionAudit.isSuppressed
            && RepositoryActionAudit.mayWriteWorkingTree(arguments: arguments)
        if tracksMutation { mutationTracker.beginMutation(in: directory) }
        defer { if tracksMutation { mutationTracker.endMutation(in: directory) } }
        do {
            let context = try await gitExecutionContext(
                requiresLFS: Self.requiresLFSRuntime(arguments: arguments), environment: environment
            )
            let result = try await GitProcessExecution(
                executable: context.executable,
                arguments: arguments,
                directory: directory,
                environment: context.environment,
                outputByteLimit: outputByteLimit,
                inputData: inputData,
                successExitCodes: successExitCodes
            ).run()
            guard !result.isTruncated else {
                throw GitError.commandFailed("Git object exceeds the preview limit.")
            }
            await GitCommandLogStore.shared.record(
                arguments: arguments,
                directory: directory,
                duration: Date().timeIntervalSince(startedAt),
                error: nil
            )
            await recordAudit(arguments: arguments, directory: directory, startedAt: startedAt, result: .success(result))
            return result.data
        } catch {
            await GitCommandLogStore.shared.record(
                arguments: arguments,
                directory: directory,
                duration: Date().timeIntervalSince(startedAt),
                error: error
            )
            await recordAudit(arguments: arguments, directory: directory, startedAt: startedAt, result: .failure(error))
            throw error
        }
    }

    nonisolated func recordDirectWorkingTreeMutation(in directory: URL, at date: Date = Date()) {
        mutationTracker.recordDirectMutation(in: directory, at: date)
    }

    nonisolated func beginDirectWorkingTreeMutation(in directory: URL) {
        mutationTracker.beginMutation(in: directory)
    }

    nonisolated func endDirectWorkingTreeMutation(in directory: URL, at date: Date = Date()) {
        mutationTracker.endMutation(in: directory, at: date)
    }

    nonisolated func isWorkingTreeMutationAppOriginated(
        in directory: URL,
        at date: Date = Date(),
        graceWindow: TimeInterval = GitWorktreeMutationTracker.defaultGraceWindow
    ) -> Bool {
        mutationTracker.isAppOriginated(in: directory, at: date, graceWindow: graceWindow)
    }

    /// Records a finished mutating command in the session action audit. Read-only queries
    /// return before doing any work, and audit failures never affect the Git call.
    private func recordAudit(
        arguments: [String],
        directory: URL,
        startedAt: Date,
        result: Result<GitProcessResult, Error>
    ) async {
        guard !RepositoryActionAudit.isDisabledForProcess else { return }
        await Self.recordAudit(
            arguments: arguments,
            directory: directory,
            startedAt: startedAt,
            standardOutput: try? result.get().data,
            standardError: try? result.get().standardError,
            error: { if case .failure(let error) = result { error } else { nil } }()
        )
    }

    static func recordAudit(
        arguments: [String],
        directory: URL,
        startedAt: Date,
        standardOutput: Data?,
        standardError: Data?,
        error: Error?,
        store: RepositoryActionAuditStore? = nil
    ) async {
        guard !RepositoryActionAudit.isDisabledForProcess,
              !RepositoryActionAudit.isSuppressed,
              RepositoryActionAudit.isAuditable(arguments: arguments) else { return }
        let auditStore = store ?? .shared
        let status: RepositoryActionAuditStatus
        let output: String
        if let error {
            let cancelled = error is CancellationError
            status = cancelled ? .cancelled : .failed
            output = cancelled ? "" : error.localizedDescription
        } else {
            status = .succeeded
            output = [standardError, standardOutput]
                .compactMap { $0.map { String(decoding: $0, as: UTF8.self) } }
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "\n")
        }
        await auditStore.record(RepositoryActionAuditRecord(
            repositoryPath: directory.standardizedFileURL.path,
            title: RepositoryActionAudit.title(arguments: arguments),
            origin: RepositoryActionAudit.effectiveOrigin,
            actorName: RepositoryActionAudit.agentActor,
            command: RepositoryActionAudit.displayCommand(arguments: arguments),
            output: RepositoryActionAudit.redactedOutput(output),
            status: status,
            finishedAt: .now,
            duration: Date.now.timeIntervalSince(startedAt)
        ))
    }

    func clearSessionCaches() async {
        await branchListCache.removeAll()
    }

    func runProcessRaw(executableURL: URL, arguments: [String], in directory: URL) async throws -> Data {
        try await runProcessRaw(
            executableURL: executableURL,
            arguments: arguments,
            in: directory,
            environment: ProcessInfo.processInfo.environment
        )
    }

    func runProcessRaw(
        executableURL: URL,
        arguments: [String],
        in directory: URL,
        environment: [String: String],
        outputByteLimit: Int? = nil
    ) async throws -> Data {
        let result = try await GitProcessExecution(
            executable: executableURL.path,
            arguments: arguments,
            directory: directory,
            environment: environment,
            outputByteLimit: outputByteLimit
        ).run()
        guard !result.isTruncated else { throw GitError.commandFailed("Command output exceeded the safety limit.") }
        return result.data
    }

    struct PushOptions: Hashable {
        var remote: String = "origin"
        var branches: [String] = []
        var branchMappings: [String: String] = [:] // local branch -> remote branch name
        var tags: [String] = []
        var forceTags: Bool = false
        var pushTags: Bool = false
    }

    struct PullOptions {
        var commitMerged: Bool = true
        var includeMessages: Bool = true
        var noFastForward: Bool = false
        var rebaseInstead: Bool = false
    }

    struct MergeOptions {
        var noFastForward: Bool = false
        var squash: Bool = false
        var message: String = ""
    }

    struct StashOptions {
        var message: String = ""
        var keepIndex: Bool = false
        var paths: [String] = []
        var includeUntracked: Bool = false
    }

    struct FetchOptions: Hashable {
        var fetchAllRemotes: Bool = true
        var prune: Bool = false
        var fetchTags: Bool = false
    }

    enum ConflictResolution {
        case ours, theirs
    }
}
