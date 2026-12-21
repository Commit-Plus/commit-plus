// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum MCPClientKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case claudeCode
    case codex
    case antigravity
    case openCode
    case cursor
    case vsCode
    case githubCopilotCLI
    case geminiCLI

    var id: Self { self }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .cursor: "Cursor"
        case .vsCode: "Visual Studio Code"
        case .githubCopilotCLI: "GitHub Copilot CLI"
        case .geminiCLI: "Gemini CLI"
        case .antigravity: "Antigravity (agy)"
        case .openCode: "OpenCode"
        }
    }

    var configurationDescription: String {
        switch self {
        case .claudeCode: "Adds through the claude command"
        case .codex: "Adds through the codex command"
        case .cursor: "Edits ~/.cursor/mcp.json"
        case .vsCode: "Adds through the code command"
        case .githubCopilotCLI: "Adds through the copilot command"
        case .geminiCLI: "Edits ~/.gemini/settings.json"
        case .antigravity: "Edits ~/.gemini/config/mcp_config.json"
        case .openCode: "Adds through the opencode command"
        }
    }

    var logoAssetName: String? {
        switch self {
        case .claudeCode: "claude-icon"
        case .codex: "chatgpt"
        case .githubCopilotCLI: "github-copilot"
        case .geminiCLI: "gemini"
        case .cursor, .vsCode, .antigravity, .openCode: nil
        }
    }

    var systemImage: String {
        switch self {
        case .claudeCode, .codex, .githubCopilotCLI, .geminiCLI: "terminal"
        case .cursor: "cursorarrow.rays"
        case .vsCode: "chevron.left.forwardslash.chevron.right"
        case .antigravity: "sparkles"
        case .openCode: "terminal"
        }
    }
}

nonisolated enum MCPClientInstallStatus: Equatable, Sendable {
    case notFound
    case notInstalled
    case installed
    case outdated(registeredPath: String)
}

nonisolated struct MCPClientManualSetup: Equatable, Sendable {
    let settingsFileURL: URL
    /// Terminal command that does the same as Install, for clients that have one.
    let command: String?
    /// Entry to add to the settings file.
    let configuration: String
    let note: String
}

nonisolated struct MCPClientState: Identifiable, Equatable, Sendable {
    let kind: MCPClientKind
    let status: MCPClientInstallStatus
    let manualSetup: MCPClientManualSetup

    var id: MCPClientKind { kind }
}

nonisolated struct MCPCommandResult: Equatable, Sendable {
    let exitCode: Int32
    let standardOutput: String
    let standardError: String
}

nonisolated protocol MCPClientCommandRunning: Sendable {
    func run(executableURL: URL, arguments: [String], timeout: Duration) async throws -> MCPCommandResult
}

nonisolated struct ProcessMCPClientCommandRunner: MCPClientCommandRunning {
    func run(executableURL: URL, arguments: [String], timeout: Duration) async throws -> MCPCommandResult {
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        // Provide a sensible PATH so Node/Homebrew shims inside client CLIs can find their runtimes.
        var env = ProcessInfo.processInfo.environment
        let extraDirs = [
            executableURL.deletingLastPathComponent().path,
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin"
        ]
        let existingPath = env["PATH"] ?? ""
        let merged = (extraDirs + existingPath.split(separator: ":").map(String.init))
            .reduce(into: [String]()) { acc, dir in
                if !dir.isEmpty && !acc.contains(dir) { acc.append(dir) }
            }
        env["PATH"] = merged.joined(separator: ":")
        process.environment = env

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false
            var outData = Data()
            var errData = Data()
            let readGroup = DispatchGroup()

            let finish: (Result<MCPCommandResult, Error>) -> Void = { result in
                let shouldResume = lock.withLock { () -> Bool in
                    guard !finished else { return false }
                    finished = true
                    return true
                }
                guard shouldResume else { return }
                continuation.resume(with: result)
            }

            readGroup.enter()
            readGroup.enter()

            // Set before launch: a command that exits at once would otherwise never report back.
            process.terminationHandler = { proc in
                readGroup.notify(queue: DispatchQueue.global(qos: .userInitiated)) {
                    finish(.success(MCPCommandResult(
                        exitCode: proc.terminationStatus,
                        standardOutput: String(decoding: outData, as: UTF8.self),
                        standardError: String(decoding: errData, as: UTF8.self)
                    )))
                }
            }

            do {
                try process.run()
            } catch {
                readGroup.leave()
                readGroup.leave()
                finish(.failure(error))
                return
            }

            DispatchQueue.global(qos: .userInitiated).async {
                outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.leave()
            }
            DispatchQueue.global(qos: .userInitiated).async {
                errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                readGroup.leave()
            }

            let timeoutSeconds = max(1, Int(timeout.components.seconds))
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .seconds(timeoutSeconds)) {
                let isFinished = lock.withLock { finished }
                guard !isFinished else { return }
                if process.isRunning {
                    process.terminate()
                }
                finish(.failure(MCPClientInstallerError.commandTimedOut(executableURL.lastPathComponent)))
            }
        }
    }
}

