// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated enum JSONValue: Codable, Equatable, Hashable, Sendable {
    case null
    case bool(Bool)
    case integer(Int64)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let bool = try? container.decode(Bool.self) {
            self = .bool(bool)
        } else if let integer = try? container.decode(Int64.self) {
            self = .integer(integer)
        } else if let number = try? container.decode(Double.self) {
            self = .number(number)
        } else if let string = try? container.decode(String.self) {
            self = .string(string)
        } else if let array = try? container.decode([JSONValue].self) {
            self = .array(array)
        } else if let object = try? container.decode([String: JSONValue].self) {
            self = .object(object)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null:
            try container.encodeNil()
        case .bool(let value):
            try container.encode(value)
        case .integer(let value):
            try container.encode(value)
        case .number(let value):
            try container.encode(value)
        case .string(let value):
            try container.encode(value)
        case .array(let value):
            try container.encode(value)
        case .object(let value):
            try container.encode(value)
        }
    }

    var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    var intValue: Int? {
        switch self {
        case .integer(let value): return Int(value)
        case .number(let value) where value.rounded() == value && value >= Double(Int.min) && value <= Double(Int.max):
            return Int(value)
        default:
            return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let value) = self { return value }
        return nil
    }
}

nonisolated struct AgentSessionIdentity: Codable, Equatable, Hashable, Sendable {
    let id: String
    let displayName: String
    let label: String

    static func make(
        id: String = UUID().uuidString,
        clientName: String?,
        date: Date = Date(),
        timeZone: TimeZone = .current
    ) -> AgentSessionIdentity {
        let displayName = Self.displayName(for: clientName)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "HH:mm"
        let timeString = formatter.string(from: date)
        return AgentSessionIdentity(
            id: id,
            displayName: displayName,
            label: "\(displayName) session \(timeString)"
        )
    }

    static func displayName(for rawClientName: String?) -> String {
        guard let rawClientName else { return "Agent" }
        let trimmed = rawClientName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Agent" }

        let lowered = trimmed.lowercased()
        if lowered == "claude-code" || lowered == "claude code" || lowered.hasPrefix("claude-code-") {
            return "Claude Code"
        }
        if lowered == "codex" || lowered == "codex-mcp-client" || lowered.hasPrefix("codex") {
            return "Codex"
        }

        // Keep printable non-control characters, collapse internal whitespace, cap at 40 chars.
        var cleaned = ""
        var previousWasSpace = false
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                if !previousWasSpace && !cleaned.isEmpty {
                    cleaned.append(" ")
                    previousWasSpace = true
                }
            } else if CharacterSet.whitespaces.contains(scalar) {
                if !previousWasSpace && !cleaned.isEmpty {
                    cleaned.append(" ")
                    previousWasSpace = true
                }
            } else {
                cleaned.unicodeScalars.append(scalar)
                previousWasSpace = false
            }
        }
        let result = cleaned.trimmingCharacters(in: .whitespaces)
        guard !result.isEmpty else { return "Agent" }
        return result.count <= 40 ? result : String(result.prefix(40))
    }
}

nonisolated enum AgentToolKind: String, Codable, Equatable, Sendable {
    case commit = "commit"
    case restoreCheckpoint = "restore_checkpoint"
    case undoLast = "undo_last"
    case checkpointsChanged = "checkpoints_changed"
}

nonisolated struct AgentRequest: Codable, Equatable, Sendable {
    let protocolVersion: Int
    let repositoryPath: String
    let session: AgentSessionIdentity
    let tool: AgentToolKind
    let message: String?
    let commitAll: Bool?
    let checkpointID: String?
    let paths: [String]?

    init(
        protocolVersion: Int = AgentChannelConstants.protocolVersion,
        repositoryPath: String,
        session: AgentSessionIdentity,
        tool: AgentToolKind,
        message: String? = nil,
        commitAll: Bool? = nil,
        checkpointID: String? = nil,
        paths: [String]? = nil
    ) {
        self.protocolVersion = protocolVersion
        self.repositoryPath = repositoryPath
        self.session = session
        self.tool = tool
        self.message = message
        self.commitAll = commitAll
        self.checkpointID = checkpointID
        self.paths = paths
    }
}

nonisolated struct AgentResponse: Codable, Equatable, Sendable {
    let ok: Bool
    let text: String
    let structured: [String: JSONValue]?
    let error: String?

    static func success(text: String, structured: [String: JSONValue]? = nil) -> AgentResponse {
        AgentResponse(ok: true, text: text, structured: structured, error: nil)
    }

    static func failure(_ message: String) -> AgentResponse {
        let safe = AgentOutputRedactor.redact(message)
        return AgentResponse(ok: false, text: safe, structured: ["error": .string(safe)], error: safe)
    }
}

nonisolated enum AgentChannelConstants {
    static let protocolVersion = 1
    static let maxMessageBytes = 1024 * 1024

    static func socketDirectoryURL(bundleIdentifier: String) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundleIdentifier, isDirectory: true)
            .appendingPathComponent("Agent", isDirectory: true)
    }

    static func socketURL(bundleIdentifier: String) -> URL {
        socketDirectoryURL(bundleIdentifier: bundleIdentifier)
            .appendingPathComponent("agent.sock", isDirectory: false)
    }
}

nonisolated enum AgentSettings {
    static let mcpServerEnabledKey = "mcpServerEnabled"
    static let agentChangesAllowedKey = "agentChangesAllowed"

    static func isMCPServerEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: mcpServerEnabledKey) as? Bool ?? true
    }

    static func setMCPServerEnabled(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: mcpServerEnabledKey)
    }

    static func isAgentChangesAllowed(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: agentChangesAllowedKey) as? Bool ?? true
    }

    static func setAgentChangesAllowed(_ allowed: Bool, in defaults: UserDefaults = .standard) {
        defaults.set(allowed, forKey: agentChangesAllowedKey)
    }
}

nonisolated enum AgentOutputRedactor {
    /// Scrubs credential-bearing URLs, Authorization headers, and token query/flag values
    /// so no credential ever leaks into MCP tool results or error messages.
    static func redact(_ text: String) -> String {
        var result = RepositoryActionAudit.redactedOutput(text)
        if result.range(of: "authorization", options: .caseInsensitive) != nil {
            result = result.replacing(#/(?i)(authorization\s*:\s*(?:bearer|basic|token)\s+)\S+/#) { match in
                "\(match.output.1)<redacted>"
            }
        }
        if result.contains("=") {
            result = result.replacing(#/(?i)((?:access_token|oauth_token|token|password|passwd|secret|api_key)=)[^\s&"'`]+/#) { match in
                "\(match.output.1)<redacted>"
            }
        }
        return result
    }
}
