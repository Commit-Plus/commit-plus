// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum CommitCLICommand: Equatable, Sendable {
    case help
    case open(directory: URL)
    case mcp(explicitDirectory: URL?, workingDirectory: URL)

    static let usageText = """
    Usage:
      commit [<folder>]      Open the current folder's Git repository in Commit+. This does not create a commit.
      commit mcp [<folder>]  Start the Commit+ MCP server for a Git repository over stdio.
    """

    static func parse(arguments: [String], currentDirectory: String) throws -> CommitCLICommand {
        let cwdURL = URL(fileURLWithPath: currentDirectory, isDirectory: true).standardizedFileURL
        if arguments == ["--help"] || arguments == ["-h"] {
            return .help
        }
        if arguments.first == "mcp" {
            let rest = Array(arguments.dropFirst())
            if rest == ["--help"] || rest == ["-h"] {
                return .help
            }
            if rest.isEmpty {
                return .mcp(explicitDirectory: nil, workingDirectory: cwdURL)
            }
            let directory = try RepositoryOpenRequest.directory(
                arguments: rest,
                currentDirectory: currentDirectory
            )
            return .mcp(explicitDirectory: directory, workingDirectory: cwdURL)
        }
        let directory = try RepositoryOpenRequest.directory(
            arguments: arguments,
            currentDirectory: currentDirectory
        )
        return .open(directory: directory)
    }
}

nonisolated struct MCPToolResult: Equatable, Sendable {
    let text: String
    let structured: [String: JSONValue]
    let isError: Bool

    static func success(text: String, structured: [String: JSONValue]) -> MCPToolResult {
        MCPToolResult(
            text: AgentOutputRedactor.redact(text),
            structured: structured,
            isError: false
        )
    }

    static func failure(_ message: String) -> MCPToolResult {
        let safe = AgentOutputRedactor.redact(message)
        return MCPToolResult(
            text: safe,
            structured: ["error": .string(safe)],
            isError: true
        )
    }
}

/// Capabilities and callbacks exposed by `MCPServer` to its backend during a session.
nonisolated struct MCPSessionContext: Sendable {
    let clientSupportsRoots: Bool
    private let requestRoots: @Sendable () async -> [URL]

    init(
        clientSupportsRoots: Bool = false,
        requestRoots: @escaping @Sendable () async -> [URL] = { [] }
    ) {
        self.clientSupportsRoots = clientSupportsRoots
        self.requestRoots = requestRoots
    }

    func listRoots() async -> [URL] {
        guard clientSupportsRoots else { return [] }
        return await requestRoots()
    }
}

nonisolated protocol MCPToolBackend: Sendable {
    func didInitialize(session: AgentSessionIdentity, context: MCPSessionContext) async
    func callTool(
        name: String,
        arguments: [String: JSONValue],
        session: AgentSessionIdentity,
        context: MCPSessionContext
    ) async -> MCPToolResult
}

nonisolated enum MCPToolDefinitions {
    static let all: [JSONValue] = [
        tool(
            name: "status",
            description: "Show the current branch, HEAD state, and staged, unstaged, untracked, and conflicted files in the bound repository (up to 500 entries).",
            properties: [:],
            required: []
        ),
        tool(
            name: "diff",
            description: "Show the unified diff for unstaged or staged changes in the bound repository (truncated at 200 KB).",
            properties: [
                "staged": property(type: "boolean", description: "When true, diff staged changes against HEAD instead of unstaged working-tree changes."),
                "path": property(type: "string", description: "Optional repository-relative path to limit the diff.")
            ],
            required: []
        ),
        tool(
            name: "log",
            description: "Show recent commits from HEAD in the bound repository (default 50, max 200).",
            properties: [
                "count": property(type: "integer", description: "Number of commits to return (1-200, default 50).")
            ],
            required: []
        ),
        tool(
            name: "create_checkpoint",
            description: "Capture a working-tree and index checkpoint for the bound repository without modifying Git state.",
            properties: [
                "label": property(type: "string", description: "Optional short label describing why this checkpoint was captured.")
            ],
            required: []
        ),
        tool(
            name: "list_checkpoints",
            description: "List checkpoints for the bound repository worktree, newest first (up to 100).",
            properties: [
                "limit": property(type: "integer", description: "Maximum number of checkpoints to return (1-100, default 100).")
            ],
            required: []
        ),
        tool(
            name: "commit",
            description: "Create a commit through Commit+ with protected-branch checks, audit logging, and undo support.",
            properties: [
                "message": property(type: "string", description: "Commit message."),
                "all": property(type: "boolean", description: "When true, stage all modified, deleted, and untracked files before committing.")
            ],
            required: ["message"]
        ),
        tool(
            name: "restore_checkpoint",
            description: "Restore files from a checkpoint through Commit+. Captures a Before Restore safety checkpoint and registers an undo entry.",
            properties: [
                "checkpoint_id": property(type: "string", description: "Identifier of the checkpoint to restore (from list_checkpoints or create_checkpoint)."),
                "paths": .object([
                    "type": .string("array"),
                    "items": .object(["type": .string("string")]),
                    "description": .string("Optional list of repository-relative file paths to restore. Omit to restore all files in the checkpoint.")
                ])
            ],
            required: ["checkpoint_id"]
        ),
        tool(
            name: "undo_last",
            description: "Undo the most recent undoable action in the Commit+ repository window if it was performed by this agent session.",
            properties: [:],
            required: []
        )
    ]

    private static func property(type: String, description: String) -> JSONValue {
        .object([
            "type": .string(type),
            "description": .string(description)
        ])
    }

    private static func tool(
        name: String,
        description: String,
        properties: [String: JSONValue],
        required: [String]
    ) -> JSONValue {
        var schema: [String: JSONValue] = [
            "type": .string("object"),
            "properties": .object(properties),
            "additionalProperties": .bool(false)
        ]
        if !required.isEmpty {
            schema["required"] = .array(required.map { .string($0) })
        }
        return .object([
            "name": .string(name),
            "description": .string(description),
            "inputSchema": .object(schema)
        ])
    }
}