nonisolated enum MCPClientInstallerError: LocalizedError, Equatable, Sendable {
    case appTranslocated
    case helperMissing(String)
    case clientNotFound(String)
    case invalidJSONFile(String)
    case commandTimedOut(String)
    case commandFailed(String)
    case manualRemovalRequired(String)

    var errorDescription: String? {
        switch self {
        case .appTranslocated:
            return "Move Commit+ to your Applications folder before connecting MCP clients so the helper path stays valid."
        case .helperMissing(let path):
            return "The Commit+ helper binary was not found at \(path). Reinstall Commit+ and try again."
        case .clientNotFound(let name):
            return "\(name) was not found on this Mac. You can still copy the manual settings below."
        case .invalidJSONFile(let path):
            return "Could not read \(path) as plain JSON. The file was left unchanged—copy the manual settings below to add Commit+ by hand."
        case .commandTimedOut(let command):
            return "Timed out waiting for \(command) to finish. Copy the manual settings below to finish setup by hand."
        case .commandFailed(let detail):
            return AgentOutputRedactor.redact(detail)
        case .manualRemovalRequired(let message):
            return message
        }
    }
}

/// Detects, installs, updates, and removes Commit+ (`commit-plus`) in supported MCP clients.
/// All filesystem and subprocess interactions are injectable so tests run in an isolated
/// temporary home directory with a fake command runner and never touch real user settings.
nonisolated final class MCPClientInstaller: @unchecked Sendable {
    static let serverName = "commit-plus"
    static let expectedArgs = ["mcp"]

    let homeDirectory: URL
    let helperURL: URL
    private let applicationsDirectories: [URL]
    private let commandRunner: any MCPClientCommandRunning
    private let extraSearchDirectories: [URL]
    private let includeSystemPathAndLoginShell: Bool
    private let commandTimeout: Duration
    private let cacheLock = NSLock()
    private var cachedLoginShellPathDirectories: [URL]?

    init(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        helperURL: URL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/commit"),
        applicationsDirectories: [URL]? = nil,
        commandRunner: any MCPClientCommandRunning = ProcessMCPClientCommandRunner(),
        extraSearchDirectories: [URL]? = nil,
        includeSystemPathAndLoginShell: Bool = true,
        commandTimeout: Duration = .seconds(15)
    ) {
        self.homeDirectory = homeDirectory.standardizedFileURL
        self.helperURL = helperURL.standardizedFileURL
        self.applicationsDirectories = applicationsDirectories ?? [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            homeDirectory.appendingPathComponent("Applications", isDirectory: true)
        ]
        self.commandRunner = commandRunner
        self.extraSearchDirectories = extraSearchDirectories ?? [
            homeDirectory.appendingPathComponent(".local/bin", isDirectory: true),
            homeDirectory.appendingPathComponent("Library/pnpm", isDirectory: true),
            homeDirectory.appendingPathComponent(".opencode/bin", isDirectory: true),
            homeDirectory.appendingPathComponent(".bun/bin", isDirectory: true),
            URL(fileURLWithPath: "/opt/homebrew/bin", isDirectory: true),
            URL(fileURLWithPath: "/usr/local/bin", isDirectory: true)
        ]
        self.includeSystemPathAndLoginShell = includeSystemPathAndLoginShell
        self.commandTimeout = commandTimeout
    }

    var helperPath: String {
        helperURL.path
    }

    var isAppTranslocated: Bool {
        helperPath.contains("/AppTranslocation/")
    }

    // MARK: - Detection

    func detectAll() -> [MCPClientState] {
        MCPClientKind.allCases.map { detect($0) }
    }

    func detect(_ kind: MCPClientKind) -> MCPClientState {
        let status = detectStatus(for: kind)
        return MCPClientState(
            kind: kind,
            status: status,
            manualSetup: manualSetup(for: kind)
        )
    }

    private func detectStatus(for kind: MCPClientKind) -> MCPClientInstallStatus {
        switch kind {
        case .claudeCode:
            let entry = readJSONServerEntry(
                at: claudeConfigURL,
                containerKeyPath: ["mcpServers"]
            )
            if let entry {
                return status(for: entry)
            }
            return findExecutable(named: "claude") != nil ? .notInstalled : .notFound

        case .codex:
            let entry = readCodexTOMLEntry(at: codexConfigURL)
            if let entry {
                return status(for: entry)
            }
            return findExecutable(named: "codex") != nil ? .notInstalled : .notFound

        case .cursor:
            let entry = readJSONServerEntry(
                at: cursorConfigURL,
                containerKeyPath: ["mcpServers"]
            )
            if let entry {
                return status(for: entry)
            }
            let present = appExists("Cursor.app")
                || FileManager.default.fileExists(atPath: homeDirectory.appendingPathComponent(".cursor").path)
            return present ? .notInstalled : .notFound

        case .vsCode:
            let entry = readJSONServerEntry(
                at: vsCodeMCPConfigURL,
                containerKeyPath: ["servers"]
            ) ?? readJSONServerEntry(
                at: vsCodeSettingsURL,
                containerKeyPath: ["mcp", "servers"]
            )
            if let entry {
                return status(for: entry)
            }
            return findVSCodeExecutable() != nil ? .notInstalled : .notFound

        case .githubCopilotCLI:
            let entry = readJSONServerEntry(
                at: copilotConfigURL,
                containerKeyPath: ["mcpServers"]
            )
            if let entry {
                return status(for: entry)
            }
            return findExecutable(named: "copilot") != nil ? .notInstalled : .notFound

        case .geminiCLI:
            let entry = readJSONServerEntry(
                at: geminiSettingsURL,
                containerKeyPath: ["mcpServers"]
            )
            if let entry {
                return status(for: entry)
            }
            let present = findExecutable(named: "gemini") != nil
                || FileManager.default.fileExists(atPath: geminiSettingsURL.path)
            return present ? .notInstalled : .notFound

        case .antigravity:
            let entry = readJSONServerEntry(
                at: antigravityConfigURL,
                containerKeyPath: ["mcpServers"]
            )
            if let entry {
                return status(for: entry)
            }
            let present = findExecutable(named: "agy") != nil
                || appExists("Antigravity.app")
                || FileManager.default.fileExists(atPath: antigravityConfigURL.deletingLastPathComponent().path)
            return present ? .notInstalled : .notFound

        case .openCode:
            for fileURL in openCodeConfigURLs {
                for keyPath in Self.openCodeKeyPaths {
                    if let entry = readJSONServerEntry(at: fileURL, containerKeyPath: keyPath) {
                        return status(for: entry)
                    }
                }
            }
            return findOpenCodeExecutable() != nil ? .notInstalled : .notFound
        }
    }

    private func status(for entry: RegisteredEntry) -> MCPClientInstallStatus {
        let registered = URL(fileURLWithPath: entry.command).standardizedFileURL.path
        let expected = helperURL.standardizedFileURL.path
        if registered == expected && entry.args == Self.expectedArgs {
            return .installed
        }
        return .outdated(registeredPath: entry.command)
    }

    // MARK: - Install / Update / Remove

    func install(_ kind: MCPClientKind) async throws {
        try validateHelperForInstall()
        try await applyInstall(kind, isUpdate: false)
    }

    func update(_ kind: MCPClientKind) async throws {
        try validateHelperForInstall()
        try await applyInstall(kind, isUpdate: true)
    }

    func remove(_ kind: MCPClientKind) async throws {
        switch kind {
        case .claudeCode:
            guard let executable = findExecutable(named: "claude") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "remove", "--scope", "user", Self.serverName]
            )

        case .codex:
            guard let executable = findExecutable(named: "codex") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "remove", Self.serverName]
            )

        case .cursor:
            try removeJSONEntry(at: cursorConfigURL)

        case .vsCode:
            throw MCPClientInstallerError.manualRemovalRequired(
                "Visual Studio Code does not provide a command to remove MCP servers. Open the Command Palette in Visual Studio Code, run \"MCP: Open User Configuration\", and remove the \"commit-plus\" entry under \"servers\"."
            )

        case .githubCopilotCLI:
            guard let executable = findExecutable(named: "copilot") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "remove", Self.serverName]
            )

        case .geminiCLI:
            try removeJSONEntry(at: geminiSettingsURL)

        case .antigravity:
            try removeJSONEntry(at: antigravityConfigURL)

        case .openCode:
            // OpenCode has no remove command.
            for fileURL in openCodeConfigURLs {
                for keyPath in Self.openCodeKeyPaths
                where readJSONServerEntry(at: fileURL, containerKeyPath: keyPath) != nil {
                    try removeJSONEntry(at: fileURL, containerKeyPath: keyPath)
                }
            }
        }
    }

    private func validateHelperForInstall() throws {
        if isAppTranslocated {
            throw MCPClientInstallerError.appTranslocated
        }
        guard FileManager.default.isExecutableFile(atPath: helperPath) else {
            throw MCPClientInstallerError.helperMissing(helperPath)
        }
    }

    private func applyInstall(_ kind: MCPClientKind, isUpdate: Bool) async throws {
        switch kind {
        case .claudeCode:
            guard let executable = findExecutable(named: "claude") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            if isUpdate {
                _ = try? await commandRunner.run(
                    executableURL: executable,
                    arguments: ["mcp", "remove", "--scope", "user", Self.serverName],
                    timeout: commandTimeout
                )
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "add", "--scope", "user", Self.serverName, "--", helperPath, "mcp"]
            )

        case .codex:
            guard let executable = findExecutable(named: "codex") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            if isUpdate {
                _ = try? await commandRunner.run(
                    executableURL: executable,
                    arguments: ["mcp", "remove", Self.serverName],
                    timeout: commandTimeout
                )
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "add", Self.serverName, "--", helperPath, "mcp"]
            )

        case .cursor:
            try mergeJSONEntry(at: cursorConfigURL)

        case .vsCode:
            guard let executable = findVSCodeExecutable() else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            let payload: [String: Any] = [
                "name": Self.serverName,
                "type": "stdio",
                "command": helperPath,
                "args": Self.expectedArgs,
                "cwd": "${workspaceFolder}"
            ]
            let data = try JSONSerialization.data(
                withJSONObject: payload,
                options: [.sortedKeys, .withoutEscapingSlashes]
            )
            let json = String(decoding: data, as: UTF8.self)
            try await runChecked(
                executable: executable,
                arguments: ["--add-mcp", json]
            )

        case .githubCopilotCLI:
            guard let executable = findExecutable(named: "copilot") else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            if isUpdate {
                _ = try? await commandRunner.run(
                    executableURL: executable,
                    arguments: ["mcp", "remove", Self.serverName],
                    timeout: commandTimeout
                )
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "add", Self.serverName, "--", helperPath, "mcp"]
            )

        case .geminiCLI:
            try mergeJSONEntry(at: geminiSettingsURL)

        case .antigravity:
            try mergeJSONEntry(at: antigravityConfigURL)

        case .openCode:
            // Adding again replaces the entry, and the command writes the layout its own version expects.
            guard let executable = findOpenCodeExecutable() else {
                throw MCPClientInstallerError.clientNotFound(kind.displayName)
            }
            try await runChecked(
                executable: executable,
                arguments: ["mcp", "add", "--global", Self.serverName, "--", helperPath, "mcp"]
            )
        }
    }

    private func runChecked(executable: URL, arguments: [String]) async throws {
        let result = try await commandRunner.run(
            executableURL: executable,
            arguments: arguments,
            timeout: commandTimeout
        )
        guard result.exitCode == 0 else {
            let rawDetail = [result.standardError, result.standardOutput]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty }
                ?? "\(executable.lastPathComponent) exited with status \(result.exitCode)."
            throw MCPClientInstallerError.commandFailed(rawDetail)
        }
    }

    // MARK: - Manual Settings Snippets

    func manualSetup(for kind: MCPClientKind) -> MCPClientManualSetup {
        let quotedHelper = GitCommandLogStore.shellQuoted(helperPath)
        let escapedHelper = Self.escapeJSONString(helperPath)
        let newSessionNote = "Start a new \(kind.displayName) session to use Commit+."

        switch kind {
        case .claudeCode:
            return MCPClientManualSetup(
                settingsFileURL: claudeConfigURL,
                command: "claude mcp add --scope user \(Self.serverName) -- \(quotedHelper) mcp",
                configuration: Self.jsonConfiguration(["mcpServers"], fields: [
                    "\"type\": \"stdio\"", "\"command\": \"\(escapedHelper)\"", "\"args\": [\"mcp\"]"
                ]),
                note: newSessionNote
            )
        case .codex:
            return MCPClientManualSetup(
                settingsFileURL: codexConfigURL,
                command: "codex mcp add \(Self.serverName) -- \(quotedHelper) mcp",
                configuration: """
                [mcp_servers.\(Self.serverName)]
                command = "\(escapedHelper)"
                args = ["mcp"]
                """,
                note: newSessionNote
            )
        case .openCode:
            let executableName = findOpenCodeExecutable()?.lastPathComponent ?? "opencode"
            return MCPClientManualSetup(
                settingsFileURL: openCodeConfigURLs.first { FileManager.default.fileExists(atPath: $0.path) }
                    ?? openCodeConfigURLs[0],
                command: "\(executableName) mcp add --global \(Self.serverName) -- \(quotedHelper) mcp",
                configuration: Self.jsonConfiguration(["mcp", "servers"], fields: [
                    "\"type\": \"local\"", "\"command\": [\"\(escapedHelper)\", \"mcp\"]"
                ]),
                note: newSessionNote
            )
        case .vsCode:
            return MCPClientManualSetup(
                settingsFileURL: vsCodeMCPConfigURL,
                command: nil,
                configuration: Self.jsonConfiguration(["servers"], fields: [
                    "\"type\": \"stdio\"", "\"command\": \"\(escapedHelper)\"",
                    "\"args\": [\"mcp\"]", "\"cwd\": \"${workspaceFolder}\""
                ]),
                note: "Open a folder in Visual Studio Code to use Commit+."
            )
        case .githubCopilotCLI:
            return MCPClientManualSetup(
                settingsFileURL: copilotConfigURL,
                command: "copilot mcp add \(Self.serverName) -- \(quotedHelper) mcp",
                configuration: standardConfiguration(escapedHelper: escapedHelper),
                note: newSessionNote
            )
        case .cursor, .geminiCLI, .antigravity:
            let fileURL = switch kind {
            case .cursor: cursorConfigURL
            case .geminiCLI: geminiSettingsURL
            default: antigravityConfigURL
            }
            return MCPClientManualSetup(
                settingsFileURL: fileURL,
                command: nil,
                configuration: standardConfiguration(escapedHelper: escapedHelper),
                note: newSessionNote
            )
        }
    }

    private func standardConfiguration(escapedHelper: String) -> String {
        Self.jsonConfiguration(["mcpServers"], fields: [
            "\"command\": \"\(escapedHelper)\"", "\"args\": [\"mcp\"]"
        ])
    }

    /// Written by hand so the fields keep a readable order.
    private static func jsonConfiguration(_ keyPath: [String], fields: [String]) -> String {
        let keys = keyPath + [serverName]
        var lines = ["{"]
        for (depth, key) in keys.enumerated() {
            lines.append(String(repeating: "  ", count: depth + 1) + "\"\(key)\": {")
        }
        let fieldIndent = String(repeating: "  ", count: keys.count + 1)
        lines.append(fields.map { fieldIndent + $0 }.joined(separator: ",\n"))
        for depth in stride(from: keys.count, through: 0, by: -1) {
            lines.append(String(repeating: "  ", count: depth) + "}")
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeJSONString(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Config File Paths

    var claudeConfigURL: URL {
        homeDirectory.appendingPathComponent(".claude.json")
    }

    var codexConfigURL: URL {
        homeDirectory.appendingPathComponent(".codex/config.toml")
    }

    var cursorConfigURL: URL {
        homeDirectory.appendingPathComponent(".cursor/mcp.json")
    }

    var vsCodeMCPConfigURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Code/User/mcp.json")
    }

    var vsCodeSettingsURL: URL {
        homeDirectory.appendingPathComponent("Library/Application Support/Code/User/settings.json")
    }

    var copilotConfigURL: URL {
        homeDirectory.appendingPathComponent(".copilot/mcp-config.json")
    }

    var geminiSettingsURL: URL {
        homeDirectory.appendingPathComponent(".gemini/settings.json")
    }

    var antigravityConfigURL: URL {
        homeDirectory.appendingPathComponent(".gemini/config/mcp_config.json")
    }

    /// OpenCode 1 and 2 share this folder. The first file is the one used when none exists.
    var openCodeConfigURLs: [URL] {
        ["opencode.json", "opencode.jsonc"].map {
            homeDirectory.appendingPathComponent(".config/opencode").appendingPathComponent($0)
        }
    }

    /// OpenCode 2 nests servers under `mcp.servers`; OpenCode 1 puts them directly under `mcp`.
    private static let openCodeKeyPaths = [["mcp", "servers"], ["mcp"]]

    // MARK: - Read-Only Entry Parsers (commit-plus only)

    private struct RegisteredEntry: Equatable {
        let command: String
        let args: [String]
    }

    private func readJSONServerEntry(at fileURL: URL, containerKeyPath: [String]) -> RegisteredEntry? {
        guard let data = try? Data(contentsOf: fileURL),
              !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var current: [String: Any] = root
        for key in containerKeyPath {
            guard let next = current[key] as? [String: Any] else { return nil }
            current = next
        }
        guard let entry = current[Self.serverName] as? [String: Any] else { return nil }
        // OpenCode keeps the program and its arguments in one array.
        if let commandLine = entry["command"] as? [String], let command = commandLine.first {
            return RegisteredEntry(command: command, args: Array(commandLine.dropFirst()))
        }
        guard let command = entry["command"] as? String else { return nil }
        let args = entry["args"] as? [String] ?? []
        return RegisteredEntry(command: command, args: args)
    }

    /// Reads ONLY the `[mcp_servers.commit-plus]` (or `[mcp_servers."commit-plus"]`) section
    /// of a Codex `config.toml` file, ignoring every other section and setting.
    private func readCodexTOMLEntry(at fileURL: URL) -> RegisteredEntry? {
        guard let data = try? Data(contentsOf: fileURL),
              let content = String(data: data, encoding: .utf8) else {
            return nil
        }
        var inTargetSection = false
        var command: String?
        var args: [String] = []

        for rawLine in content.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            if line.hasPrefix("[") && !line.hasPrefix("[[") {
                if let close = line.firstIndex(of: "]") {
                    let header = String(line[line.index(after: line.startIndex)..<close])
                        .trimmingCharacters(in: .whitespaces)
                    inTargetSection = (header == "mcp_servers.\(Self.serverName)"
                        || header == "mcp_servers.\"\(Self.serverName)\""
                        || header == "mcp_servers.'\(Self.serverName)'")
                } else {
                    inTargetSection = false
                }
                continue
            }
            guard inTargetSection, let eqIndex = line.firstIndex(of: "=") else { continue }
            let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            switch key {
            case "command":
                command = Self.parseTOMLString(rawValue)
            case "args":
                args = Self.parseTOMLStringArray(rawValue)
            default:
                break
            }
        }

        guard let command else { return nil }
        return RegisteredEntry(command: command, args: args)
    }

    private static func parseTOMLString(_ raw: String) -> String? {
        guard let quote = raw.first, quote == "\"" || quote == "'" else { return nil }
        var result = ""
        var index = raw.index(after: raw.startIndex)
        while index < raw.endIndex {
            let ch = raw[index]
            if quote == "\"" && ch == "\\" {
                let next = raw.index(after: index)
                guard next < raw.endIndex else { return nil }
                let escaped = raw[next]
                switch escaped {
                case "n": result.append("\n")
                case "t": result.append("\t")
                case "r": result.append("\r")
                case "\"": result.append("\"")
                case "\\": result.append("\\")
                default: result.append(escaped)
                }
                index = raw.index(after: next)
                continue
            }
            if ch == quote {
                return result
            }
            result.append(ch)
            index = raw.index(after: index)
        }
        return nil
    }

    private static func parseTOMLStringArray(_ raw: String) -> [String] {
        guard raw.first == "[", let close = raw.lastIndex(of: "]"), close > raw.startIndex else {
            return []
        }
        let inner = raw[raw.index(after: raw.startIndex)..<close]
        var items: [String] = []
        var index = inner.startIndex
        while index < inner.endIndex {
            let ch = inner[index]
            if ch == "\"" || ch == "'" {
                let tail = String(inner[index...])
                if let parsed = parseTOMLString(tail) {
                    items.append(parsed)
                }
                // Advance past closing quote.
                index = inner.index(after: index)
                while index < inner.endIndex {
                    if ch == "\"" && inner[index] == "\\" {
                        index = inner.index(after: index)
                        if index < inner.endIndex { index = inner.index(after: index) }
                        continue
                    }
                    if inner[index] == ch {
                        index = inner.index(after: index)
                        break
                    }
                    index = inner.index(after: index)
                }
            } else {
                index = inner.index(after: index)
            }
        }
        return items
    }

    // MARK: - Safe JSON Merge

    private func mergeJSONEntry(at fileURL: URL) throws {
        try updateJSONConfig(at: fileURL) { servers in
            servers[Self.serverName] = [
                "command": helperPath,
                "args": Self.expectedArgs
            ]
        }
    }

    private func removeJSONEntry(at fileURL: URL, containerKeyPath: [String] = ["mcpServers"]) throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        try updateJSONConfig(at: fileURL, containerKeyPath: containerKeyPath) { servers in
            servers.removeValue(forKey: Self.serverName)
        }
    }

    private func updateJSONConfig(
        at fileURL: URL,
        containerKeyPath: [String] = ["mcpServers"],
        mutateServers: (inout [String: Any]) -> Void
    ) throws {
        let fm = FileManager.default
        let targetURL = resolveTargetPreservingSymlink(fileURL)
        let targetDir = targetURL.deletingLastPathComponent()

        var root: [String: Any] = [:]
        var originalPermissions: Int? = nil

        if fm.fileExists(atPath: targetURL.path) {
            if let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
               let posix = attrs[.posixPermissions] as? NSNumber {
                originalPermissions = posix.intValue
            }
            let existingData = try Data(contentsOf: targetURL)
            if !existingData.isEmpty {
                guard let parsed = try? JSONSerialization.jsonObject(with: existingData),
                      let object = parsed as? [String: Any] else {
                    throw MCPClientInstallerError.invalidJSONFile(fileURL.path)
                }
                root = object
            }

            // Create a one-time backup next to the resolved file without overwriting an earlier backup.
            let backupURL = targetDir.appendingPathComponent(targetURL.lastPathComponent + ".commitplus-backup")
            if !fm.fileExists(atPath: backupURL.path) {
                try existingData.write(to: backupURL, options: .atomic)
                if let originalPermissions {
                    try? fm.setAttributes([.posixPermissions: originalPermissions], ofItemAtPath: backupURL.path)
                }
            }
        }

        try Self.mutateDictionary(
            in: &root,
            keyPath: containerKeyPath[...],
            filePath: fileURL.path,
            mutate: mutateServers
        )

        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        var encoded = try JSONSerialization.data(
            withJSONObject: root,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        encoded.append(0x0A)

        // Write atomically to the resolved target so any symlink at `fileURL` stays intact.
        let tempURL = targetDir.appendingPathComponent(".\(targetURL.lastPathComponent).commitplus-tmp-\(UUID().uuidString)")
        try encoded.write(to: tempURL, options: .atomic)
        let permissionsToApply = originalPermissions ?? 0o600
        try? fm.setAttributes([.posixPermissions: permissionsToApply], ofItemAtPath: tempURL.path)
        do {
            _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL, backupItemName: nil, options: [])
        } catch {
            try? fm.removeItem(at: tempURL)
            throw error
        }
        try? fm.setAttributes([.posixPermissions: permissionsToApply], ofItemAtPath: targetURL.path)
    }

    private static func mutateDictionary(
        in object: inout [String: Any],
        keyPath: ArraySlice<String>,
        filePath: String,
        mutate: (inout [String: Any]) -> Void
    ) throws {
        guard let key = keyPath.first else {
            mutate(&object)
            return
        }
        var child: [String: Any] = [:]
        if let existing = object[key] {
            guard let dictionary = existing as? [String: Any] else {
                throw MCPClientInstallerError.invalidJSONFile(filePath)
            }
            child = dictionary
        }
        try mutateDictionary(in: &child, keyPath: keyPath.dropFirst(), filePath: filePath, mutate: mutate)
        object[key] = child
    }

    private func resolveTargetPreservingSymlink(_ fileURL: URL) -> URL {
        let fm = FileManager.default
        if let destination = try? fm.destinationOfSymbolicLink(atPath: fileURL.path) {
            if destination.hasPrefix("/") {
                return URL(fileURLWithPath: destination).standardizedFileURL
            }
            return fileURL.deletingLastPathComponent().appendingPathComponent(destination).standardizedFileURL
        }
        return fileURL.standardizedFileURL
    }

    // MARK: - Client & Executable Discovery

    private func appExists(_ bundleName: String) -> Bool {
        let fm = FileManager.default
        return applicationsDirectories.contains { dir in
            fm.fileExists(atPath: dir.appendingPathComponent(bundleName).path)
        }
    }

    private func findVSCodeExecutable() -> URL? {
        if let onPath = findExecutable(named: "code") {
            return onPath
        }
        let fm = FileManager.default
        for appsDir in applicationsDirectories {
            let bundled = appsDir
                .appendingPathComponent("Visual Studio Code.app/Contents/Resources/app/bin/code")
            if fm.isExecutableFile(atPath: bundled.path) {
                return bundled
            }
        }
        return nil
    }

    private func findOpenCodeExecutable() -> URL? {
        findExecutable(named: "opencode2") ?? findExecutable(named: "opencode")
    }

    func findExecutable(named name: String) -> URL? {
        let fm = FileManager.default
        for dir in searchDirectories() {
            let candidate = dir.appendingPathComponent(name)
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private func searchDirectories() -> [URL] {
        var directories = extraSearchDirectories
        if includeSystemPathAndLoginShell {
            let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
            for segment in envPath.split(separator: ":") where !segment.isEmpty {
                directories.append(URL(fileURLWithPath: String(segment), isDirectory: true))
            }
            directories.append(contentsOf: loginShellPathDirectories())
        }
        var seen = Set<String>()
        return directories.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    private func loginShellPathDirectories() -> [URL] {
        if let cached = cacheLock.withLock({ cachedLoginShellPathDirectories }) {
            return cached
        }
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-lc", "printf %s \"$PATH\""]
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = FileHandle.nullDevice

        var parsed: [URL] = []
        if (try? process.run()) != nil {
            let deadline = Date().addingTimeInterval(3)
            while process.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if process.isRunning {
                process.terminate()
            } else if process.terminationStatus == 0 {
                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let raw = String(decoding: data, as: UTF8.self)
                parsed = raw.split(separator: ":").filter { !$0.isEmpty }.map {
                    URL(fileURLWithPath: String($0), isDirectory: true)
                }
            }
        }
        cacheLock.withLock { cachedLoginShellPathDirectories = parsed }
        return parsed
    }
}
