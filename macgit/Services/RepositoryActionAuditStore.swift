// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import SQLite3

nonisolated enum RepositoryActionAuditOrigin: String, Sendable {
    case user
    case system
    case agent

    var label: String {
        switch self {
        case .user: "User"
        case .system: "System"
        case .agent: "Agent"
        }
    }
}

nonisolated enum RepositoryActionAuditStatus: String, Sendable {
    case succeeded
    case failed
    case cancelled
}

nonisolated struct RepositoryActionAuditRecord: Sendable {
    let repositoryPath: String
    let title: String
    let origin: RepositoryActionAuditOrigin
    let actorName: String?
    let command: String
    let output: String
    let status: RepositoryActionAuditStatus
    let finishedAt: Date
    let duration: TimeInterval

    init(
        repositoryPath: String,
        title: String,
        origin: RepositoryActionAuditOrigin,
        actorName: String? = nil,
        command: String,
        output: String,
        status: RepositoryActionAuditStatus,
        finishedAt: Date,
        duration: TimeInterval
    ) {
        self.repositoryPath = repositoryPath
        self.title = title
        self.origin = origin
        self.actorName = actorName
        self.command = command
        self.output = output
        self.status = status
        self.finishedAt = finishedAt
        self.duration = duration
    }
}

nonisolated struct RepositoryActionAuditSummary: Identifiable, Equatable, Sendable {
    let id: Int64
    let title: String
    let origin: RepositoryActionAuditOrigin
    let actorName: String?
    let summary: String
    let status: RepositoryActionAuditStatus
    let finishedAt: Date

    init(
        id: Int64,
        title: String,
        origin: RepositoryActionAuditOrigin,
        actorName: String? = nil,
        summary: String,
        status: RepositoryActionAuditStatus,
        finishedAt: Date
    ) {
        self.id = id
        self.title = title
        self.origin = origin
        self.actorName = actorName
        self.summary = summary
        self.status = status
        self.finishedAt = finishedAt
    }
}

nonisolated struct RepositoryActionAuditEntry: Identifiable, Equatable, Sendable {
    let id: Int64
    let title: String
    let origin: RepositoryActionAuditOrigin
    let actorName: String?
    let command: String
    let summary: String
    let output: String
    let isOutputTruncated: Bool
    let status: RepositoryActionAuditStatus
    let finishedAt: Date
    let duration: TimeInterval

    init(
        id: Int64,
        title: String,
        origin: RepositoryActionAuditOrigin,
        actorName: String? = nil,
        command: String,
        summary: String,
        output: String,
        isOutputTruncated: Bool,
        status: RepositoryActionAuditStatus,
        finishedAt: Date,
        duration: TimeInterval
    ) {
        self.id = id
        self.title = title
        self.origin = origin
        self.actorName = actorName
        self.command = command
        self.summary = summary
        self.output = output
        self.isOutputTruncated = isOutputTruncated
        self.status = status
        self.finishedAt = finishedAt
        self.duration = duration
    }
}

extension Notification.Name {
    /// Posted after an audit record is stored; `userInfo["repositoryPath"]` names its repository.
    static let repositoryActionAuditDidRecord = Notification.Name("macgit.repositoryActionAuditDidRecord")
}

