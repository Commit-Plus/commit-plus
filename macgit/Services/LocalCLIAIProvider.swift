// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation
import os

/// A coding-agent CLI the user installed and signed in to on this Mac.
enum LocalCLIKind: Sendable {
    case claude
    case codex

    init?(providerID: AIProviderID) {
        switch providerID {
        case .claudeCLI: self = .claude
        case .codexCLI: self = .codex
        default: return nil
        }
    }

    var executableName: String {
        switch self {
        case .claude: "claude"
        case .codex: "codex"
        }
    }

    var providerID: AIProviderID {
        switch self {
        case .claude: .claudeCLI
        case .codex: .codexCLI
        }
    }

    var displayName: String {
        switch self {
        case .claude: "Claude CLI"
        case .codex: "Codex CLI"
        }
    }

    var statusArguments: [String] {
        switch self {
        case .claude: ["auth", "status"]
        case .codex: ["login", "status"]
        }
    }

    var notInstalledReason: String {
        "\(displayName) is not installed on this Mac."
    }

    var signedOutReason: String {
        switch self {
        case .claude: "Claude CLI is not signed in. Run claude auth login in Terminal."
        case .codex: "Codex CLI is not signed in. Run codex login in Terminal."
        }
    }

    /// Short state for the provider menu, which has no room for the full reason.
    func menuStatus(for availability: AIProviderAvailability) -> String {
        guard case .unavailable(let reason) = availability else { return "CLI default model" }
        return reason == signedOutReason ? "Not signed in" : "Not installed"
    }
}

/// Uses the CLI only as a text model. It runs in an empty scratch directory with
/// its tools turned off, so it cannot read or change the repository; Commit+ reads
/// Git data and executes agent tool calls itself, under the usual policies.
/// The CLI keeps its own sign-in: Commit+ never reads its credentials.
struct LocalCLIAIProvider: CommitMessageAIProvider {
    let kind: LocalCLIKind
    let runner: any LocalCLIRunning
    let modelStore: any AIProviderModelStore
    var timeout: Duration = .seconds(180)

    var descriptor: AIProviderDescriptor {
        AIProviderDescriptor(
            id: kind.providerID,
            displayName: kind.displayName,
            systemImage: "terminal",
            detail: "Uses the \(kind.executableName) command installed on this Mac and its own sign-in.",
            dataProcessing: .cloud,
            billing: .localCLI,
            requiresProToConfigureAPIKey: true,
            defaultModel: nil,
            inputCharacterBudget: 12_000,
            isImplemented: true
        )
    }

    var supportsRepositoryAgent: Bool { true }

