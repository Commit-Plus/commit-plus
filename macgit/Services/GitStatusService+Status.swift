//
//  GitStatusService+Status.swift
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

extension GitStatusService {
    func uncommittedChangeCount(in repositoryURL: URL) async -> Int {
        let script = "\"$1\" status --porcelain -uall | /usr/bin/wc -l"
        guard let context = try? await gitExecutionContext() else { return 0 }
        let output = try? await runProcessRaw(
            executableURL: URL(fileURLWithPath: "/bin/zsh"),
            arguments: ["-o", "pipefail", "-c", script, "macgit-status-count", context.executable],
            in: repositoryURL,
            // A read-only count must not take index.lock to refresh stat data: the periodic
            // refresh would otherwise make concurrent git commands (agents, terminals) fail.
            environment: context.environment.merging(["GIT_OPTIONAL_LOCKS": "0"]) { _, new in new }
        )
        let text = output.flatMap { String(data: $0, encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(text ?? "") ?? 0
    }

    func trackedStatusCounts(in repositoryURL: URL) async -> (staged: Int, unstaged: Int) {
        let output = (try? await runGit(
            arguments: ["status", "--porcelain", "--untracked-files=no"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        )) ?? ""

        var staged = 0
        var unstaged = 0

        for line in output.split(separator: "\n") where line.count >= 2 {
            let indexStatus = line.first!
            let worktreeStatus = line.dropFirst().first!

            if indexStatus != " " { staged += 1 }
            if worktreeStatus != " " { unstaged += 1 }
        }

        return (staged: staged, unstaged: unstaged)
    }

    func hasConflicts(in repositoryURL: URL) async -> Bool {
        guard let status = try? await self.status(for: repositoryURL) else { return false }
        return status.staged.contains(where: { $0.status == .conflict })
            || status.unstaged.contains(where: { $0.status == .conflict })
            || status.untracked.contains(where: { $0.status == .conflict })
    }

    func discard(file: StatusFile, in repositoryURL: URL) async throws {
        if file.status == .untracked {
            // Remove untracked file from filesystem
            beginDirectWorkingTreeMutation(in: repositoryURL)
            defer { endDirectWorkingTreeMutation(in: repositoryURL) }
            let fileURL = repositoryURL.appendingPathComponent(file.path)
            try FileManager.default.removeItem(at: fileURL)
        } else {
            _ = try await runGit(arguments: ["checkout", "--", file.path], in: repositoryURL)
        }
    }

    func remove(file: StatusFile, in repositoryURL: URL) async throws {
        if file.status == .untracked {
            beginDirectWorkingTreeMutation(in: repositoryURL)
            defer { endDirectWorkingTreeMutation(in: repositoryURL) }
            let fileURL = repositoryURL.appendingPathComponent(file.path)
            try FileManager.default.removeItem(at: fileURL)
        } else {
            _ = try await runGit(arguments: ["rm", "-f", file.path], in: repositoryURL)
        }
    }

    func ignore(file: StatusFile, in repositoryURL: URL) async throws {
        try await ignore(file: file, pattern: file.path, in: repositoryURL)
    }

    func ignore(file: StatusFile, pattern: String, in repositoryURL: URL) async throws {
        beginDirectWorkingTreeMutation(in: repositoryURL)
        let gitignoreURL = repositoryURL.appendingPathComponent(".gitignore")
        let entry = "\(pattern)\n"

        do {
            if FileManager.default.fileExists(atPath: gitignoreURL.path) {
                let handle = try FileHandle(forWritingTo: gitignoreURL)
                defer { try? handle.close() }
                handle.seekToEndOfFile()
                if let data = entry.data(using: .utf8) {
                    handle.write(data)
                }
            } else {
                try entry.write(to: gitignoreURL, atomically: true, encoding: .utf8)
            }
            endDirectWorkingTreeMutation(in: repositoryURL)
        } catch {
            endDirectWorkingTreeMutation(in: repositoryURL)
            throw error
        }

        if file.status != .untracked {
            _ = try? await runGit(arguments: ["rm", "--cached", file.path], in: repositoryURL)
        }
    }

    func resolveConflict(file: StatusFile, in repositoryURL: URL, using: ConflictResolution) async throws {
        let flag = using == .ours ? "--ours" : "--theirs"
        _ = try await runGit(arguments: ["checkout", flag, "--", file.path], in: repositoryURL)
        _ = try await runGit(arguments: ["add", file.path], in: repositoryURL)
    }

    func conflictDocument(for file: StatusFile, in repositoryURL: URL) async throws -> ConflictResolutionDocument {
        let fileURL = repositoryURL.appendingPathComponent(file.path)
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw GitError.commandFailed("Conflicted file could not be found on disk.")
        }

        let workingTreeContent = try String(contentsOf: fileURL, encoding: .utf8)
        let currentContent = try await runGit(arguments: ["show", ":2:\(file.path)"], in: repositoryURL)
        let incomingContent = try await runGit(arguments: ["show", ":3:\(file.path)"], in: repositoryURL)

        return try ConflictResolutionDocument.parse(
            workingTreeContent,
            currentContent: currentContent,
            incomingContent: incomingContent
        )
    }

    func resolveConflict(
        file: StatusFile,
        in repositoryURL: URL,
        with document: ConflictResolutionDocument
    ) async throws {
        beginDirectWorkingTreeMutation(in: repositoryURL)
        let fileURL = repositoryURL.appendingPathComponent(file.path)
        do {
            try document.resolvedText.write(to: fileURL, atomically: true, encoding: .utf8)
            endDirectWorkingTreeMutation(in: repositoryURL)
        } catch {
            endDirectWorkingTreeMutation(in: repositoryURL)
            throw error
        }
        _ = try await runGit(arguments: ["add", "--", file.path], in: repositoryURL)
    }

    func conflictStageFile(
        at path: String,
        stage: Int,
        in repositoryURL: URL
    ) async throws -> Data {
        try await runGitRaw(arguments: ["show", ":\(stage):\(path)"], in: repositoryURL)
    }

    func resetToCommit(file: StatusFile, commit: String, in repositoryURL: URL) async throws {
        _ = try await runGit(arguments: ["checkout", commit, "--", file.path], in: repositoryURL)
    }
}
