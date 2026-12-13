// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import os

struct LocalCLIResult: Sendable {
    let status: Int32
    let standardOutput: Data
    let standardError: Data
}

enum LocalCLIError: LocalizedError {
    case timedOut(String)

    var errorDescription: String? {
        switch self {
        case .timedOut(let name):
            "\(name) did not answer in time."
        }
    }
}

/// Finds and runs command-line tools the user installed themselves.
protocol LocalCLIRunning: Sendable {
    func executableURL(named name: String) -> URL?
    /// `directory` is a private scratch directory: it is the working directory and
    /// holds the input and output files of the run.
    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration
    ) async throws -> LocalCLIResult
    /// Like `run`, also delivering each line of output as the tool writes it.
    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration,
        onOutputLine: @escaping @Sendable (Data) async -> Void
    ) async throws -> LocalCLIResult
}

extension LocalCLIRunning {
    /// For runners that only have the output once the tool has exited.
    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration,
        onOutputLine: @escaping @Sendable (Data) async -> Void
    ) async throws -> LocalCLIResult {
        let result = try await run(
            executableURL: executableURL,
            arguments: arguments,
            input: input,
            directory: directory,
            timeout: timeout
        )
        for line in result.standardOutput.split(separator: UInt8(ascii: "\n")) {
            await onOutputLine(Data(line))
        }
        return result
    }
}

struct ProcessLocalCLIRunner: LocalCLIRunning {
    /// Apps opened from Finder do not get the shell's PATH, so the usual install
    /// locations are searched directly.
    static func searchDirectories(
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String] {
        let homeDirectories = [".local/bin", ".claude/local", ".npm-global/bin", ".bun/bin", ".volta/bin"]
            .map { home.appendingPathComponent($0).path }
        let nodeVersions = home.appendingPathComponent(".nvm/versions/node")
        let nvmDirectories = ((try? FileManager.default.contentsOfDirectory(atPath: nodeVersions.path)) ?? [])
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            .map { nodeVersions.appendingPathComponent($0).appendingPathComponent("bin").path }
        let pathDirectories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        return homeDirectories
            + ["/opt/homebrew/bin", "/usr/local/bin"]
            + nvmDirectories
            + pathDirectories
    }

    func executableURL(named name: String) -> URL? {
        Self.searchDirectories()
            .map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration
    ) async throws -> LocalCLIResult {
        try await execute(executableURL, arguments, input, directory, timeout, onOutputLine: nil)
    }

    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration,
        onOutputLine: @escaping @Sendable (Data) async -> Void
    ) async throws -> LocalCLIResult {
        try await execute(executableURL, arguments, input, directory, timeout, onOutputLine: onOutputLine)
    }

    private func execute(
        _ executableURL: URL,
        _ arguments: [String],
        _ input: String,
        _ directory: URL,
        _ timeout: Duration,
        onOutputLine: (@Sendable (Data) async -> Void)?
    ) async throws -> LocalCLIResult {
        // Files rather than pipes: a large prompt or answer cannot block either side.
        let inputURL = directory.appendingPathComponent("stdin")
        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        try Data(input.utf8).write(to: inputURL)
        try Data().write(to: outputURL)
        try Data().write(to: errorURL)

        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        // npm-installed CLIs start `node` from PATH.
        environment["PATH"] = ([executableURL.deletingLastPathComponent().path]
            + Self.searchDirectories()
            + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .joined(separator: ":")
        process.environment = environment
        let inputHandle = try FileHandle(forReadingFrom: inputURL)
        let outputHandle = try FileHandle(forWritingTo: outputURL)
        let errorHandle = try FileHandle(forWritingTo: errorURL)
        defer {
            try? inputHandle.close()
            try? outputHandle.close()
            try? errorHandle.close()
        }
        process.standardInput = inputHandle
        process.standardOutput = outputHandle
        process.standardError = errorHandle

        let exits = AsyncStream<Void> { continuation in
            process.terminationHandler = { _ in
                continuation.yield()
                continuation.finish()
            }
        }
        try Task.checkCancellation()
        try process.run()
        let hasExited = OSAllocatedUnfairLock(initialState: false)
        let follower = onOutputLine.map { onLine in
            Task.detached { await Self.follow(outputURL, until: hasExited, onLine: onLine) }
        }
        let deadline = Task {
            try await Task.sleep(for: timeout)
            process.terminate()
            return true
        }
        await withTaskCancellationHandler {
            // A detached wait, so cancellation still waits for the process to exit.
            await Task.detached {
                for await _ in exits { break }
            }.value
        } onCancel: {
            process.terminate()
        }
        deadline.cancel()
        hasExited.withLock { $0 = true }
        await follower?.value
        let didTimeOut = (try? await deadline.value) ?? false
        try Task.checkCancellation()
        if didTimeOut { throw LocalCLIError.timedOut(executableURL.lastPathComponent) }
        return LocalCLIResult(
            status: process.terminationStatus,
            standardOutput: (try? Data(contentsOf: outputURL)) ?? Data(),
            standardError: (try? Data(contentsOf: errorURL)) ?? Data()
        )
    }

    /// Reads the growing output file and hands over every completed line.
    private static func follow(
        _ url: URL,
        until hasExited: OSAllocatedUnfairLock<Bool>,
        onLine: @Sendable (Data) async -> Void
    ) async {
        guard let reader = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? reader.close() }
        var buffer = Data()
        while true {
            // Sampled before reading, so output written just before the exit is not missed.
            let isLastPass = hasExited.withLock { $0 }
            buffer.append((try? reader.readToEnd()) ?? Data())
            while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                await onLine(Data(buffer[buffer.startIndex..<newline]))
                buffer.removeSubrange(buffer.startIndex...newline)
            }
            if isLastPass { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