/// Decides which Git commands are audited and how they are titled and redacted.
nonisolated enum RepositoryActionAudit {
    /// Automatic work wraps its Git calls in `$origin.withValue(.system)`.
    @TaskLocal static var origin: RepositoryActionAuditOrigin = .user
    /// Agent MCP requests wrap their Git calls in `$agentActor.withValue(session.label)`.
    @TaskLocal static var agentActor: String? = nil
    /// Internal plumbing (such as working-tree checkpoint capture) suppresses audit recording.
    @TaskLocal static var isSuppressed: Bool = false
    /// Disables all audit recording for the current process (used by the CLI helper so it never opens the SQLite store).
    nonisolated(unsafe) static var isDisabledForProcess: Bool = false

    static var effectiveOrigin: RepositoryActionAuditOrigin {
        agentActor != nil ? .agent : origin
    }

    static let outputByteLimit = 64 * 1024
    static let summaryCharacterLimit = 140

    private static let optionsWithValue: Set<String> = [
        "-m", "-F", "--message", "--file", "--author", "--date", "-X", "--strategy",
        "--strategy-option", "--onto", "--depth", "--deepen", "--shallow-since",
        "--shallow-exclude", "--format", "-o", "--push-option", "--repo", "--upload-pack",
        "--receive-pack", "--exec", "--reference", "--origin", "--template",
        "--separate-git-dir", "--type", "--default", "--blob", "--sort"
    ]

    private static let alwaysAuditable: Set<String> = [
        "fetch", "pull", "push", "commit", "merge", "rebase", "reset", "revert", "cherry-pick",
        "add", "rm", "mv", "restore", "read-tree", "clean", "am", "clone", "init", "update-ref",
        "subtree", "switch", "checkout", "gc", "update-index"
    ]

    static func isAuditable(arguments: [String]) -> Bool {
        guard let (subcommand, rest) = commandParts(arguments) else { return false }
        if alwaysAuditable.contains(subcommand) { return true }
        let positionals = positionalArguments(rest)
        switch subcommand {
        case "apply":
            return !rest.contains("--check") && !rest.contains("--stat") && !rest.contains("--numstat")
                || rest.contains("--apply")
        case "stash":
            return !["list", "show"].contains(positionals.first ?? "push")
        case "branch":
            return isRefWrite(rest, positionals: positionals,
                              writeFlags: ["-d", "-D", "--delete", "-m", "-M", "--move", "-c", "-C", "--copy",
                                           "-f", "--force", "-u", "--set-upstream-to", "--unset-upstream",
                                           "--edit-description", "--track", "--no-track"],
                              listFlags: ["--list", "-l", "--contains", "--no-contains", "--merged",
                                          "--no-merged", "--points-at", "--format", "--show-current", "-a",
                                          "--all", "-r", "--remotes", "-v", "-vv", "--verbose", "--column"])
        case "tag":
            return isRefWrite(rest, positionals: positionals,
                              writeFlags: ["-d", "--delete", "-a", "--annotate", "-s", "--sign", "-f",
                                           "--force", "-m", "-F", "--message", "--file", "-u"],
                              listFlags: ["-l", "--list", "--contains", "--no-contains", "--merged",
                                          "--no-merged", "--points-at", "--format", "-n", "--column",
                                          "-v", "--verify"])
        case "remote":
            return ["add", "remove", "rm", "rename", "set-url", "set-head", "set-branches", "prune", "update"]
                .contains(positionals.first ?? "")
        case "worktree":
            return ["add", "remove", "move", "prune", "lock", "unlock", "repair"].contains(positionals.first ?? "")
        case "submodule":
            return !["status", "summary"].contains(positionals.first ?? "status")
        case "notes":
            return !["list", "show", "get-ref"].contains(positionals.first ?? "list")
        case "lfs":
            return ["push", "pull", "fetch", "install", "uninstall", "track", "untrack", "migrate", "prune", "checkout"]
                .contains(positionals.first ?? "")
        case "symbolic-ref":
            return rest.contains("-d") || rest.contains("--delete") || positionals.count >= 2
        case "config":
            return isConfigWrite(rest)
        default:
            return false
        }
    }

    /// Subcommands that can write files in the working tree. `fetch`, `push`, ref, config and
    /// object-only commands are excluded so they never hide external working-tree changes from
    /// automatic checkpoints.
    private static let workingTreeWriters: Set<String> = [
        "pull", "merge", "rebase", "reset", "revert", "cherry-pick", "rm", "mv", "restore", "clean",
        "am", "switch", "checkout", "checkout-index", "read-tree", "stash", "apply", "submodule", "lfs",
        "worktree", "commit"
    ]

    /// Whether a mutating command may change files in the working tree.
    static func mayWriteWorkingTree(arguments: [String]) -> Bool {
        guard isAuditable(arguments: arguments),
              let (subcommand, rest) = commandParts(arguments),
              workingTreeWriters.contains(subcommand) else { return false }
        switch subcommand {
        case "apply":
            return !rest.contains("--cached")
        case "read-tree":
            return rest.contains("-u")
        case "reset":
            return rest.contains("--hard") || rest.contains("--merge") || rest.contains("--keep")
        case "lfs":
            return ["pull", "checkout", "migrate"].contains(positionalArguments(rest).first ?? "")
        default:
            return true
        }
    }

    static func title(arguments: [String]) -> String {
        guard let (subcommand, rest) = commandParts(arguments) else { return "Git" }
        let name = displayName(subcommand)
        let positionals = positionalArguments(rest)
        let paths = pathArguments(rest)
        let title: String
        switch subcommand {
        case "stash", "remote", "worktree", "submodule", "lfs", "notes":
            var words = [name]
            if let verb = positionals.first ?? (subcommand == "stash" ? "push" : nil) { words.append(verb) }
            if subcommand == "remote" || subcommand == "worktree", positionals.count > 1 {
                words.append(URL(fileURLWithPath: positionals[1]).lastPathComponent)
            }
            title = words.joined(separator: " ")
        case "commit", "add", "rm", "mv", "restore", "apply", "clean", "gc", "init", "update-index":
            switch paths.count {
            case 0: title = name
            case 1: title = "\(name) \(URL(fileURLWithPath: paths[0]).lastPathComponent)"
            default: title = "\(name) \(paths.count) files"
            }
        case "config":
            title = positionals.first.map { "\(name) \($0)" } ?? name
        default:
            title = positionals.first.map { "\(name) \($0)" } ?? name
        }
        return truncated(title, limit: 80)
    }

    /// The command as shown in the audit, without the leading `git`.
    static func displayCommand(arguments: [String]) -> String {
        GitCommandLogStore.sanitized(arguments: arguments)
            .map(GitCommandLogStore.shellQuoted)
            .joined(separator: " ")
    }

    static func redactedOutput(_ output: String) -> String {
        guard output.contains("://") else { return output }

        var result = ""
        result.reserveCapacity(output.count)
        var copyStart = output.startIndex
        var searchStart = output.startIndex

        while let sepRange = output.range(of: "://", range: searchStart..<output.endIndex) {
            // Walk backward over at most 32 scheme characters ([A-Za-z0-9+.-]), then advance
            // forward to the first ASCII letter in the run so inputs like `9https://u:p@h`
            // still match `https://` without going quadratic on long runs.
            var schemeStart = sepRange.lowerBound
            var steps = 0
            while schemeStart > output.startIndex && steps < 32 {
                let prev = output.index(before: schemeStart)
                if Self.isSchemeChar(output[prev]) {
                    schemeStart = prev
                    steps += 1
                } else {
                    break
                }
            }
            while schemeStart < sepRange.lowerBound && !Self.isASCIILetter(output[schemeStart]) {
                schemeStart = output.index(after: schemeStart)
            }
            let hasValidScheme = schemeStart < sepRange.lowerBound

            if hasValidScheme {
                // Walk forward over userinfo characters (anything except '/', '@', and whitespace).
                var cursor = sepRange.upperBound
                while cursor < output.endIndex {
                    let ch = output[cursor]
                    if ch == "/" || ch == "@" || ch.isWhitespace {
                        break
                    }
                    cursor = output.index(after: cursor)
                }
                if cursor > sepRange.upperBound, cursor < output.endIndex, output[cursor] == "@" {
                    result.append(contentsOf: output[copyStart..<sepRange.upperBound])
                    result.append("<redacted>")
                    copyStart = cursor
                    searchStart = output.index(after: cursor)
                    continue
                }
            }
            searchStart = sepRange.upperBound
        }

        if copyStart == output.startIndex {
            return output
        }
        result.append(contentsOf: output[copyStart..<output.endIndex])
        return result
    }

    private static func isASCIILetter(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90) || (ascii >= 97 && ascii <= 122)
    }

    private static func isSchemeChar(_ ch: Character) -> Bool {
        guard let ascii = ch.asciiValue else { return false }
        return (ascii >= 65 && ascii <= 90)
            || (ascii >= 97 && ascii <= 122)
            || (ascii >= 48 && ascii <= 57)
            || ascii == 43 // '+'
            || ascii == 45 // '-'
            || ascii == 46 // '.'
    }

    /// First output line, or a result description when Git printed nothing.
    static func summary(output: String, status: RepositoryActionAuditStatus, command: String) -> String {
        let line = output
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        if let line { return truncated(line, limit: summaryCharacterLimit) }
        switch status {
        case .succeeded:
            // A fetch that updates no refs prints nothing.
            let subcommand = commandParts(command.split(separator: " ").map(String.init))?.0
            return subcommand == "fetch" ? "Already up to date" : "Completed with no output"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        }
    }

    /// Skips global options such as `-c key=value` to find the subcommand.
    static func commandParts(_ arguments: [String]) -> (String, [String])? {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if ["-c", "-C", "--git-dir", "--work-tree", "--namespace"].contains(argument) {
                index += 2
            } else if argument.hasPrefix("-") {
                index += 1
            } else {
                return (argument, Array(arguments[(index + 1)...]))
            }
        }
        return nil
    }

    private static func positionalArguments(_ rest: [String]) -> [String] {
        var result: [String] = []
        var skipNext = false
        for argument in rest {
            if skipNext { skipNext = false; continue }
            if argument == "--" { break }
            if optionsWithValue.contains(argument) { skipNext = true; continue }
            if argument.hasPrefix("-") { continue }
            result.append(argument)
        }
        return result
    }

    private static func pathArguments(_ rest: [String]) -> [String] {
        guard let separator = rest.firstIndex(of: "--") else { return [] }
        return Array(rest[(separator + 1)...])
    }

    private static func hasFlag(_ rest: [String], in flags: Set<String>) -> Bool {
        rest.contains { argument in
            flags.contains(argument) || flags.contains(String(argument.prefix { $0 != "=" }))
        }
    }

    private static func isRefWrite(
        _ rest: [String],
        positionals: [String],
        writeFlags: Set<String>,
        listFlags: Set<String>
    ) -> Bool {
        if hasFlag(rest, in: writeFlags) { return true }
        if hasFlag(rest, in: listFlags) { return false }
        return !positionals.isEmpty
    }

    private static func isConfigWrite(_ rest: [String]) -> Bool {
        let readFlags: Set<String> = ["--get", "--get-all", "--get-regexp", "--get-urlmatch", "--list", "-l",
                                      "--get-color", "--get-colorbool"]
        let writeFlags: Set<String> = ["--unset", "--unset-all", "--add", "--replace-all", "--remove-section",
                                       "--rename-section", "--edit", "-e"]
        if hasFlag(rest, in: readFlags) { return false }
        if hasFlag(rest, in: writeFlags) { return true }
        var positionals: [String] = []
        var skipNext = false
        for argument in rest {
            if skipNext { skipNext = false; continue }
            if ["-f", "--file", "--blob", "--type", "--default"].contains(argument) { skipNext = true; continue }
            if argument.hasPrefix("-") { continue }
            positionals.append(argument)
        }
        switch positionals.first {
        case "get", "list": return false
        case "set", "unset", "rename-section", "remove-section", "edit": return true
        default: return positionals.count >= 2
        }
    }

    private static func displayName(_ subcommand: String) -> String {
        let spaced = subcommand == "cherry-pick" ? subcommand : subcommand.replacingOccurrences(of: "-", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }

    private static func truncated(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit - 1)) + "…"
    }
}

