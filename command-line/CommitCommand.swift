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

import AppKit
import Foundation
import MachO

@main
struct CommitCommand {
    @MainActor static func main() async {
        RepositoryActionAudit.isDisabledForProcess = true
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            let command = try CommitCLICommand.parse(
                arguments: arguments,
                currentDirectory: FileManager.default.currentDirectoryPath
            )
            switch command {
            case .help:
                print(CommitCLICommand.usageText)
                return

            case .open(let directory):
                let app = try locateHostApplication()
                let runtime = makeGitRuntime(bundleIdentifier: app.bundleIdentifier)
                let root = try await RepositoryPathResolver().root(at: directory, runtime: runtime)
                let options = NSWorkspace.OpenConfiguration()
                options.activates = true
                _ = try await NSWorkspace.shared.open(
                    [RepositoryOpenRequest.url(for: root)],
                    withApplicationAt: app.applicationURL,
                    configuration: options
                )

            case .mcp(let explicitDirectory, let workingDirectory):
                let app = try locateHostApplication()
                let defaults = UserDefaults(suiteName: app.bundleIdentifier) ?? .standard
                let runtime = makeGitRuntime(bundleIdentifier: app.bundleIdentifier)
                let gitService = GitStatusService(
                    userDefaults: defaults,
                    runtimeManager: runtime
                )
                let channel = AgentSocketClient(
                    socketURL: AgentChannelConstants.socketURL(bundleIdentifier: app.bundleIdentifier),
                    applicationURL: app.applicationURL
                )
                let backend = LiveMCPToolBackend(
                    explicitDirectory: explicitDirectory,
                    workingDirectory: workingDirectory,
                    gitService: gitService,
                    runtime: runtime,
                    appDefaults: defaults,
                    appChannel: channel
                )
                let server = MCPServer(
                    backend: backend,
                    serverVersion: app.version,
                    readLine: MCPServer.makeStandardInputReader(),
                    writeLine: MCPServer.makeStandardOutputWriter()
                )
                await server.run()
            }
        } catch {
            let message = AgentOutputRedactor.redact(error.localizedDescription)
            FileHandle.standardError.write(Data("commit: \(message)\n".utf8))
            exit(1)
        }
    }

    private struct HostApplication {
        let applicationURL: URL
        let bundleIdentifier: String
        let version: String
    }

    private static func locateHostApplication() throws -> HostApplication {
        // Resolve the installed symlink to target this helper's app, including when several builds exist.
        var capacity: UInt32 = 0
        _NSGetExecutablePath(nil, &capacity)
        var buffer = [CChar](repeating: 0, count: Int(capacity))
        guard _NSGetExecutablePath(&buffer, &capacity) == 0 else {
            throw RepositoryOpenError.message("Cannot locate the installed command.")
        }
        let executable = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
        let application = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard application.pathExtension == "app",
              let bundle = Bundle(url: application),
              let identifier = bundle.bundleIdentifier else {
            throw RepositoryOpenError.message("Cannot locate Commit+. Reinstall the command from Settings > General.")
        }
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        return HostApplication(
            applicationURL: application,
            bundleIdentifier: identifier,
            version: version
        )
    }

    private static func makeGitRuntime(bundleIdentifier: String) -> GitRuntimeManager {
        let live = GitRuntimeConfiguration.live()
        let configuration = GitRuntimeConfiguration(
            applicationSupportDirectory: live.applicationSupportDirectory,
            candidateSystemGitURLs: live.candidateSystemGitURLs,
            manifest: live.manifest,
            preferenceDefaults: UserDefaults(suiteName: bundleIdentifier) ?? .standard,
            preferenceKey: live.preferenceKey
        )
        return GitRuntimeManager(configuration: configuration)
    }
}
