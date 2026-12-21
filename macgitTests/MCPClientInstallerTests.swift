// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class MCPClientInstallerTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var fakeBin: URL!
    private var fakeApps: URL!
    private var fakeHelper: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let fm = FileManager.default
        tempRoot = fm.temporaryDirectory.appendingPathComponent("macgit-mcp-installer-\(UUID().uuidString)", isDirectory: true)
        fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        fakeBin = fakeHome.appendingPathComponent(".local/bin", isDirectory: true)
        fakeApps = tempRoot.appendingPathComponent("Applications", isDirectory: true)
        let helperDir = fakeApps.appendingPathComponent("Commit+.app/Contents/Helpers", isDirectory: true)
        fakeHelper = helperDir.appendingPathComponent("commit")

        try fm.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        try fm.createDirectory(at: helperDir, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: fakeHelper)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeHelper.path)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private final class FakeCommandRunner: MCPClientCommandRunning, @unchecked Sendable {
        struct Invocation: Equatable {
            let executable: String
            let arguments: [String]
        }

        private let lock = NSLock()
        var invocations: [Invocation] = []
        var handler: (@Sendable (URL, [String]) throws -> MCPCommandResult)?

        func run(executableURL: URL, arguments: [String], timeout: Duration) async throws -> MCPCommandResult {
            lock.withLock {
                invocations.append(Invocation(executable: executableURL.lastPathComponent, arguments: arguments))
            }
            if let handler {
                return try handler(executableURL, arguments)
            }
            return MCPCommandResult(exitCode: 0, standardOutput: "", standardError: "")
        }
    }

    private func makeFakeExecutable(_ name: String) throws -> URL {
        let url = fakeBin.appendingPathComponent(name)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func makeInstaller(
        helperURL: URL? = nil,
        runner: FakeCommandRunner = FakeCommandRunner()
    ) -> MCPClientInstaller {
        MCPClientInstaller(
            homeDirectory: fakeHome,
            helperURL: helperURL ?? fakeHelper,
            applicationsDirectories: [fakeApps],
            commandRunner: runner,
            extraSearchDirectories: [fakeBin],
            includeSystemPathAndLoginShell: false
        )
    }

    // MARK: - Detection

    func testProcessRunnerReportsImmediateExitAndTimeout() async throws {
        let runner = ProcessMCPClientCommandRunner()
        for _ in 0..<50 {
            let result = try await runner.run(
                executableURL: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], timeout: .seconds(10)
            )
            XCTAssertEqual(result.exitCode, 0)
        }
        do {
            _ = try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], timeout: .seconds(1)
            )
            XCTFail("Expected a timeout")
        } catch {
            XCTAssertEqual(error as? MCPClientInstallerError, .commandTimedOut("sleep"))
        }
    }

    func testAllClientsReportNotFoundWhenAbsentAndStillProvideManualSetup() {
        let installer = makeInstaller()
        let states = installer.detectAll()
        XCTAssertEqual(states.count, MCPClientKind.allCases.count)
        for state in states {
            XCTAssertEqual(state.status, .notFound, "Expected notFound for \(state.kind)")
            XCTAssertTrue(state.manualSetup.configuration.contains(fakeHelper.path), "Manual snippet should use helper path for \(state.kind)")
        }
    }

    func testDetectInstalledAndOutdatedAcrossCLIAndJSONClients() throws {
        _ = try makeFakeExecutable("claude")
        _ = try makeFakeExecutable("codex")
        _ = try makeFakeExecutable("code")

        // Claude Code: installed with exact helper path + unrelated secret server (must never leak)
        let claudeJSON = """
        {
          "mcpServers": {
            "other-secret": { "command": "/bin/other", "env": { "API_KEY": "super-secret-token" } },
            "commit-plus": { "command": "\(fakeHelper.path)", "args": ["mcp"] }
          }
        }
        """
        try Data(claudeJSON.utf8).write(to: fakeHome.appendingPathComponent(".claude.json"))

        // Codex: outdated path in config.toml
        let codexDir = fakeHome.appendingPathComponent(".codex", isDirectory: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        let codexTOML = """
        [mcp_servers.other]
        command = "/usr/bin/other"

        [mcp_servers.commit-plus]
        command = "/Old/Commit+.app/Contents/Helpers/commit"
        args = ["mcp"]
        """
        try Data(codexTOML.utf8).write(to: codexDir.appendingPathComponent("config.toml"))

        // VS Code: installed in User/mcp.json
        let vsCodeDir = fakeHome.appendingPathComponent("Library/Application Support/Code/User", isDirectory: true)
        try FileManager.default.createDirectory(at: vsCodeDir, withIntermediateDirectories: true)
        let vsCodeJSON = """
        {
          "servers": {
            "commit-plus": { "type": "stdio", "command": "\(fakeHelper.path)", "args": ["mcp"], "cwd": "${workspaceFolder}" }
          }
        }
        """
        try Data(vsCodeJSON.utf8).write(to: vsCodeDir.appendingPathComponent("mcp.json"))

        let installer = makeInstaller()
        XCTAssertEqual(installer.detect(.claudeCode).status, .installed)
        XCTAssertEqual(installer.detect(.codex).status, .outdated(registeredPath: "/Old/Commit+.app/Contents/Helpers/commit"))
        XCTAssertEqual(installer.detect(.vsCode).status, .installed)
    }

    // MARK: - Safe JSON Merge (Cursor, Gemini CLI, Antigravity)

    func testCursorJSONMergePreservesOtherServersPermissionsSymlinkAndCreatesOneTimeBackup() async throws {
        let fm = FileManager.default
        let cursorDir = fakeHome.appendingPathComponent(".cursor", isDirectory: true)
        try fm.createDirectory(at: cursorDir, withIntermediateDirectories: true)

        let dotfilesDir = tempRoot.appendingPathComponent("dotfiles", isDirectory: true)
        try fm.createDirectory(at: dotfilesDir, withIntermediateDirectories: true)
        let realTarget = dotfilesDir.appendingPathComponent("cursor-mcp.json")
        let initialContent = """
        {
          "mcpServers": {
            "existing-server": {
              "command": "/usr/local/bin/other",
              "args": ["--flag"]
            }
          },
          "customSetting": true
        }
        """
        try Data(initialContent.utf8).write(to: realTarget)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: realTarget.path)
        let symlinkURL = cursorDir.appendingPathComponent("mcp.json")
        try fm.createSymbolicLink(at: symlinkURL, withDestinationURL: realTarget)

        let installer = makeInstaller()
        XCTAssertEqual(installer.detect(.cursor).status, .notInstalled)

        try await installer.install(.cursor)
        XCTAssertEqual(installer.detect(.cursor).status, .installed)

        // Symlink must stay a symlink pointing to realTarget.
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: symlinkURL.path), realTarget.path)

        // Permissions preserved.
        let perms = (try fm.attributesOfItem(atPath: realTarget.path)[.posixPermissions] as? NSNumber)?.intValue
        XCTAssertEqual(perms, 0o600)

        // One-time backup preserves original content.
        let backupURL = dotfilesDir.appendingPathComponent("cursor-mcp.json.commitplus-backup")
        XCTAssertEqual(try String(contentsOf: backupURL, encoding: .utf8), initialContent)

        // Existing servers and other top-level keys preserved.
        let mergedObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: realTarget)) as? [String: Any])
        XCTAssertEqual(mergedObj["customSetting"] as? Bool, true)
        let servers = try XCTUnwrap(mergedObj["mcpServers"] as? [String: Any])
        XCTAssertNotNil(servers["existing-server"])
        let commitEntry = try XCTUnwrap(servers["commit-plus"] as? [String: Any])
        XCTAssertEqual(commitEntry["command"] as? String, fakeHelper.path)
        XCTAssertEqual(commitEntry["args"] as? [String], ["mcp"])

        // Remove deletes only commit-plus and keeps existing-server and original backup.
        try await installer.remove(.cursor)
        XCTAssertEqual(installer.detect(.cursor).status, .notInstalled)
        let afterRemove = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: realTarget)) as? [String: Any])
        let serversAfter = try XCTUnwrap(afterRemove["mcpServers"] as? [String: Any])
        XCTAssertNil(serversAfter["commit-plus"])
        XCTAssertNotNil(serversAfter["existing-server"])
        XCTAssertEqual(try String(contentsOf: backupURL, encoding: .utf8), initialContent)
    }

    func testInvalidJSONFileIsLeftUntouchedAndReportsError() async throws {
        let geminiDir = fakeHome.appendingPathComponent(".gemini", isDirectory: true)
        try FileManager.default.createDirectory(at: geminiDir, withIntermediateDirectories: true)
        let settingsURL = geminiDir.appendingPathComponent("settings.json")
        let invalidJSON = "{ // jsonc comment not valid json\n \"mcpServers\": { }\n}"
        try Data(invalidJSON.utf8).write(to: settingsURL)

        let installer = makeInstaller()
        do {
            try await installer.install(.geminiCLI)
            XCTFail("Expected invalidJSONFile error")
        } catch let error as MCPClientInstallerError {
            XCTAssertEqual(error, .invalidJSONFile(settingsURL.path))
        }
        // File must be completely unchanged and no backup created.
        XCTAssertEqual(try String(contentsOf: settingsURL, encoding: .utf8), invalidJSON)
        XCTAssertFalse(FileManager.default.fileExists(atPath: settingsURL.path + ".commitplus-backup"))
    }

    func testAntigravityJSONMergeWorksAndDoesNotFalselyDetectGeminiCLI() async throws {
        let configDir = fakeHome.appendingPathComponent(".gemini/config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)

        let installer = makeInstaller()
        XCTAssertEqual(installer.detect(.antigravity).status, .notInstalled)
        XCTAssertEqual(installer.detect(.geminiCLI).status, .notFound)

        try await installer.install(.antigravity)
        XCTAssertEqual(installer.detect(.antigravity).status, .installed)
        XCTAssertEqual(installer.detect(.geminiCLI).status, .notFound)
    }

    func testOpenCodeUsesItsCommandAndRemovesOnlyItsOwnEntry() async throws {
        _ = try makeFakeExecutable("opencode")
        _ = try makeFakeExecutable("opencode2")
        let runner = FakeCommandRunner()
        let installer = makeInstaller(runner: runner)
        XCTAssertEqual(installer.detect(.openCode).status, .notInstalled)
        try await installer.install(.openCode)
        XCTAssertEqual(runner.invocations, [.init(
            executable: "opencode2",
            arguments: ["mcp", "add", "--global", "commit-plus", "--", fakeHelper.path, "mcp"]
        )])

        let folder = fakeHome.appendingPathComponent(".config/opencode", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fileURL = folder.appendingPathComponent("opencode.json")
        // The layouts of OpenCode 2 and OpenCode 1.
        for (prefix, suffix) in [("{\"mcp\":{\"servers\":", "}}"), ("{\"mcp\":", "}")] {
            let servers = """
            {"other":{"type":"local","command":["x"]},"commit-plus":{"type":"local","command":["\(fakeHelper.path)","mcp"]}}
            """
            try Data((prefix + servers + suffix).utf8).write(to: fileURL)
            XCTAssertEqual(installer.detect(.openCode).status, .installed)
            try await installer.remove(.openCode)
            XCTAssertEqual(installer.detect(.openCode).status, .notInstalled)
            XCTAssertTrue(try String(contentsOf: fileURL, encoding: .utf8).contains("other"))
        }
    }

    func testManualConfigurationIsValidJSONForEveryJSONClient() throws {
        let installer = makeInstaller()
        for kind in MCPClientKind.allCases where kind != .codex {
            let data = Data(installer.manualSetup(for: kind).configuration.utf8)
            XCTAssertNotNil(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(kind)")
        }
    }

    // MARK: - CLI Clients (Fake Runner)

    func testCLIInstallUpdateRemoveInvokeExactArguments() async throws {
        _ = try makeFakeExecutable("claude")
        _ = try makeFakeExecutable("codex")
        _ = try makeFakeExecutable("copilot")
        _ = try makeFakeExecutable("code")

        let runner = FakeCommandRunner()
        let installer = makeInstaller(runner: runner)

        try await installer.install(.claudeCode)
        try await installer.update(.claudeCode)
        try await installer.remove(.claudeCode)

        try await installer.install(.codex)
        try await installer.update(.codex)
        try await installer.remove(.codex)

        try await installer.install(.githubCopilotCLI)
        try await installer.remove(.githubCopilotCLI)

        try await installer.install(.vsCode)

        XCTAssertEqual(runner.invocations[0], .init(
            executable: "claude",
            arguments: ["mcp", "add", "--scope", "user", "commit-plus", "--", fakeHelper.path, "mcp"]
        ))
        XCTAssertEqual(runner.invocations[1], .init(
            executable: "claude",
            arguments: ["mcp", "remove", "--scope", "user", "commit-plus"]
        ))
        XCTAssertEqual(runner.invocations[2], .init(
            executable: "claude",
            arguments: ["mcp", "add", "--scope", "user", "commit-plus", "--", fakeHelper.path, "mcp"]
        ))
        XCTAssertEqual(runner.invocations[3], .init(
            executable: "claude",
            arguments: ["mcp", "remove", "--scope", "user", "commit-plus"]
        ))

        XCTAssertEqual(runner.invocations[4], .init(
            executable: "codex",
            arguments: ["mcp", "add", "commit-plus", "--", fakeHelper.path, "mcp"]
        ))
        XCTAssertEqual(runner.invocations[5], .init(
            executable: "codex",
            arguments: ["mcp", "remove", "commit-plus"]
        ))
        XCTAssertEqual(runner.invocations[6], .init(
            executable: "codex",
            arguments: ["mcp", "add", "commit-plus", "--", fakeHelper.path, "mcp"]
        ))
        XCTAssertEqual(runner.invocations[7], .init(
            executable: "codex",
            arguments: ["mcp", "remove", "commit-plus"]
        ))

        XCTAssertEqual(runner.invocations[8], .init(
            executable: "copilot",
            arguments: ["mcp", "add", "commit-plus", "--", fakeHelper.path, "mcp"]
        ))
        XCTAssertEqual(runner.invocations[9], .init(
            executable: "copilot",
            arguments: ["mcp", "remove", "commit-plus"]
        ))

        let vsCodeCall = runner.invocations[10]
        XCTAssertEqual(vsCodeCall.executable, "code")
        XCTAssertEqual(vsCodeCall.arguments.first, "--add-mcp")
        let payloadJSON = try XCTUnwrap(vsCodeCall.arguments.last)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payloadJSON.utf8)) as? [String: Any])
        XCTAssertEqual(payload["name"] as? String, "commit-plus")
        XCTAssertEqual(payload["command"] as? String, fakeHelper.path)
        XCTAssertEqual(payload["args"] as? [String], ["mcp"])
        XCTAssertEqual(payload["cwd"] as? String, "${workspaceFolder}")

        // VS Code remove explains how to remove in VS Code.
        do {
            try await installer.remove(.vsCode)
            XCTFail("Expected manualRemovalRequired for VS Code")
        } catch let error as MCPClientInstallerError {
            if case .manualRemovalRequired(let message) = error {
                XCTAssertTrue(message.contains("Visual Studio Code"))
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testAppTranslocationPathIsRefused() async throws {
        let translocatedHelper = URL(fileURLWithPath: "/private/var/folders/xx/d/AppTranslocation/ABC/d/Commit+.app/Contents/Helpers/commit")
        let installer = makeInstaller(helperURL: translocatedHelper)
        do {
            try await installer.install(.cursor)
            XCTFail("Expected appTranslocated error")
        } catch let error as MCPClientInstallerError {
            XCTAssertEqual(error, .appTranslocated)
        }
    }
}