/// Session-only audit of mutating Git commands. Rows live on disk so long sessions do not
/// grow memory; the file is reset on first open and removed when the app terminates.
/// Each process has its own file: several Commit+ instances (for example a release and a
/// development build) must never delete the file another one is writing.
actor RepositoryActionAuditStore {
    static let shared = RepositoryActionAuditStore(url: sessionDatabaseURL)

    nonisolated static let sessionDatabaseURL: URL = {
        // XCTest hosts must never touch the app's session file.
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        if isRunningUnitTests {
            return FileManager.default.temporaryDirectory
                .appending(path: "CommitPlusTests-\(UUID().uuidString)/action-audit.sqlite")
        }
        return sessionDirectoryURL.appending(path: sessionFileName(processID: getpid()))
    }()

    nonisolated static let sessionDirectoryURL: URL =
        URL.applicationSupportDirectory.appending(path: "Commit+/LocalData/ActionAudit", directoryHint: .isDirectory)

    nonisolated static func sessionFileName(processID: pid_t) -> String {
        "session-\(processID).sqlite"
    }

    /// Removes session files left by Commit+ processes that are no longer running, such as after
    /// a crash. Files of running processes, including other Commit+ instances, are kept.
    nonisolated static func removeStaleSessionFiles(
        in directory: URL,
        currentProcessID: pid_t = getpid(),
        isProcessRunning: (pid_t) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
    ) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix("session-") {
            let digits = name.dropFirst("session-".count).prefix { $0.isNumber }
            guard let processID = pid_t(digits), processID != currentProcessID,
                  !isProcessRunning(processID) else { continue }
            try? FileManager.default.removeItem(at: directory.appending(path: name))
        }
    }

    static let maximumRecordsPerRepository = 1_000

    private let url: URL
    private let postsNotifications: Bool
    private var connection: OpaquePointer?

    init(url: URL, postsNotifications: Bool = true) {
        self.url = url
        self.postsNotifications = postsNotifications
    }

    deinit {
        if let connection { sqlite3_close(connection) }
    }

    /// Guards `isTerminated` together with opening the database, so a record still pending at
    /// termination cannot recreate the session file after it was removed.
    private static let terminationLock = NSLock()
    nonisolated(unsafe) private static var isTerminated = false

    /// Synchronous so `applicationWillTerminate` can call it before the process exits.
    nonisolated static func removeSessionFile(at url: URL = sessionDatabaseURL) {
        for path in [url.path, url.path + "-journal", url.path + "-wal", url.path + "-shm"] {
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    /// Removes the session file and stops later records from opening a new one.
    nonisolated static func terminateSession(at url: URL = sessionDatabaseURL) {
        terminationLock.withLock {
            isTerminated = true
            removeSessionFile(at: url)
        }
    }

    func record(_ record: RepositoryActionAuditRecord) {
        let bounded = Self.bounded(record.output)
        let summary = RepositoryActionAudit.summary(output: bounded.text, status: record.status, command: record.command)
        do {
            try insert(record, summary: summary, output: bounded)
        } catch {
            // SQLite refuses writes once the open file was deleted from disk. Start a fresh
            // session file instead of silently dropping every later record.
            guard connection != nil, !FileManager.default.fileExists(atPath: url.path) else { return }
            sqlite3_close(connection)
            connection = nil
            do {
                try insert(record, summary: summary, output: bounded)
            } catch {
                // Auditing must never interfere with Git operations.
                return
            }
        }
        guard postsNotifications else { return }
        NotificationCenter.default.post(
            name: .repositoryActionAuditDidRecord,
            object: nil,
            userInfo: ["repositoryPath": record.repositoryPath]
        )
    }

    private func insert(
        _ record: RepositoryActionAuditRecord,
        summary: String,
        output bounded: (text: String, isTruncated: Bool)
    ) throws {
        let db = try database()
        try execute(db, """
            INSERT INTO audit_entries (repository_path, title, origin, actor_name, command, summary, output,
                output_truncated, status, finished_at, duration)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, [
                .text(record.repositoryPath), .text(record.title), .text(record.origin.rawValue),
                .optionalText(record.actorName), .text(record.command), .text(summary), .text(bounded.text),
                .integer(bounded.isTruncated ? 1 : 0), .text(record.status.rawValue),
                .real(record.finishedAt.timeIntervalSince1970), .real(record.duration)
            ])
        try execute(db, """
            DELETE FROM audit_entries WHERE repository_path = ? AND id <= (
                SELECT id FROM audit_entries WHERE repository_path = ? ORDER BY id DESC LIMIT 1 OFFSET ?)
            """, [.text(record.repositoryPath), .text(record.repositoryPath),
                  .integer(Int64(Self.maximumRecordsPerRepository))])
    }

    /// Ends one repository's session when its last window closes. Never opens the database, so
    /// clearing before anything was recorded does not create the session file.
    func clear(repositoryPath: String) {
        guard let connection else { return }
        try? execute(connection, "DELETE FROM audit_entries WHERE repository_path = ?", [.text(repositoryPath)])
    }

    func summaries(repositoryPath: String, limit: Int = maximumRecordsPerRepository) -> [RepositoryActionAuditSummary] {
        var result: [RepositoryActionAuditSummary] = []
        do {
            try execute(try database(), """
                SELECT id, title, origin, actor_name, summary, status, finished_at FROM audit_entries
                WHERE repository_path = ? ORDER BY id DESC LIMIT ?
                """, [.text(repositoryPath), .integer(Int64(limit))]) { row in
                result.append(RepositoryActionAuditSummary(
                    id: sqlite3_column_int64(row, 0),
                    title: Self.text(row, 1),
                    origin: RepositoryActionAuditOrigin(rawValue: Self.text(row, 2)) ?? .user,
                    actorName: Self.optionalText(row, 3),
                    summary: Self.text(row, 4),
                    status: RepositoryActionAuditStatus(rawValue: Self.text(row, 5)) ?? .failed,
                    finishedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 6))
                ))
            }
        } catch {
            return []
        }
        return result
    }

    /// The newest agent action recorded for one repository path, if any.
    func latestAgentActivity(repositoryPath: String) -> (actorName: String?, finishedAt: Date)? {
        var result: (actorName: String?, finishedAt: Date)?
        try? execute(try database(), """
            SELECT actor_name, finished_at FROM audit_entries
            WHERE repository_path = ? AND origin = ? ORDER BY id DESC LIMIT 1
            """, [.text(repositoryPath), .text(RepositoryActionAuditOrigin.agent.rawValue)]) { row in
            result = (Self.optionalText(row, 0), Date(timeIntervalSince1970: sqlite3_column_double(row, 1)))
        }
        return result
    }

    func entry(id: Int64) -> RepositoryActionAuditEntry? {
        var result: RepositoryActionAuditEntry?
        try? execute(try database(), """
            SELECT id, title, origin, actor_name, command, output, output_truncated, status, finished_at, duration, summary
            FROM audit_entries WHERE id = ?
            """, [.integer(id)]) { row in
            result = RepositoryActionAuditEntry(
                id: sqlite3_column_int64(row, 0),
                title: Self.text(row, 1),
                origin: RepositoryActionAuditOrigin(rawValue: Self.text(row, 2)) ?? .user,
                actorName: Self.optionalText(row, 3),
                command: Self.text(row, 4),
                summary: Self.text(row, 10),
                output: Self.text(row, 5),
                isOutputTruncated: sqlite3_column_int(row, 6) != 0,
                status: RepositoryActionAuditStatus(rawValue: Self.text(row, 7)) ?? .failed,
                finishedAt: Date(timeIntervalSince1970: sqlite3_column_double(row, 8)),
                duration: sqlite3_column_double(row, 9)
            )
        }
        return result
    }

    // MARK: - SQLite

    private enum Value {
        case text(String)
        case optionalText(String?)
        case integer(Int64)
        case real(Double)
    }

    nonisolated private static func bounded(_ output: String) -> (text: String, isTruncated: Bool) {
        let bytes = Data(output.utf8)
        guard bytes.count > RepositoryActionAudit.outputByteLimit else { return (output, false) }
        // Decoding repairs a multi-byte character cut at the limit.
        return (String(decoding: bytes.prefix(RepositoryActionAudit.outputByteLimit), as: UTF8.self), true)
    }

    private func database() throws -> OpaquePointer {
        if let connection { return connection }
        Self.terminationLock.lock()
        defer { Self.terminationLock.unlock() }
        guard !Self.isTerminated else { throw failure("The action audit session has ended.") }
        // A file left by a previous run (for example after a crash) belongs to another session.
        Self.removeSessionFile(at: url)
        Self.removeStaleSessionFiles(in: url.deletingLastPathComponent())
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var opened: OpaquePointer?
        let status = sqlite3_open(url.path, &opened)
        guard let db = opened else { throw failure("Could not open the action audit.") }
        guard status == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            sqlite3_close(db)
            throw failure(message)
        }
        sqlite3_busy_timeout(db, 3_000)
        do {
            try execute(db, """
                CREATE TABLE audit_entries (id INTEGER PRIMARY KEY AUTOINCREMENT, repository_path TEXT NOT NULL,
                    title TEXT NOT NULL, origin TEXT NOT NULL, actor_name TEXT, command TEXT NOT NULL, summary TEXT NOT NULL,
                    output TEXT NOT NULL, output_truncated INTEGER NOT NULL, status TEXT NOT NULL,
                    finished_at REAL NOT NULL, duration REAL NOT NULL)
                """)
            try execute(db, "CREATE INDEX audit_entries_repository ON audit_entries (repository_path, id)")
        } catch {
            sqlite3_close(db)
            throw error
        }
        connection = db
        return db
    }

    private func execute(
        _ db: OpaquePointer,
        _ sql: String,
        _ values: [Value] = [],
        row: (OpaquePointer) throws -> Void = { _ in }
    ) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw failure(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let status: Int32
            switch value {
            case .text(let text):
                status = sqlite3_bind_text(statement, position, text, -1, transient)
            case .optionalText(let text):
                if let text {
                    status = sqlite3_bind_text(statement, position, text, -1, transient)
                } else {
                    status = sqlite3_bind_null(statement, position)
                }
            case .integer(let integer):
                status = sqlite3_bind_int64(statement, position, integer)
            case .real(let real):
                status = sqlite3_bind_double(statement, position, real)
            }
            guard status == SQLITE_OK else { throw failure(String(cString: sqlite3_errmsg(db))) }
        }
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            try row(statement)
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else { throw failure(String(cString: sqlite3_errmsg(db))) }
    }

    private static func text(_ statement: OpaquePointer, _ index: Int32) -> String {
        guard let value = sqlite3_column_text(statement, index) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index))), as: UTF8.self)
    }

    private static func optionalText(_ statement: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let value = sqlite3_column_text(statement, index) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: value, count: Int(sqlite3_column_bytes(statement, index))), as: UTF8.self)
    }

    private func failure(_ message: String) -> NSError {
        NSError(domain: "RepositoryActionAuditStore", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