nonisolated final class MCPServer: @unchecked Sendable {
    static let supportedProtocolVersions = ["2025-06-18", "2025-03-26"]
    static let latestProtocolVersion = "2025-06-18"

    private let backend: any MCPToolBackend
    private let serverVersion: String
    private let readLine: @Sendable () async -> String?
    private let writeLine: @Sendable (String) async -> Void
    private let logError: @Sendable (String) -> Void
    private let now: @Sendable () -> Date
    private let timeZone: TimeZone
    private let rootsTimeout: Duration

    private let stateLock = NSLock()
    private var session: AgentSessionIdentity
    private var clientSupportsRoots = false
    private var nextOutgoingID: Int64 = 1
    private var pendingOutgoing: [String: CheckedContinuation<JSONValue?, Never>] = [:]
    private var inputClosed = false

    init(
        backend: any MCPToolBackend,
        serverVersion: String = "1.0.0",
        readLine: @escaping @Sendable () async -> String?,
        writeLine: @escaping @Sendable (String) async -> Void,
        logError: @escaping @Sendable (String) -> Void = { message in
            FileHandle.standardError.write(Data("commit mcp: \(message)\n".utf8))
        },
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current,
        rootsTimeout: Duration = .seconds(5)
    ) {
        self.backend = backend
        self.serverVersion = serverVersion
        self.readLine = readLine
        self.writeLine = writeLine
        self.logError = logError
        self.now = now
        self.timeZone = timeZone
        self.rootsTimeout = rootsTimeout
        self.session = AgentSessionIdentity.make(clientName: nil, date: now(), timeZone: timeZone)
    }

    func run() async {
        await withTaskGroup(of: Void.self) { group in
            while let line = await readLine() {
                let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let decoded: JSONValue
                do {
                    decoded = try JSONDecoder().decode(JSONValue.self, from: Data(trimmed.utf8))
                } catch {
                    logError("JSON parse error: \(error.localizedDescription)")
                    if let payload = encodeJSON(errorResponse(id: .null, code: -32700, message: "Parse error")) {
                        await writeLine(payload)
                    }
                    continue
                }

                guard let object = decoded.objectValue else {
                    if let payload = encodeJSON(errorResponse(id: .null, code: -32600, message: "Invalid Request")) {
                        await writeLine(payload)
                    }
                    continue
                }

                // Incoming response to a server-to-client request (has `id`, no `method`).
                if object["method"] == nil, let id = object["id"] {
                    resolvePendingOutgoing(id: id, message: object)
                    continue
                }

                guard let method = object["method"]?.stringValue else {
                    if let id = object["id"],
                       let payload = encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request: missing method")) {
                        await writeLine(payload)
                    }
                    continue
                }

                let id = object["id"]
                let params = object["params"]?.objectValue ?? [:]

                // Process `initialize`, `ping`, and `tools/list` inline so handshake state is
                // established before subsequent messages are dispatched. `notifications/initialized` is
                // inline too: it only starts the session checkpoint task (it does not wait for it), so a
                // following mutating `tools/call` always sees that task. Only `tools/call` runs
                // asynchronously so the read loop can receive responses to outgoing server-to-client
                // requests such as `roots/list`.
                switch method {
                case "initialize", "notifications/initialized", "ping", "tools/list":
                    if let response = await handleMessage(id: id, method: method, params: params),
                       let payload = encodeJSON(response) {
                        await writeLine(payload)
                    }
                default:
                    group.addTask {
                        if let response = await self.handleMessage(id: id, method: method, params: params),
                           let payload = self.encodeJSON(response) {
                            await self.writeLine(payload)
                        }
                    }
                }
            }

            // Input closed: fail any waiting outgoing requests immediately so tasks can finish cleanly.
            failAllPendingOutgoing()
            await group.waitForAll()
        }
    }

    func handleRawLine(_ line: String) async -> String? {
        let data = Data(line.utf8)
        let decoded: JSONValue
        do {
            decoded = try JSONDecoder().decode(JSONValue.self, from: data)
        } catch {
            logError("JSON parse error: \(error.localizedDescription)")
            return encodeJSON(errorResponse(id: .null, code: -32700, message: "Parse error"))
        }

        guard let object = decoded.objectValue else {
            return encodeJSON(errorResponse(id: .null, code: -32600, message: "Invalid Request"))
        }

        if object["method"] == nil, let id = object["id"] {
            resolvePendingOutgoing(id: id, message: object)
            return nil
        }

        let id = object["id"]
        guard let method = object["method"]?.stringValue else {
            if let id {
                return encodeJSON(errorResponse(id: id, code: -32600, message: "Invalid Request: missing method"))
            }
            return nil
        }

        let params = object["params"]?.objectValue ?? [:]
        let responseObject = await handleMessage(id: id, method: method, params: params)
        return responseObject.flatMap(encodeJSON)
    }

    private func currentSessionAndContext() -> (AgentSessionIdentity, MCPSessionContext) {
        let (currentSession, supportsRoots) = stateLock.withLock { (session, clientSupportsRoots) }
        let context = MCPSessionContext(
            clientSupportsRoots: supportsRoots,
            requestRoots: { [weak self] in
                guard let self else { return [] }
                return await self.requestClientRoots()
            }
        )
        return (currentSession, context)
    }

    private func handleMessage(
        id: JSONValue?,
        method: String,
        params: [String: JSONValue]
    ) async -> JSONValue? {
        switch method {
        case "initialize":
            let requestedVersion = params["protocolVersion"]?.stringValue
            let negotiatedVersion = requestedVersion.flatMap {
                Self.supportedProtocolVersions.contains($0) ? $0 : nil
            } ?? Self.latestProtocolVersion
            let clientName = params["clientInfo"]?.objectValue?["name"]?.stringValue
            let supportsRoots = params["capabilities"]?.objectValue?["roots"] != nil
            let newSession = AgentSessionIdentity.make(clientName: clientName, date: now(), timeZone: timeZone)
            stateLock.withLock {
                session = newSession
                clientSupportsRoots = supportsRoots
            }

            guard let id else { return nil }
            return successResponse(id: id, result: .object([
                "protocolVersion": .string(negotiatedVersion),
                "capabilities": .object([
                    "tools": .object([:])
                ]),
                "serverInfo": .object([
                    "name": .string("commit-plus"),
                    "version": .string(serverVersion)
                ])
            ]))

        case "notifications/initialized":
            let (currentSession, context) = currentSessionAndContext()
            await backend.didInitialize(session: currentSession, context: context)
            guard let id else { return nil }
            return successResponse(id: id, result: .object([:]))

        case "ping":
            guard let id else { return nil }
            return successResponse(id: id, result: .object([:]))

        case "tools/list":
            guard let id else { return nil }
            return successResponse(id: id, result: .object([
                "tools": .array(MCPToolDefinitions.all)
            ]))

        case "tools/call":
            guard let id else { return nil }
            guard let toolName = params["name"]?.stringValue, !toolName.isEmpty else {
                return errorResponse(id: id, code: -32602, message: "Invalid params: missing tool name")
            }
            let arguments: [String: JSONValue]
            if let rawArguments = params["arguments"] {
                guard let object = rawArguments.objectValue else {
                    return errorResponse(id: id, code: -32602, message: "Invalid params: arguments must be an object")
                }
                arguments = object
            } else {
                arguments = [:]
            }
            let (currentSession, context) = currentSessionAndContext()
            let result = await backend.callTool(
                name: toolName,
                arguments: arguments,
                session: currentSession,
                context: context
            )
            return successResponse(id: id, result: .object([
                "content": .array([
                    .object([
                        "type": .string("text"),
                        "text": .string(result.text)
                    ])
                ]),
                "structuredContent": .object(result.structured),
                "isError": .bool(result.isError)
            ]))

        default:
            // Per JSON-RPC 2.0, notifications (messages without an id) receive no response.
            guard let id else { return nil }
            return errorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Server-to-Client Requests

    private func requestClientRoots() async -> [URL] {
        guard let result = await sendServerRequest(method: "roots/list", params: nil),
              let roots = result.objectValue?["roots"]?.arrayValue else {
            return []
        }
        var urls: [URL] = []
        for entry in roots {
            guard let uri = entry.objectValue?["uri"]?.stringValue,
                  let url = URL(string: uri),
                  url.isFileURL else { continue }
            urls.append(url.standardizedFileURL)
        }
        return urls
    }

    private func sendServerRequest(method: String, params: [String: JSONValue]?) async -> JSONValue? {
        let requestID: String? = stateLock.withLock {
            guard !inputClosed else { return nil }
            let id = "commit-plus-\(nextOutgoingID)"
            nextOutgoingID += 1
            return id
        }
        guard let requestID else { return nil }

        var payloadObject: [String: JSONValue] = [
            "jsonrpc": .string("2.0"),
            "id": .string(requestID),
            "method": .string(method)
        ]
        if let params {
            payloadObject["params"] = .object(params)
        }
        guard let encoded = encodeJSON(.object(payloadObject)) else { return nil }

        let timeout = rootsTimeout
        return await withCheckedContinuation { continuation in
            let registered: Bool = stateLock.withLock {
                guard !inputClosed else { return false }
                pendingOutgoing[requestID] = continuation
                return true
            }
            guard registered else {
                continuation.resume(returning: nil)
                return
            }

            Task {
                await self.writeLine(encoded)
            }
            Task {
                try? await Task.sleep(for: timeout)
                let timedOut = self.stateLock.withLock { self.pendingOutgoing.removeValue(forKey: requestID) }
                timedOut?.resume(returning: nil)
            }
        }
    }

    private func resolvePendingOutgoing(id: JSONValue, message: [String: JSONValue]) {
        let key: String?
        switch id {
        case .string(let s): key = s
        case .integer(let n): key = String(n)
        default: key = nil
        }
        guard let key else { return }
        let continuation = stateLock.withLock { pendingOutgoing.removeValue(forKey: key) }
        guard let continuation else { return }
        if message["error"] != nil {
            continuation.resume(returning: nil)
        } else {
            continuation.resume(returning: message["result"])
        }
    }

    private func failAllPendingOutgoing() {
        let pending: [CheckedContinuation<JSONValue?, Never>] = stateLock.withLock {
            inputClosed = true
            let all = Array(pendingOutgoing.values)
            pendingOutgoing.removeAll()
            return all
        }
        for continuation in pending {
            continuation.resume(returning: nil)
        }
    }

    private func successResponse(id: JSONValue, result: JSONValue) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "result": result
        ])
    }

    private func errorResponse(id: JSONValue, code: Int64, message: String) -> JSONValue {
        .object([
            "jsonrpc": .string("2.0"),
            "id": id,
            "error": .object([
                "code": .integer(code),
                "message": .string(AgentOutputRedactor.redact(message))
            ])
        ])
    }

    private func encodeJSON(_ value: JSONValue) -> String? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(value) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    /// Reads newline-delimited lines from stdin off the cooperative thread pool.
    static func makeStandardInputReader() -> @Sendable () async -> String? {
        let state = StandardInputLineReader()
        return {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(returning: state.nextLine())
                }
            }
        }
    }

    static func makeStandardOutputWriter() -> @Sendable (String) async -> Void {
        let lock = NSLock()
        return { line in
            let data = Data((line + "\n").utf8)
            lock.withLock {
                FileHandle.standardOutput.write(data)
            }
        }
    }
}

private final class StandardInputLineReader: @unchecked Sendable {
    private var buffer = Data()
    private var reachedEOF = false

    func nextLine() -> String? {
        while true {
            if let newlineIndex = buffer.firstIndex(of: 0x0A) {
                var lineData = buffer[buffer.startIndex..<newlineIndex]
                if lineData.last == 0x0D {
                    lineData = lineData.dropLast()
                }
                buffer.removeSubrange(buffer.startIndex...newlineIndex)
                return String(decoding: lineData, as: UTF8.self)
            }
            if reachedEOF {
                guard !buffer.isEmpty else { return nil }
                let remaining = buffer
                buffer.removeAll(keepingCapacity: false)
                return String(decoding: remaining, as: UTF8.self)
            }
            var chunk = [UInt8](repeating: 0, count: 4096)
            let count = Darwin.read(STDIN_FILENO, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
            } else if count == 0 {
                reachedEOF = true
            } else if errno == EINTR {
                continue
            } else {
                reachedEOF = true
            }
        }
    }
}
