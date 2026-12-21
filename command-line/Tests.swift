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

@main
struct CommandLineTests {
    @MainActor static func main() async throws {
        RepositoryActionAudit.isDisabledForProcess = true
        var checks = 0
        func check(_ condition: Bool, _ label: String) {
            precondition(condition, label)
            checks += 1
        }
        func rejects(_ body: () throws -> Void) {
            do { try body(); preconditionFailure("Expected rejection") } catch { checks += 1 }
        }
        let manager = FileManager.default
        let temporary = manager.temporaryDirectory.appendingPathComponent("commit-cli-tests-\(UUID().uuidString)")
        try manager.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: temporary) }
        let unusual = temporary.appendingPathComponent("repo tiếng Việt #&?% + \n")
        try manager.createDirectory(at: unusual, withIntermediateDirectories: true)
        let url = RepositoryOpenRequest.url(for: unusual)
        check(try RepositoryOpenRequest.repositoryURL(from: url).path == unusual.path, "URL round trip")
        check(try RepositoryOpenRequest.directory(arguments: [], currentDirectory: unusual.path).path == unusual.path, "No args")
        check(try RepositoryOpenRequest.directory(arguments: ["."], currentDirectory: unusual.path).path == unusual.path, "Dot")
        check(try RepositoryOpenRequest.directory(arguments: ["--", "-repo"], currentDirectory: temporary.path).lastPathComponent == "-repo", "Literal dash")
        rejects { _ = try RepositoryOpenRequest.directory(arguments: ["a", "b"], currentDirectory: temporary.path) }
        rejects { _ = try RepositoryOpenRequest.directory(arguments: ["--unknown"], currentDirectory: temporary.path) }
        for raw in ["macgit://open-repository?path=relative", "macgit://open-repository?path=/a&path=/b", "macgit://open-repository?path=/a&extra=x", "macgit://open-repository?path=%00", "macgit://open-repository/other?path=/a", "macgit://session?path=/a"] {
            rejects { _ = try RepositoryOpenRequest.repositoryURL(from: URL(string: raw)!) }
        }
        func git(_ arguments: [String]) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            precondition(process.terminationStatus == 0, "Git fixture failed")
        }
        try git(["init", unusual.path])
        let defaultsName = "commit-cli-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        defer { defaults.removePersistentDomain(forName: defaultsName) }
        let runtime = GitRuntimeManager(configuration: GitRuntimeConfiguration(
            applicationSupportDirectory: temporary,
            candidateSystemGitURLs: [URL(fileURLWithPath: "/usr/bin/git")],
            manifest: .current, preferenceDefaults: defaults, preferenceKey: "runtime"
        ))
        let resolver = RepositoryPathResolver()
        let root = try await resolver.root(at: unusual, runtime: runtime)
        check(root.path == unusual.resolvingSymlinksInPath().path, "Unborn repo with literal newline")
        let child = unusual.appendingPathComponent("a/b")
        try manager.createDirectory(at: child, withIntermediateDirectories: true)
        check(try await resolver.root(at: child, runtime: runtime) == root, "Subdirectory root")
        setenv("GIT_DIR", "/nonexistent/override", 1)
        setenv("GIT_WORK_TREE", "/nonexistent/worktree", 1)
        check(try await resolver.root(at: child, runtime: runtime) == root, "Ignore inherited Git overrides")
        unsetenv("GIT_DIR")
        unsetenv("GIT_WORK_TREE")
        let link = temporary.appendingPathComponent("linked")
        try manager.createSymbolicLink(at: link, withDestinationURL: child)
        check(try await resolver.root(at: link, runtime: runtime) == root, "Symlink root")
        try git(["-C", unusual.path, "-c", "user.name=Test", "-c", "user.email=test@example.com", "commit", "--allow-empty", "-m", "fixture"])
        let worktree = temporary.appendingPathComponent("worktree")
        try git(["-C", unusual.path, "worktree", "add", "-b", "fixture", worktree.path])
        check(try await resolver.root(at: worktree, runtime: runtime).path == worktree.resolvingSymlinksInPath().path, "Linked worktree")
        let bare = temporary.appendingPathComponent("bare")
        try git(["init", "--bare", bare.path])
        for invalid in [temporary, temporary.appendingPathComponent("missing"), bare] {
            do { _ = try await resolver.root(at: invalid, runtime: runtime); preconditionFailure("Expected invalid repo") }
            catch { checks += 1 }
        }
        let helper = temporary.appendingPathComponent("helper")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helper)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let installer = CommandLineInstaller(directory: temporary.appendingPathComponent("bin"), executable: helper)
        // Keep the fixture independent of commands installed on the host.
        setenv("PATH", "/usr/bin:/bin", 1)
        try installer.install()
        check(installer.isInstalled, "Installed symlink")
        check(installer.installedCommand == installer.destination, "Installed command path")
        try installer.install()
        check(installer.isInstalled, "Idempotent installation")
        let previousAppHelper = temporary
            .appendingPathComponent("Previous/Commit+.app/Contents/Helpers/commit")
        try manager.createDirectory(
            at: previousAppHelper.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: previousAppHelper)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: previousAppHelper.path)
        try manager.removeItem(at: installer.destination)
        try manager.createSymbolicLink(at: installer.destination, withDestinationURL: previousAppHelper)
        check(installer.isInstalled, "Recognize CLI from a previous Commit+ app location")
        check(installer.conflict == nil, "Previous Commit+ CLI is not a conflict")
        try manager.removeItem(at: installer.destination)
        try Data("existing command".utf8).write(to: installer.destination)
        rejects { try installer.install() }
        check(try String(contentsOf: installer.destination, encoding: .utf8) == "existing command", "Preserve existing file")
        try manager.removeItem(at: installer.destination)
        try manager.createSymbolicLink(atPath: installer.destination.path, withDestinationPath: "/missing/helper")
        rejects { try installer.install() }
        check(try manager.destinationOfSymbolicLink(atPath: installer.destination.path) == "/missing/helper", "Preserve dangling symlink")
        let shellHome = temporary.appendingPathComponent("shell-home")
        try manager.createDirectory(at: shellHome, withIntermediateDirectories: true)
        let zsh = CommandLineShellConfiguration(home: shellHome, shell: "/bin/zsh", zshDirectory: nil)
        let zshFile = shellHome.appendingPathComponent(".zshrc")
        let original = "# export PATH=\"$HOME/.local/bin:$PATH\"\nalias example='echo existing'\n"
        try Data(original.utf8).write(to: zshFile)
        check(!zsh.isConfigured, "Commented PATH is not configured")
        try zsh.configure()
        check(zsh.isConfigured, "Zsh PATH configured")
        let configured = try String(contentsOf: zshFile, encoding: .utf8)
        check(configured.hasPrefix(original), "Preserve shell configuration")
        try zsh.configure()
        check(try String(contentsOf: zshFile, encoding: .utf8) == configured, "PATH installation is idempotent")
        let backups = try manager.contentsOfDirectory(at: shellHome, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.contains("commitplus-backup") }
        check(backups.count == 1, "One backup only")
        check(try String(contentsOf: backups[0], encoding: .utf8) == original, "Backup preserves original")
        let customZsh = CommandLineShellConfiguration(home: shellHome, shell: "/bin/zsh", zshDirectory: shellHome.appendingPathComponent("custom"))
        try customZsh.configure()
        check(customZsh.isConfigured, "Custom ZDOTDIR")
        let profile = shellHome.appendingPathComponent(".profile")
        try Data("# existing profile\n".utf8).write(to: profile)
        let bash = CommandLineShellConfiguration(home: shellHome, shell: "/bin/bash", zshDirectory: nil)
        try bash.configure()
        check(bash.isConfigured && bash.files.contains(profile), "Bash uses existing login profile and bashrc")
        check(!manager.fileExists(atPath: shellHome.appendingPathComponent(".bash_profile").path), "Do not shadow existing profile")
        let fish = CommandLineShellConfiguration(home: shellHome, shell: "/opt/homebrew/bin/fish", zshDirectory: nil)
        try fish.configure()
        check(fish.isConfigured, "Fish PATH configured")
        let unsupported = CommandLineShellConfiguration(home: shellHome, shell: "/bin/csh", zshDirectory: nil)
        rejects { try unsupported.configure() }
        let linkedHome = temporary.appendingPathComponent("linked-shell")
        try manager.createDirectory(at: linkedHome, withIntermediateDirectories: true)
        let linkedConfig = linkedHome.appendingPathComponent(".zshrc")
        let actualConfig = linkedHome.appendingPathComponent("dotfiles-zshrc")
        try Data(original.utf8).write(to: actualConfig)
        try manager.createSymbolicLink(at: linkedConfig, withDestinationURL: actualConfig)
        try CommandLineShellConfiguration(home: linkedHome, shell: "/bin/zsh", zshDirectory: nil).configure()
        check(try manager.destinationOfSymbolicLink(atPath: linkedConfig.path) == actualConfig.path, "Keep shell config symlink")
        check(try String(contentsOf: actualConfig, encoding: .utf8).hasPrefix(original), "Keep linked config contents")

        let reminderDefaultsName = "commit-reminder-tests-\(UUID().uuidString)"
        let reminderDefaults = UserDefaults(suiteName: reminderDefaultsName)!
        defer { reminderDefaults.removePersistentDomain(forName: reminderDefaultsName) }
        let firstLaunch = CommandLineReminderPolicy(defaults: reminderDefaults)
        check(firstLaunch.claimPresentation(isReady: false), "Show for uninstalled CLI")
        check(!firstLaunch.claimPresentation(isReady: false), "Close does not repeat within launch")
        let nextLaunch = CommandLineReminderPolicy(defaults: reminderDefaults)
        let afterCooldown = Date().addingTimeInterval(TimeInterval(CommandLineReminderPolicy.daysBetweenReminders) * 86_400)
        check(nextLaunch.claimPresentation(isReady: false, now: afterCooldown), "Close reminds after cooldown on next launch")
        check(!CommandLineReminderPolicy(defaults: reminderDefaults).claimPresentation(isReady: true, now: afterCooldown), "Skip installed CLI and PATH")
        nextLaunch.dontRemind()
        check(!CommandLineReminderPolicy(defaults: reminderDefaults).claimPresentation(isReady: false, now: afterCooldown), "Don't remind persists across launches")
        let setup = CommandLineSetupModel(
            installer: CommandLineInstaller(directory: shellHome.appendingPathComponent(".local/bin"), executable: helper),
            shellConfiguration: zsh
        )
        setup.install()
        check(setup.isReady && setup.errorMessage == nil, "One button completes CLI and PATH installation")

        // MARK: - Subcommand routing and background URL

        check(CommitCLICommand.usageText.contains("commit mcp"), "Help text lists mcp subcommand")
        check(try CommitCLICommand.parse(arguments: ["--help"], currentDirectory: temporary.path) == .help, "Help flag")
        check(try CommitCLICommand.parse(arguments: ["mcp", "--help"], currentDirectory: temporary.path) == .help, "MCP help flag")
        check(try CommitCLICommand.parse(arguments: ["mcp"], currentDirectory: unusual.path) == .mcp(explicitDirectory: nil, workingDirectory: unusual.standardizedFileURL), "MCP default cwd")
        check(try CommitCLICommand.parse(arguments: ["mcp", "a/b"], currentDirectory: unusual.path) == .mcp(explicitDirectory: child.standardizedFileURL, workingDirectory: unusual.standardizedFileURL), "MCP explicit folder")
        check(try CommitCLICommand.parse(arguments: ["."], currentDirectory: unusual.path) == .open(directory: unusual.standardizedFileURL), "Open default")

        let bgURL = RepositoryOpenRequest.url(for: unusual, background: true)
        let parsedBG = try RepositoryOpenRequest.parse(bgURL)
        check(parsedBG.repositoryURL.path == unusual.path && parsedBG.background == true, "Background URL round trip")
        let parsedFG = try RepositoryOpenRequest.parse(RepositoryOpenRequest.url(for: unusual))
        check(parsedFG.repositoryURL.path == unusual.path && parsedFG.background == false, "Foreground URL round trip")
        rejects { _ = try RepositoryOpenRequest.parse(URL(string: "macgit://open-repository?path=/a&background=yes")!) }

        // MARK: - Session identity & redaction

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!
        let fixedDate = utcCal.date(from: DateComponents(year: 2026, month: 6, day: 1, hour: 14, minute: 5))!
        let claudeSession = AgentSessionIdentity.make(clientName: "claude-code", date: fixedDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        check(claudeSession.displayName == "Claude Code" && claudeSession.label == "Claude Code session 14:05", "Claude Code session label")
        let codexSession = AgentSessionIdentity.make(clientName: "codex-mcp-client", date: fixedDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        check(codexSession.displayName == "Codex" && codexSession.label == "Codex session 14:05", "Codex session label")
        let customSession = AgentSessionIdentity.make(clientName: "my-agent", date: fixedDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        check(customSession.displayName == "my-agent" && customSession.label == "my-agent session 14:05", "Custom client session label")
        let longSession = AgentSessionIdentity.make(clientName: String(repeating: "a", count: 60) + "\n\tbad", date: fixedDate, timeZone: TimeZone(secondsFromGMT: 0)!)
        check(longSession.displayName.count == 40 && !longSession.displayName.contains("\n"), "Sanitized max 40 char client name")

        let redacted = AgentOutputRedactor.redact("fatal: unable to access 'https://alice:ghp_secret123@github.com/org/repo.git/' Authorization: Bearer tok_abc")
        check(!redacted.contains("ghp_secret123") && !redacted.contains("tok_abc") && redacted.contains("<redacted>"), "Credential redaction")
        let noUserInfo = "https://github.com/org/repo.git user@example.com"
        check(RepositoryActionAudit.redactedOutput(noUserInfo) == noUserInfo, "URL without userinfo and plain email preserved")
        let multiURL = RepositoryActionAudit.redactedOutput("a=https://u1:p1@host1/x b=ssh+git://u2@host2/y")
        check(multiURL == "a=https://<redacted>@host1/x b=ssh+git://<redacted>@host2/y", "Multiple URLs redacted")
        check(RepositoryActionAudit.redactedOutput("9abc://u:p@h") == "9abc://<redacted>@h", "Digit-prefixed scheme redacted")
        check(RepositoryActionAudit.redactedOutput("x1https://user:tok@host/p") == "x1https://<redacted>@host/p", "Alphanumeric-prefixed scheme redacted")
        check(RepositoryActionAudit.redactedOutput("123://u:p@h") == "123://u:p@h", "Digit-only non-scheme left unchanged")
        let oneMB = String(repeating: "A", count: 1_048_576)
        let redactStart = Date()
        let redactedOneMB = AgentOutputRedactor.redact(oneMB)
        let redactElapsed = Date().timeIntervalSince(redactStart)
        check(redactedOneMB.count == oneMB.count && redactElapsed < 2.0, "1 MB single-line redaction completes linearly (\(redactElapsed)s)")

        // MARK: - MCP server, read-only tools, checkpoints, path containment

        let mcpRepo = temporary.appendingPathComponent("mcp-repo", isDirectory: true)
        try manager.createDirectory(at: mcpRepo, withIntermediateDirectories: true)
        try git(["init", "-b", "main", mcpRepo.path])
        try git(["-C", mcpRepo.path, "config", "user.name", "MCP Test"])
        try git(["-C", mcpRepo.path, "config", "user.email", "mcp@example.com"])
        try Data("line 1\n".utf8).write(to: mcpRepo.appendingPathComponent("hello.txt"))
        try git(["-C", mcpRepo.path, "add", "hello.txt"])
        try git(["-C", mcpRepo.path, "commit", "-m", "Initial commit https://user:secret_tok@example.com/repo.git"])

        // Create staged, unstaged, and untracked changes.
        try Data("staged content\n".utf8).write(to: mcpRepo.appendingPathComponent("staged.txt"))
        try git(["-C", mcpRepo.path, "add", "staged.txt"])
        try Data("line 1\nline 2\n".utf8).write(to: mcpRepo.appendingPathComponent("hello.txt"))
        try Data("untracked\n".utf8).write(to: mcpRepo.appendingPathComponent("new.txt"))

        // Create symlink escaping worktree to verify symlink containment.
        let outsideFile = temporary.appendingPathComponent("outside.txt")
        try Data("outside\n".utf8).write(to: outsideFile)
        try manager.createSymbolicLink(at: mcpRepo.appendingPathComponent("escape-link"), withDestinationURL: outsideFile)

        final class RecordingAppChannel: AgentAppChannel, @unchecked Sendable {
            private let lock = NSLock()
            var mutationRequests: [AgentRequest] = []
            var checkpointNotifications: [AgentRequest] = []
            var nextResponse: AgentResponse = .success(text: "ok", structured: ["ok": .bool(true)])

            func sendMutation(_ request: AgentRequest) async throws -> AgentResponse {
                lock.withLock {
                    mutationRequests.append(request)
                    return nextResponse
                }
            }

            func notifyCheckpointsChanged(_ request: AgentRequest) async {
                lock.withLock {
                    checkpointNotifications.append(request)
                }
            }
        }

        let mcpDefaultsName = "commit-mcp-tests-\(UUID().uuidString)"
        let mcpDefaults = UserDefaults(suiteName: mcpDefaultsName)!
        defer { mcpDefaults.removePersistentDomain(forName: mcpDefaultsName) }
        let mcpChannel = RecordingAppChannel()
        let mcpGitService = GitStatusService(userDefaults: mcpDefaults, runtimeManager: runtime)
        let mcpBackend = LiveMCPToolBackend(
            repositoryURL: mcpRepo,
            gitService: mcpGitService,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )

        final class Box<T>: @unchecked Sendable {
            private let lock = NSLock()
            var value: T
            init(_ value: T) { self.value = value }
            func withLock<R>(_ body: (inout T) -> R) -> R { lock.withLock { body(&value) } }
        }

        let serverErrors = Box<[String]>([])
        let server = MCPServer(
            backend: mcpBackend,
            serverVersion: "9.9.9",
            readLine: { nil },
            writeLine: { _ in },
            logError: { msg in serverErrors.withLock { $0.append(msg) } },
            now: { fixedDate },
            timeZone: TimeZone(secondsFromGMT: 0)!
        )

        func sendRPC(_ json: String) async throws -> [String: JSONValue]? {
            guard let responseText = await server.handleRawLine(json) else { return nil }
            check(!responseText.contains("\n"), "JSON-RPC response is single-line")
            let value = try JSONDecoder().decode(JSONValue.self, from: Data(responseText.utf8))
            return value.objectValue
        }

        // 1. Initialize handshake & version negotiation
        let initResp = try await sendRPC(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","clientInfo":{"name":"claude-code"}}}"#)!
        let initResult = initResp["result"]!.objectValue!
        check(initResult["protocolVersion"]?.stringValue == "2025-03-26", "Negotiated requested supported version")
        check(initResult["capabilities"]?.objectValue?["tools"] != nil, "Advertises tools capability")

        let initUnknownResp = try await sendRPC(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"2020-01-01","clientInfo":{"name":"claude-code"}}}"#)!
        check(initUnknownResp["result"]?.objectValue?["protocolVersion"]?.stringValue == MCPServer.latestProtocolVersion, "Falls back to latest version")

        // 2. notifications/initialized produces no response and captures session checkpoint
        let initializedResp = try await sendRPC(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        check(initializedResp == nil, "Notification returns no JSON-RPC response")
        await mcpBackend.waitForSessionCheckpoint()
        let checkpointsAfterInit = try await mcpGitService.listCheckpoints(in: mcpRepo)
        check(checkpointsAfterInit.count == 1, "Session checkpoint captured on initialized")
        check(checkpointsAfterInit[0].trigger == .agent, "Session checkpoint uses agent trigger")
        check(checkpointsAfterInit[0].label == "Before Claude Code session 14:05", "Session checkpoint label")
        check(checkpointsAfterInit[0].sessionLabel == "Claude Code session 14:05", "Session checkpoint trailer")

        // 3. Ping and unknown method
        let pingResp = try await sendRPC(#"{"jsonrpc":"2.0","id":"p1","method":"ping"}"#)!
        check(pingResp["id"]?.stringValue == "p1" && pingResp["result"]?.objectValue != nil, "Ping response")
        let unknownResp = try await sendRPC(#"{"jsonrpc":"2.0","id":3,"method":"does/not/exist"}"#)!
        check(unknownResp["error"]?.objectValue?["code"]?.intValue == -32601, "Unknown method returns -32601")
        let badJSONResp = try await sendRPC("{not valid json")!
        check(badJSONResp["error"]?.objectValue?["code"]?.intValue == -32700, "Bad JSON returns -32700")

        // 4. tools/list
        let listResp = try await sendRPC(#"{"jsonrpc":"2.0","id":4,"method":"tools/list"}"#)!
        let toolNames = Set((listResp["result"]?.objectValue?["tools"]?.arrayValue ?? []).compactMap { $0.objectValue?["name"]?.stringValue })
        check(toolNames == ["status", "diff", "log", "create_checkpoint", "list_checkpoints", "commit", "restore_checkpoint", "undo_last"], "All 8 MCP tools listed")

        // 5. status tool
        let statusResp = try await sendRPC(#"{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)!
        let statusStructured = statusResp["result"]!.objectValue!["structuredContent"]!.objectValue!
        check(statusResp["result"]!.objectValue!["isError"]?.boolValue == false, "status succeeds")
        check(statusStructured["branch"]?.stringValue == "main", "status branch")
        check((statusStructured["staged"]?.arrayValue ?? []).count == 1, "status staged count")
        check((statusStructured["unstaged"]?.arrayValue ?? []).count == 1, "status unstaged count")
        check((statusStructured["untracked"]?.arrayValue ?? []).contains(.string("new.txt")), "status untracked includes new.txt")

        // 6. diff tool (unstaged, staged, path, path escape refused, truncation)
        let unstagedDiffResp = try await sendRPC(#"{"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"diff","arguments":{"path":"hello.txt"}}}"#)!
        let unstagedDiffStructured = unstagedDiffResp["result"]!.objectValue!["structuredContent"]!.objectValue!
        check(unstagedDiffStructured["diff"]?.stringValue?.contains("+line 2") == true, "unstaged diff shows line 2")
        check(unstagedDiffStructured["truncated"]?.boolValue == false, "small diff not truncated")

        let stagedDiffResp = try await sendRPC(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"diff","arguments":{"staged":true}}}"#)!
        check(stagedDiffResp["result"]!.objectValue!["structuredContent"]!.objectValue!["diff"]?.stringValue?.contains("staged content") == true, "staged diff shows staged.txt")

        let escapeResp = try await sendRPC(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"diff","arguments":{"path":"../other/file.txt"}}}"#)!
        check(escapeResp["result"]!.objectValue!["isError"]?.boolValue == true, "parent path escape refused")
        let symlinkEscapeResp = try await sendRPC(#"{"jsonrpc":"2.0","id":9,"method":"tools/call","params":{"name":"diff","arguments":{"path":"escape-link"}}}"#)!
        check(symlinkEscapeResp["result"]!.objectValue!["isError"]?.boolValue == true, "symlink escape refused")

        // Large diff truncation (> 200 KB)
        try Data(repeating: 0x41, count: 250 * 1024).write(to: mcpRepo.appendingPathComponent("hello.txt"))
        let bigDiffResp = try await sendRPC(#"{"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"diff","arguments":{"path":"hello.txt"}}}"#)!
        let bigDiffStructured = bigDiffResp["result"]!.objectValue!["structuredContent"]!.objectValue!
        check(bigDiffStructured["truncated"]?.boolValue == true, "large diff sets truncated=true")
        check((bigDiffStructured["diff"]?.stringValue?.utf8.count ?? 0) <= LiveMCPToolBackend.diffByteLimit, "large diff respects byte limit")

        // 7. log tool + redaction + max limit clamping
        let logResp = try await sendRPC(#"{"jsonrpc":"2.0","id":11,"method":"tools/call","params":{"name":"log","arguments":{"count":500}}}"#)!
        let logStructured = logResp["result"]!.objectValue!["structuredContent"]!.objectValue!
        check(logStructured["limit"]?.intValue == 200, "log clamps count to 200")
        check(logStructured["truncated"]?.boolValue == true, "log marks clamped count truncated")
        let firstCommit = logStructured["commits"]?.arrayValue?.first?.objectValue
        check(firstCommit?["subject"]?.stringValue?.contains("secret_tok") == false, "log redacts URL credentials")
        check(firstCommit?["subject"]?.stringValue?.contains("<redacted>@example.com") == true, "log keeps redacted marker")

        // 8. create_checkpoint & list_checkpoints
        let createCPResp = try await sendRPC(#"{"jsonrpc":"2.0","id":12,"method":"tools/call","params":{"name":"create_checkpoint","arguments":{"label":"Before refactor"}}}"#)!
        let createCPStructured = createCPResp["result"]!.objectValue!["structuredContent"]!.objectValue!
        check(createCPResp["result"]!.objectValue!["isError"]?.boolValue == false, "create_checkpoint succeeds")
        check(createCPStructured["trigger"]?.stringValue == "agent", "create_checkpoint uses agent trigger")
        check(createCPStructured["label"]?.stringValue == "Before refactor", "create_checkpoint preserves label")
        check(createCPStructured["session"]?.stringValue == "Claude Code session 14:05", "create_checkpoint sets session")
        let createdCPID = createCPStructured["id"]!.stringValue!

        let listCPResp = try await sendRPC(#"{"jsonrpc":"2.0","id":13,"method":"tools/call","params":{"name":"list_checkpoints","arguments":{}}}"#)!
        let listedCPs = listCPResp["result"]!.objectValue!["structuredContent"]!.objectValue!["checkpoints"]!.arrayValue!
        check(listedCPs.count == 2, "list_checkpoints returns session + manual agent checkpoints")
        check(listedCPs[0].objectValue?["id"]?.stringValue == createdCPID, "list_checkpoints newest first")
        check(mcpChannel.checkpointNotifications.count == 2, "Best-effort checkpointsChanged sent")

        // 9. Automatic checkpoints disabled via per-repo config skips session checkpoint
        try git(["-C", mcpRepo.path, "config", "--local", "commitplus.checkpoints.automatic", "false"])
        let disabledBackend = LiveMCPToolBackend(
            repositoryURL: mcpRepo,
            gitService: mcpGitService,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )
        await disabledBackend.didInitialize(session: codexSession, context: MCPSessionContext())
        await disabledBackend.waitForSessionCheckpoint()
        let countAfterDisabled = try await mcpGitService.listCheckpoints(in: mcpRepo).count
        check(countAfterDisabled == 2, "No session checkpoint when automatic checkpoints are off for repo")

        // 10. Mutating tools forward to app channel, and restore_checkpoint rejects path escape before sending
        let badRestoreResp = try await sendRPC(#"{"jsonrpc":"2.0","id":14,"method":"tools/call","params":{"name":"restore_checkpoint","arguments":{"checkpoint_id":"abc","paths":["../evil"]}}}"#)!
        check(badRestoreResp["result"]!.objectValue!["isError"]?.boolValue == true, "restore_checkpoint refuses path escape")
        check(mcpChannel.mutationRequests.isEmpty, "Path escape does not even reach app channel")

        let commitResp = try await sendRPC(#"{"jsonrpc":"2.0","id":15,"method":"tools/call","params":{"name":"commit","arguments":{"message":"Test commit","all":true}}}"#)!
        check(commitResp["result"]!.objectValue!["isError"]?.boolValue == false, "commit forwards cleanly")
        check(mcpChannel.mutationRequests.last?.tool == .commit && mcpChannel.mutationRequests.last?.commitAll == true, "commit request payload")

        let undoResp = try await sendRPC(#"{"jsonrpc":"2.0","id":16,"method":"tools/call","params":{"name":"undo_last","arguments":{}}}"#)!
        check(undoResp["result"]!.objectValue!["isError"]?.boolValue == false, "undo_last forwards cleanly")
        check(mcpChannel.mutationRequests.last?.tool == .undoLast, "undo_last request payload")

        // 11. AgentSocketClient fails clearly when app cannot be reached
        let missingSocket = URL(fileURLWithPath: "/tmp/commit-mcp-\(UUID().uuidString.prefix(8)).sock")
        let launchCount = Box(0)
        let failingClient = AgentSocketClient(
            socketURL: missingSocket,
            retryTimeout: 0.4,
            retryInterval: 0.1,
            launchApp: { _ in launchCount.withLock { $0 += 1 } }
        )
        do {
            _ = try await failingClient.sendMutation(AgentRequest(repositoryPath: mcpRepo.path, session: claudeSession, tool: .undoLast))
            preconditionFailure("Expected socket timeout error")
        } catch {
            check(error.localizedDescription.contains("Commit+ is required"), "Unavailable app error explains Commit+ is required: \(error.localizedDescription)")
            check(launchCount.withLock { $0 } == 1, "Attempted background app launch once before retrying")
        }

        // 12. mcpServerEnabled switch (checked on every tool call and before session checkpoint)
        AgentSettings.setMCPServerEnabled(false, in: mcpDefaults)
        let offStatusResp = try await sendRPC(#"{"jsonrpc":"2.0","id":17,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)!
        check(offStatusResp["result"]!.objectValue!["isError"]?.boolValue == true, "status fails when mcpServerEnabled is off")
        let offText = offStatusResp["result"]!.objectValue!["content"]!.arrayValue!.first!.objectValue!["text"]!.stringValue!
        check(offText.contains("Settings → MCP") && offText.contains("MCP server"), "mcpServerEnabled refusal names setting: \(offText)")
        // Session checkpoint skipped when mcpServerEnabled is off (even when automatic checkpoints are enabled)
        let offRepo = temporary.appendingPathComponent("off-repo", isDirectory: true)
        try manager.createDirectory(at: offRepo, withIntermediateDirectories: true)
        try git(["init", "-b", "main", offRepo.path])
        let offBackend = LiveMCPToolBackend(
            repositoryURL: offRepo,
            gitService: mcpGitService,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )
        await offBackend.didInitialize(session: claudeSession, context: MCPSessionContext())
        await offBackend.waitForSessionCheckpoint()
        check((try await mcpGitService.listCheckpoints(in: offRepo)).isEmpty, "No session checkpoint captured when mcpServerEnabled is off")
        AgentSettings.setMCPServerEnabled(true, in: mcpDefaults)

        // 13. Lazy binding: stays up outside a repository, fails tools clearly, retries on next tool call
        let nonRepoDir = temporary.appendingPathComponent("not-a-repo", isDirectory: true)
        try manager.createDirectory(at: nonRepoDir, withIntermediateDirectories: true)
        let unboundBackend = LiveMCPToolBackend(
            explicitDirectory: nil,
            workingDirectory: nonRepoDir,
            gitService: mcpGitService,
            runtime: runtime,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )
        let unboundServer = MCPServer(
            backend: unboundBackend,
            serverVersion: "9.9.9",
            readLine: { nil },
            writeLine: { _ in },
            now: { fixedDate },
            timeZone: TimeZone(secondsFromGMT: 0)!
        )
        let uInit = try JSONDecoder().decode(JSONValue.self, from: Data((await unboundServer.handleRawLine(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","clientInfo":{"name":"cursor"}}}"#)!) .utf8)).objectValue!
        check(uInit["result"] != nil, "Handshake succeeds outside a repository")
        _ = await unboundServer.handleRawLine(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        await unboundBackend.waitForSessionCheckpoint()
        let uStatus = try JSONDecoder().decode(JSONValue.self, from: Data((await unboundServer.handleRawLine(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)!) .utf8)).objectValue!
        check(uStatus["result"]!.objectValue!["isError"]?.boolValue == true, "Tool fails cleanly when no repository is open")
        let uErr = uStatus["result"]!.objectValue!["content"]!.arrayValue!.first!.objectValue!["text"]!.stringValue!
        check(uErr.lowercased().contains("git repository"), "No-repo error asks to open a Git repository: \(uErr)")
        // Now initialize git in nonRepoDir; next tool call retries binding and succeeds!
        try git(["init", "-b", "main", nonRepoDir.path])
        let uStatusRetry = try JSONDecoder().decode(JSONValue.self, from: Data((await unboundServer.handleRawLine(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)!) .utf8)).objectValue!
        check(uStatusRetry["result"]!.objectValue!["isError"]?.boolValue == false, "Next tool call retries binding and succeeds")

        // 14. Lazy binding order: roots/list beats working directory when no explicit folder argument
        let rootRepo = temporary.appendingPathComponent("root-repo", isDirectory: true)
        try manager.createDirectory(at: rootRepo, withIntermediateDirectories: true)
        try git(["init", "-b", "from-roots", rootRepo.path])
        let nonRepoRoot = temporary.appendingPathComponent("root-non-repo", isDirectory: true)
        try manager.createDirectory(at: nonRepoRoot, withIntermediateDirectories: true)

        final class AsyncLineQueue: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String?] = []
            private var waiters: [CheckedContinuation<String?, Never>] = []

            func push(_ line: String?) {
                let waiter: CheckedContinuation<String?, Never>? = lock.withLock {
                    if !waiters.isEmpty {
                        return waiters.removeFirst()
                    }
                    lines.append(line)
                    return nil
                }
                waiter?.resume(returning: line)
            }

            func next() async -> String? {
                await withCheckedContinuation { continuation in
                    let immediate: (Bool, String?) = lock.withLock {
                        if !lines.isEmpty {
                            return (true, lines.removeFirst())
                        }
                        waiters.append(continuation)
                        return (false, nil)
                    }
                    if immediate.0 {
                        continuation.resume(returning: immediate.1)
                    }
                }
            }
        }

        let incoming = AsyncLineQueue()
        let outgoing = AsyncLineQueue()
        let rootsBackend = LiveMCPToolBackend(
            explicitDirectory: nil,
            workingDirectory: mcpRepo, // cwd IS a repo ("main"), but roots/list ("from-roots") must win!
            gitService: mcpGitService,
            runtime: runtime,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )
        let rootsServer = MCPServer(
            backend: rootsBackend,
            serverVersion: "9.9.9",
            readLine: { await incoming.next() },
            writeLine: { line in outgoing.push(line) },
            now: { fixedDate },
            timeZone: TimeZone(secondsFromGMT: 0)!,
            rootsTimeout: .seconds(5)
        )
        let serverTask = Task { await rootsServer.run() }

        // Client advertises `roots` capability.
        incoming.push(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{"roots":{}},"clientInfo":{"name":"cursor"}}}"#)
        let rInitLine = await outgoing.next()!
        check(rInitLine.contains("2025-06-18"), "roots server initialize succeeded")

        incoming.push(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        // Server should send a `roots/list` request to the client.
        let rootsReqLine = await outgoing.next()!
        let rootsReqObj = try JSONDecoder().decode(JSONValue.self, from: Data(rootsReqLine.utf8)).objectValue!
        check(rootsReqObj["method"]?.stringValue == "roots/list", "Server requests roots/list from capable client")
        let rootsReqID = rootsReqObj["id"]!.stringValue!

        // Client replies with a non-repo root first, then `rootRepo` second -> server picks `rootRepo`.
        let rootsReply = #"{"jsonrpc":"2.0","id":"\#(rootsReqID)","result":{"roots":[{"uri":"\#(nonRepoRoot.absoluteString)"},{"uri":"\#(rootRepo.absoluteString)"}]}}"#
        incoming.push(rootsReply)

        // Call status; it must wait for binding and report branch "from-roots" (not cwd's "main").
        incoming.push(#"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"status","arguments":{}}}"#)
        let rStatusLine = await outgoing.next()!
        let rStatusObj = try JSONDecoder().decode(JSONValue.self, from: Data(rStatusLine.utf8)).objectValue!
        check(rStatusObj["result"]!.objectValue!["structuredContent"]!.objectValue!["branch"]?.stringValue == "from-roots", "roots/list takes priority over working directory")
        await rootsBackend.waitForSessionCheckpoint()
        incoming.push(nil) // EOF
        await serverTask.value

        // Explicit argument beats roots/list.
        let explicitBackend = LiveMCPToolBackend(
            explicitDirectory: mcpRepo,
            workingDirectory: rootRepo,
            gitService: mcpGitService,
            runtime: runtime,
            appDefaults: mcpDefaults,
            appChannel: mcpChannel
        )
        let explicitContext = MCPSessionContext(clientSupportsRoots: true, requestRoots: { [rootRepo] })
        let explicitStatus = await explicitBackend.callTool(name: "status", arguments: [:], session: claudeSession, context: explicitContext)
        check(!explicitStatus.isError && explicitStatus.structured["branch"]?.stringValue == "main", "Explicit argument beats roots/list")

        print("Passed \(checks) CLI, resolver, URL, installation, and MCP checks.")
    }
}
