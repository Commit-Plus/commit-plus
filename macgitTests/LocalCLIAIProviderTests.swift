// SPDX-License-Identifier: AGPL-3.0-or-later
import XCTest
@testable import macgit

final class LocalCLIAIProviderTests: XCTestCase {
    func testMissingExecutableIsUnavailable() async {
        let provider = makeProvider(.claude, runner: StubCLIRunner(isInstalled: false))

        let availability = await provider.availability()

        XCTAssertEqual(availability, .unavailable("Claude CLI is not installed on this Mac."))
        XCTAssertEqual(LocalCLIKind.claude.menuStatus(for: availability), "Not installed")
    }

    func testFailedStatusCommandMeansSignedOut() async {
        let provider = makeProvider(.codex, runner: StubCLIRunner(status: 1))

        let availability = await provider.availability()

        XCTAssertEqual(LocalCLIKind.codex.menuStatus(for: availability), "Not signed in")
    }

    func testClaudeCommitMessageRunsWithoutTools() async throws {
        let runner = StubCLIRunner(
            output: #"{"is_error":false,"result":"","structured_output":{"type":"fix","subject":"Correct typo","body":""}}"#
        )

        let message = try await makeProvider(.claude, runner: runner).generateCommitMessage(request: commitRequest)

        XCTAssertEqual(message.subject, "fix: Correct typo")
        let arguments = runner.lastArguments
        XCTAssertEqual(arguments.firstIndex(of: "--tools").map { arguments[$0 + 1] }, "")
        XCTAssertTrue(arguments.contains("--safe-mode"))
        XCTAssertTrue(arguments.contains("--strict-mcp-config"))
        XCTAssertTrue(runner.lastInput.contains("README.md"))
    }

    func testCodexCommitMessageRunsReadOnlyWithShellDisabled() async throws {
        let runner = StubCLIRunner(answer: #"{"type":"docs","subject":"Update guide","body":""}"#)

        let message = try await makeProvider(.codex, runner: runner).generateCommitMessage(request: commitRequest)

        XCTAssertEqual(message.subject, "docs: Update guide")
        let arguments = runner.lastArguments
        XCTAssertEqual(arguments.firstIndex(of: "--sandbox").map { arguments[$0 + 1] }, "read-only")
        XCTAssertTrue(arguments.contains("shell_tool"))
        XCTAssertTrue(arguments.contains("--ignore-user-config"))
    }

    func testAgentTurnDecodesToolCalls() async throws {
        let runner = StubCLIRunner(
            answer: #"{"text":"","toolCalls":[{"name":"execute_git","arguments":["status","--short"]}]}"#
        )

        let turn = try await makeProvider(.codex, runner: runner).generateRepositoryAgentTurn(
            request: RepositoryAIAgentRequest(
                repositoryName: "demo",
                branchName: "main",
                question: "What changed?",
                conversation: [],
                previousToolResults: [],
                isFirstTurn: true,
                allowsBuiltInWorkflows: false,
                mutationContext: nil,
                remoteOperationContext: nil
            )
        )

        XCTAssertEqual(turn.toolCalls.map(\.name), ["execute_git"])
        XCTAssertEqual(turn.toolCalls.first?.arguments, ["status", "--short"])
    }

    func testFailureReportsTheLastErrorLine() async {
        let runner = StubCLIRunner(status: 1, error: "warning\nusage limit reached\n")

        do {
            _ = try await makeProvider(.codex, runner: runner).generateCommitMessage(request: commitRequest)
            XCTFail("Expected a failure")
        } catch {
            XCTAssertEqual(error.localizedDescription, "Codex CLI failed: usage limit reached")
        }
    }

    func testProcessRunnerFeedsInputAndStopsOnTimeout() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let runner = ProcessLocalCLIRunner()
        let input = String(repeating: "x", count: 200_000)

        let result = try await runner.run(
            executableURL: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            input: input,
            directory: directory,
            timeout: .seconds(30)
        )
        XCTAssertEqual(result.standardOutput.count, input.utf8.count)

        do {
            _ = try await runner.run(
                executableURL: URL(fileURLWithPath: "/bin/sleep"),
                arguments: ["30"],
                input: "",
                directory: directory,
                timeout: .milliseconds(200)
            )
            XCTFail("Expected a timeout")
        } catch is LocalCLIError {}
    }

    private var commitRequest: CommitMessageGenerationRequest {
        CommitMessageGenerationRequest(
            repositoryName: "demo",
            branchName: "main",
            changeSource: .staged,
            changes: CommitChangeSnapshot(fingerprint: "1", context: "M README.md", isTruncated: false),
            recentCommitSubjects: []
        )
    }

    private func makeProvider(_ kind: LocalCLIKind, runner: StubCLIRunner) -> LocalCLIAIProvider {
        LocalCLIAIProvider(kind: kind, runner: runner, modelStore: UserDefaultsAIProviderModelStore())
    }
}

private final class StubCLIRunner: LocalCLIRunning, @unchecked Sendable {
    private let isInstalled: Bool
    private let status: Int32
    private let output: String
    private let error: String
    /// What the Codex stub writes to its `--output-last-message` file.
    private let answer: String
    private(set) var lastArguments: [String] = []
    private(set) var lastInput = ""

    init(isInstalled: Bool = true, status: Int32 = 0, output: String = "", error: String = "", answer: String = "") {
        self.isInstalled = isInstalled
        self.status = status
        self.output = output
        self.error = error
        self.answer = answer
    }

    func executableURL(named name: String) -> URL? {
        isInstalled ? URL(fileURLWithPath: "/usr/local/bin/\(name)") : nil
    }

    func run(
        executableURL: URL,
        arguments: [String],
        input: String,
        directory: URL,
        timeout: Duration
    ) async throws -> LocalCLIResult {
        lastArguments = arguments
        lastInput = input
        if let index = arguments.firstIndex(of: "--output-last-message"), !answer.isEmpty {
            try Data(answer.utf8).write(to: URL(fileURLWithPath: arguments[index + 1]))
        }
        return LocalCLIResult(status: status, standardOutput: Data(output.utf8), standardError: Data(error.utf8))
    }
}
