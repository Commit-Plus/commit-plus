// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension GitStatusService {
    /// Status refreshes run alongside user staging and commits; skip the opportunistic
    /// index refresh so they never hold `index.lock`.
    nonisolated static var statusReadEnvironment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        return environment
    }

    func status(for repositoryURL: URL) async throws -> GitStatus {
        try await statusSnapshot(for: repositoryURL).status
    }

    /// Returns the status together with the object IDs porcelain v2 reports per path
    /// (HEAD/index blobs, or the conflict stages), so callers can tell whether a
    /// file's content changed between refreshes without running extra git commands.
    func statusSnapshot(for repositoryURL: URL) async throws -> GitStatusSnapshot {
        let output = try await runGit(
            arguments: ["status", "--porcelain=v2", "-z", "--untracked-files=all"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        )
        var staged: [StatusFile] = []
        var unstaged: [StatusFile] = []
        var untracked: [StatusFile] = []
        var objectIDs: [String: String] = [:]

        var records = output.split(separator: "\0").makeIterator()
        while let record = records.next() {
            // Porcelain v2 records: `1 XY sub mH mI mW hH hI path`,
            // `2 XY sub mH mI mW hH hI Xscore path` (source path in the next record),
            // `u XY sub m1 m2 m3 mW h1 h2 h3 path`, `? path`, `! path`.
            guard let entry = Self.parsePorcelainV2Record(record, nextRecord: { records.next() }) else { continue }
            let indexStatus = entry.indexStatus
            let worktreeStatus = entry.worktreeStatus
            let path = entry.path
            let originalPath = entry.originalPath
            if !entry.objectIDs.isEmpty {
                objectIDs[path] = entry.objectIDs.joined(separator: " ")
            }

            let indexChar = indexStatus
            let worktreeChar = worktreeStatus

            // Detect merge conflicts
            let isConflict = indexStatus == "U" || worktreeStatus == "U" ||
                             (indexStatus == "A" && worktreeStatus == "A") ||
                             (indexStatus == "D" && worktreeStatus == "D")

            if isConflict {
                let conflict = StatusFile(
                    path: path,
                    status: .conflict,
                    originalPath: originalPath
                )
                staged.append(conflict)
                unstaged.append(conflict)
                continue
            }

            // Index status -> staged
            switch indexChar {
            case "M", "A", "D", "R", "C":
                let status: FileStatus = (indexChar == "A") ? .added :
                                         (indexChar == "D") ? .deleted :
                                         (indexChar == "R") ? .renamed :
                                         (indexChar == "C") ? .added : .staged
                staged.append(StatusFile(path: path, status: status, originalPath: originalPath))
            default:
                break
            }

            // Worktree status -> unstaged or untracked
            switch worktreeChar {
            case "M", "D":
                let status: FileStatus = (worktreeChar == "D") ? .deleted : .modified
                unstaged.append(StatusFile(
                    path: path,
                    status: status,
                    originalPath: originalPath,
                    submoduleChange: entry.submoduleChange
                ))
            case "?":
                // Untracked folders that contain an embedded git repository
                // (leftover submodule checkouts, nested clones) are hidden,
                // matching other clients: staging one would silently register
                // it as a gitlink, and discarding would wipe a nested checkout.
                if path.hasSuffix("/"), Self.isEmbeddedGitRepository(at: path, in: repositoryURL) {
                    continue
                }
                untracked.append(StatusFile(path: path, status: .untracked, originalPath: nil))
            default:
                break
            }
        }

        // A move that is not staged stays a deletion plus a new file, as git reports it.
        return GitStatusSnapshot(
            status: GitStatus(staged: StatusFile.sortedForList(staged), unstaged: unstaged, untracked: untracked),
            objectIDs: objectIDs
        )
    }

    private struct PorcelainV2Entry {
        let indexStatus: Character
        let worktreeStatus: Character
        let path: String
        let originalPath: String?
        let objectIDs: [Substring]
        var submoduleChange: SubmoduleStatusChange? = nil
    }

    private static func parsePorcelainV2Record(
        _ record: Substring,
        nextRecord: () -> Substring?
    ) -> PorcelainV2Entry? {
        guard let kind = record.first else { return nil }
        let fieldCount: Int
        let objectIDRange: Range<Int>
        switch kind {
        case "?":
            return PorcelainV2Entry(
                indexStatus: "?",
                worktreeStatus: "?",
                path: String(record.dropFirst(2)),
                originalPath: nil,
                objectIDs: []
            )
        case "1":
            fieldCount = 8
            objectIDRange = 6..<8
        case "2":
            fieldCount = 9
            objectIDRange = 6..<8
        case "u":
            fieldCount = 10
            objectIDRange = 7..<10
        default:
            return nil
        }

        // Paths may contain spaces, so only split off the fixed leading fields.
        let fields = record.split(separator: " ", maxSplits: fieldCount, omittingEmptySubsequences: false)
        guard fields.count == fieldCount + 1, fields[1].count == 2 else { return nil }
        // v2 marks an unchanged side with `.` where v1 used a space.
        func statusCharacter(_ character: Character) -> Character {
            character == "." ? " " : character
        }
        return PorcelainV2Entry(
            indexStatus: statusCharacter(fields[1].first!),
            worktreeStatus: statusCharacter(fields[1].last!),
            path: String(fields[fieldCount]),
            originalPath: kind == "2" ? nextRecord().map(String.init) : nil,
            objectIDs: Array(fields[objectIDRange]),
            submoduleChange: SubmoduleStatusChange(porcelainField: fields[2])
        )
    }

    private static func isEmbeddedGitRepository(at path: String, in repositoryURL: URL) -> Bool {
        let marker = repositoryURL
            .appendingPathComponent(path)
            .appendingPathComponent(".git").path
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: marker, isDirectory: &isDirectory)
    }

    func tipHash(for ref: String, in repositoryURL: URL) async -> String? {
        let output = (try? await runGit(
            arguments: ["rev-parse", "\(ref)^{commit}"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ))?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let output = output, !output.isEmpty else { return nil }
        return output
    }

    func isRebaseInProgress(in repositoryURL: URL) async -> Bool {
        for gitPath in ["rebase-merge", "rebase-apply"] {
            guard let output = try? await runGit(
                arguments: ["rev-parse", "--path-format=absolute", "--git-path", gitPath],
                in: repositoryURL,
                environment: Self.statusReadEnvironment
            ) else { continue }
            let path = output.trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty, FileManager.default.fileExists(atPath: path) {
                return true
            }
        }
        return false
    }

    func inProgressOperation(in repositoryURL: URL) async -> GitInProgressOperation? {
        if await isRebaseInProgress(in: repositoryURL) {
            let head = await tipHash(for: "REBASE_HEAD", in: repositoryURL)
                ?? "HEAD"
            return .rebase(head: head)
        }
        if let head = try? await runGit(
            arguments: ["rev-parse", "--verify", "CHERRY_PICK_HEAD"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ), !head.isEmpty {
            return .cherryPick(head: head.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let head = try? await runGit(
            arguments: ["rev-parse", "--verify", "REVERT_HEAD"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ), !head.isEmpty {
            return .revert(head: head.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let head = try? await runGit(
            arguments: ["rev-parse", "--verify", "MERGE_HEAD"],
            in: repositoryURL,
            environment: Self.statusReadEnvironment
        ), !head.isEmpty {
            return .merge(head: head.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }
}