    func availability() async -> AIProviderAvailability {
        guard let executableURL = runner.executableURL(named: kind.executableName) else {
            return .unavailable(kind.notInstalledReason)
        }
        do {
            let result = try await withScratchDirectory { directory in
                try await runner.run(
                    executableURL: executableURL,
                    arguments: kind.statusArguments,
                    input: "",
                    directory: directory,
                    timeout: .seconds(15)
                )
            }
            return result.status == 0 ? .available : .unavailable(kind.signedOutReason)
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    /// The models this CLI offers, or an empty list when it cannot say.
    func availableModels() async -> [AIProviderModelOption] {
        guard let executableURL = runner.executableURL(named: kind.executableName) else { return [] }
        let arguments: [String]
        let input: String
        switch kind {
        case .claude:
            arguments = [
                "-p", "--safe-mode", "--tools", "", "--strict-mcp-config", "--no-session-persistence",
                "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            ]
            input = LocalCLIModelList.claudeRequest
        case .codex:
            arguments = ["debug", "models"]
            input = ""
        }
        let result = try? await withScratchDirectory { directory in
            try await runner.run(
                executableURL: executableURL,
                arguments: arguments,
                input: input,
                directory: directory,
                timeout: .seconds(30)
            )
        }
        guard let result, result.status == 0 else { return [] }
        return switch kind {
        case .claude: LocalCLIModelList.claudeModels(from: result.standardOutput)
        case .codex: LocalCLIModelList.codexModels(from: result.standardOutput)
        }
    }

    func generateCommitMessage(
        request: CommitMessageGenerationRequest
    ) async throws -> GeneratedCommitMessage {
        let text = try await complete(
            instructions: CloudCommitMessagePrompt.jsonInstructions,
            prompt: CloudCommitMessagePrompt.userPrompt(for: request),
            schema: CloudCommitMessagePrompt.responseSchema
        )
        return try CloudCommitMessageResponse.decode(from: text).formatted()
    }

    func generateRepositoryResponse(request: RepositoryAIRequest) async throws -> RepositoryAIAnswer {
        let text = try await complete(
            instructions: RepositoryAIPrompt.instructions(for: request),
            prompt: RepositoryAIPrompt.userPrompt(for: request)
        )
        return try RepositoryAIAnswerDecoder.decodeProviderText(
            text,
            requiresStructuredResponse: request.requiresStructuredResponse
        )
    }

    /// Claude Code reports text as it is generated. Codex only reports finished
    /// messages, and a structured answer is not readable until it is complete.
    func streamRepositoryResponse(
        request: RepositoryAIRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAnswer {
        guard kind == .claude, !request.requiresStructuredResponse else {
            let answer = try await generateRepositoryResponse(request: request)
            try Task.checkCancellation()
            await onTextDelta(answer.text)
            return answer
        }
        let text = try await complete(
            instructions: RepositoryAIPrompt.instructions(for: request),
            prompt: RepositoryAIPrompt.userPrompt(for: request),
            onTextDelta: onTextDelta
        )
        return try RepositoryAIAnswerDecoder.decodeProviderText(text)
    }

    func generateConflictResolution(
        request: ConflictAIResolutionRequest
    ) async throws -> ConflictAIResolutionResponse {
        let text = try await complete(
            instructions: ConflictAIPrompt.instructions,
            prompt: try ConflictAIPrompt.context(
                for: request.snapshot,
                characterBudget: descriptor.inputCharacterBudget
            ),
            schema: ConflictAIPrompt.responseSchema
        )
        return try ConflictAIResolutionResponse.decode(from: text)
    }

    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest
    ) async throws -> RepositoryAIAgentTurn {
        try await agentTurn(request, onTextDelta: nil)
    }

    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAgentTurn {
        try await agentTurn(request, onTextDelta: kind == .claude ? onTextDelta : nil)
    }

    private func agentTurn(
        _ request: RepositoryAIAgentRequest,
        onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> RepositoryAIAgentTurn {
        let declarations = RepositoryAIAgentToolSchema.declarations(
            includingQuickActions: request.isFirstTurn,
            allowsBuiltInWorkflows: request.allowsBuiltInWorkflows,
            mutationContext: request.mutationContext,
            remoteOperationContext: request.remoteOperationContext
        )
        let toolList = String(
            decoding: try JSONSerialization.data(withJSONObject: declarations, options: [.sortedKeys]),
            as: UTF8.self
        )
        let instructions = """
            \(RepositoryAIPrompt.agentInstructions)

            You have no tools of your own. Commit+ runs the tools listed below for you. \
            Reply with JSON holding `text` and `toolCalls`. To use a tool, add its `name` and \
            `arguments` to `toolCalls`; Commit+ sends the results in the next request. To give \
            your final answer, put it in `text` as Markdown and leave `toolCalls` empty. \
            When you use a tool, leave `text` empty.
            \(request.isFirstTurn ? "This reply must contain at least one tool call." : "")

            Tools:
            \(toolList)
            """
        let schema: [String: Any] = [
            "type": "object",
            "additionalProperties": false,
            "properties": [
                "text": ["type": "string"],
                "toolCalls": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "additionalProperties": false,
                        "properties": [
                            "name": ["type": "string", "enum": declarations.compactMap { $0["name"] as? String }],
                            "arguments": ["type": "array", "items": ["type": "string"]],
                        ],
                        "required": ["name", "arguments"],
                    ],
                ],
            ],
            "required": ["text", "toolCalls"],
        ]
        let text = try await complete(
            instructions: instructions,
            prompt: RepositoryAIPrompt.agentPrompt(for: request),
            schema: schema,
            onTextDelta: onTextDelta
        )
        guard let turn = try? JSONDecoder().decode(AgentTurn.self, from: Data(text.utf8)) else {
            throw RepositoryAIError.invalidResponse("\(kind.displayName) did not return a usable Git tool response.")
        }
        let toolCalls = try turn.toolCalls.map { call in
            guard let arguments = RepositoryAIAgentToolSchema.arguments(
                forToolNamed: call.name,
                suppliedArguments: call.arguments
            ) else {
                throw RepositoryAIError.invalidResponse("\(kind.displayName) returned an invalid Git tool call.")
            }
            return RepositoryAIAgentToolCall(id: UUID().uuidString, name: call.name, arguments: arguments)
        }
        return RepositoryAIAgentTurn(text: turn.text, toolCalls: toolCalls)
    }

    private struct AgentTurn: Decodable {
        struct Call: Decodable {
            let name: String
            let arguments: [String]
        }

        let text: String
        let toolCalls: [Call]
    }

    // MARK: Running the CLI

    /// Codex features that give the model a tool. `--disable` rejects names the
    /// installed version does not know, so a mismatch fails instead of running
    /// with a tool left on.
    private static let disabledCodexFeatures = [
        "shell_tool", "unified_exec", "code_mode_host", "apps", "plugins", "remote_plugin",
        "multi_agent", "hooks", "browser_use", "browser_use_external", "computer_use",
        "in_app_browser", "image_generation", "view_image", "tool_suggest", "goals", "sleep_tool",
    ]

    private func complete(
        instructions: String,
        prompt: String,
        schema: [String: Any]? = nil,
        onTextDelta: (@Sendable (String) async -> Void)? = nil
    ) async throws -> String {
        guard let executableURL = runner.executableURL(named: kind.executableName) else {
            throw CommitMessageGenerationError.providerUnavailable(kind.notInstalledReason)
        }
        let instructions = """
            \(instructions)

            Ignore any notes about your own environment, working directory or tools: they do not \
            describe the user's repository. Rely only on what this request contains.
            """
        let schemaData = try schema.map { try JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
        return try await withScratchDirectory { directory in
            switch kind {
            case .claude:
                try await completeWithClaude(executableURL, instructions, prompt, schemaData, directory, onTextDelta)
            case .codex:
                try await completeWithCodex(executableURL, instructions, prompt, schemaData, directory)
            }
        }
    }

    private func completeWithClaude(
        _ executableURL: URL,
        _ instructions: String,
        _ prompt: String,
        _ schema: Data?,
        _ directory: URL,
        _ onTextDelta: (@Sendable (String) async -> Void)?
    ) async throws -> String {
        var arguments = [
            "-p",
            "--safe-mode",
            "--tools", "",
            "--strict-mcp-config",
            "--disable-slash-commands",
            "--no-session-persistence",
            "--system-prompt", instructions,
        ]
        arguments += onTextDelta == nil
            ? ["--output-format", "json"]
            : ["--output-format", "stream-json", "--verbose", "--include-partial-messages"]
        if let schema {
            arguments += ["--json-schema", String(decoding: schema, as: UTF8.self)]
        }
        if let model = modelStore.customModel(for: kind.providerID) {
            arguments += ["--model", model]
        }
        if !modelStore.isThinkingEnabled {
            arguments += ["--effort", "low"]
        }
        let result: LocalCLIResult
        let response: [String: Any]?
        if let onTextDelta {
            let answerText = OSAllocatedUnfairLock(initialState: StreamedJSONText())
            result = try await runner.run(
                executableURL: executableURL,
                arguments: arguments,
                input: prompt,
                directory: directory,
                timeout: timeout,
                onOutputLine: { line in
                    if schema == nil {
                        if let delta = Self.claudeDelta("text_delta", field: "text", in: line) {
                            await onTextDelta(delta)
                        }
                    } else if let fragment = Self.claudeDelta("input_json_delta", field: "partial_json", in: line) {
                        // With a schema the answer arrives as the JSON of a structured reply.
                        let delta = answerText.withLock { $0.append(fragment) }
                        if !delta.isEmpty {
                            await onTextDelta(delta)
                        }
                    }
                }
            )
            // The last line of the stream carries the outcome.
            response = result.standardOutput.split(separator: UInt8(ascii: "\n"))
                .reversed()
                .lazy
                .compactMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                .first { $0["type"] as? String == "result" }
        } else {
            result = try await runner.run(
                executableURL: executableURL,
                arguments: arguments,
                input: prompt,
                directory: directory,
                timeout: timeout
            )
            let payload = try? JSONSerialization.jsonObject(with: result.standardOutput)
            response = (payload as? [String: Any]) ?? (payload as? [[String: Any]])?.last
        }
        let isError = response?["is_error"] as? Bool ?? false
        guard result.status == 0, !isError else {
            throw failure(result, message: response?["result"] as? String)
        }
        if schema != nil, let structured = response?["structured_output"] as? [String: Any] {
            return String(decoding: try JSONSerialization.data(withJSONObject: structured), as: UTF8.self)
        }
        guard let text = response?["result"] as? String, !text.isEmpty else {
            throw CommitMessageGenerationError.invalidResponse
        }
        return text
    }

    private static func claudeDelta(_ type: String, field: String, in line: Data) -> String? {
        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              message["type"] as? String == "stream_event",
              let event = message["event"] as? [String: Any],
              event["type"] as? String == "content_block_delta",
              let delta = event["delta"] as? [String: Any],
              delta["type"] as? String == type else { return nil }
        return delta[field] as? String
    }

    private func completeWithCodex(
        _ executableURL: URL,
        _ instructions: String,
        _ prompt: String,
        _ schema: Data?,
        _ directory: URL
    ) async throws -> String {
        let answerURL = directory.appendingPathComponent("answer")
        var arguments = [
            "exec",
            "--sandbox", "read-only",
            "--skip-git-repo-check",
            "--ephemeral",
            "--ignore-user-config",
            "--ignore-rules",
            "--color", "never",
            "-c", "web_search=\"disabled\"",
        ]
        arguments += Self.disabledCodexFeatures.flatMap { ["--disable", $0] }
        if let schema {
            let schemaURL = directory.appendingPathComponent("schema.json")
            try schema.write(to: schemaURL)
            arguments += ["--output-schema", schemaURL.path]
        }
        if let model = modelStore.customModel(for: kind.providerID) {
            arguments += ["--model", model]
        }
        if !modelStore.isThinkingEnabled {
            arguments += ["-c", "model_reasoning_effort=\"low\""]
        }
        arguments += ["--output-last-message", answerURL.path, "-"]
        let result = try await runner.run(
            executableURL: executableURL,
            arguments: arguments,
            input: "\(instructions)\n\n\(prompt)",
            directory: directory,
            timeout: timeout
        )
        guard result.status == 0 else { throw failure(result, message: nil) }
        guard let text = try? String(contentsOf: answerURL, encoding: .utf8), !text.isEmpty else {
            throw CommitMessageGenerationError.invalidResponse
        }
        return text
    }

    /// The CLI's own last line of output explains usage limits, expired sign-ins and
    /// outdated versions better than a generic message.
    private func failure(_ result: LocalCLIResult, message: String?) -> CommitMessageGenerationError {
        let detail = message ?? String(decoding: result.standardError, as: UTF8.self)
            .split(whereSeparator: \.isNewline)
            .last
            .map(String.init)
        let summary = detail.map { String($0.prefix(300)) } ?? "Exit code \(result.status)."
        return .providerRequestFailed("\(kind.displayName) failed: \(summary)")
    }

    private func withScratchDirectory<Value: Sendable>(
        _ body: (URL) async throws -> Value
    ) async throws -> Value {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("commitplus-ai-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        return try await body(directory)
    }
}
