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
import os

actor RepositoryAIAgentHarness {
    /// The tool results gathered so far and the answer as written up to now.
    /// An empty answer withdraws what was shown.
    typealias AnswerProgress = @Sendable ([RepositoryAIAgentToolResult], String) async -> Void

    private let commandExecutor: any RepositoryAIGitCommandExecuting
    private let stateProvider: any RepositoryAIRepositoryStateProviding
    private let mutationContextProvider: (any RepositoryAIMutationContextProviding)?
    private let remoteOperationContextProvider: (any RepositoryAIRemoteOperationContextProviding)?
    private let maximumToolCalls: Int
    private let commandTimeout: Duration
    private let requestTimeout: Duration

    init() {
        self.init(
            commandExecutor: RepositoryAIGitCommandExecutor(),
            stateProvider: RepositoryAIRepositoryStateProvider(),
            mutationContextProvider: RepositoryAIMutationContextProvider(),
            remoteOperationContextProvider: RepositoryAIRemoteOperationContextProvider()
        )
    }

    init(
        commandExecutor: any RepositoryAIGitCommandExecuting,
        stateProvider: any RepositoryAIRepositoryStateProviding,
        mutationContextProvider: (any RepositoryAIMutationContextProviding)? = nil,
        remoteOperationContextProvider: (any RepositoryAIRemoteOperationContextProviding)? = nil,
        maximumToolCalls: Int = 10,
        commandTimeout: Duration = .seconds(20),
        requestTimeout: Duration = .seconds(90)
    ) {
        self.commandExecutor = commandExecutor
        self.stateProvider = stateProvider
        self.mutationContextProvider = mutationContextProvider
        self.remoteOperationContextProvider = remoteOperationContextProvider
        self.maximumToolCalls = maximumToolCalls
        self.commandTimeout = commandTimeout
        self.requestTimeout = requestTimeout
    }

    func answer(
        question: String,
        repositoryURL: URL,
        branchName: String?,
        conversation: [RepositoryAIMessage] = [],
        allowsBuiltInWorkflows: Bool = true,
        provider: any CommitMessageAIProvider,
        onAnswerProgress: AnswerProgress? = nil
    ) async throws -> RepositoryAIAgentRunResult {
        try await withThrowingTaskGroup(of: RepositoryAIAgentRunResult.self) { group in
            group.addTask {
                try await self.answerWithinDeadline(
                    question: question,
                    repositoryURL: repositoryURL,
                    branchName: branchName,
                    conversation: conversation,
                    allowsBuiltInWorkflows: allowsBuiltInWorkflows,
                    provider: provider,
                    onAnswerProgress: onAnswerProgress
                )
            }
            group.addTask {
                try await Task.sleep(for: self.requestTimeout)
                throw RepositoryAIAgentError.requestTimedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw RepositoryAIAgentError.requestTimedOut
            }
            return result
        }
    }

    private func answerWithinDeadline(
        question: String,
        repositoryURL: URL,
        branchName: String?,
        conversation: [RepositoryAIMessage],
        allowsBuiltInWorkflows: Bool = true,
        provider: any CommitMessageAIProvider,
        onAnswerProgress: AnswerProgress?
    ) async throws -> RepositoryAIAgentRunResult {
        let initialState = try await stateProvider.state(in: repositoryURL)
        // Mutation planning is additive. If its richer bounded snapshot cannot
        // be built, existing read-only Repository AI queries must still work.
        let mutationContext = try? await mutationContextProvider?.context(in: repositoryURL)
        let remoteOperationContext = try? await remoteOperationContextProvider?.context(in: repositoryURL)
        var results = [RepositoryAIAgentToolResult]()
        var isFirstTurn = true

        while true {
            try Task.checkCancellation()
            let turnRequest = RepositoryAIAgentRequest(
                repositoryName: repositoryURL.lastPathComponent,
                branchName: branchName,
                question: question,
                conversation: conversation,
                previousToolResults: results,
                isFirstTurn: isFirstTurn,
                allowsBuiltInWorkflows: allowsBuiltInWorkflows,
                mutationContext: mutationContext,
                remoteOperationContext: remoteOperationContext
            )
            let turn: RepositoryAIAgentTurn
            // Only an answer backed by Git evidence can be accepted, so only that is shown early.
            if let onAnswerProgress, results.contains(where: { $0.commandResult.succeeded }) {
                let evidence = results
                let written = OSAllocatedUnfairLock(initialState: "")
                turn = try await provider.generateRepositoryAgentTurn(
                    request: turnRequest,
                    onTextDelta: { delta in
                        let text = written.withLock { text in
                            text += delta
                            return text
                        }
                        await onAnswerProgress(evidence, text)
                    }
                )
                // Text ahead of another tool call was not the answer.
                if !turn.toolCalls.isEmpty {
                    await onAnswerProgress(evidence, "")
                }
            } else {
                turn = try await provider.generateRepositoryAgentTurn(request: turnRequest)
            }
            try Task.checkCancellation()
            isFirstTurn = false

            guard results.count + turn.toolCalls.count <= maximumToolCalls else {
                throw RepositoryAIAgentError.tooManyToolCalls
            }

            if turn.toolCalls.isEmpty {
                let answer = turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !answer.isEmpty else { throw RepositoryAIAgentError.emptyResponse }
                guard results.contains(where: { $0.commandResult.succeeded }) else {
                    throw RepositoryAIAgentError.noRepositoryEvidence
                }
                let finalState = try await stateProvider.state(in: repositoryURL)
                guard initialState == finalState else {
                    throw RepositoryAIAgentError.repositoryChanged
                }
                return RepositoryAIAgentRunResult(answer: answer, toolResults: results)
            }

            let quickActions = turn.toolCalls.compactMap { RepositoryAIQuickAction(rawValue: $0.name) }
            if !quickActions.isEmpty {
                guard allowsBuiltInWorkflows else { throw RepositoryAIAgentError.workflowAccessDenied }
                guard results.isEmpty,
                      turn.toolCalls.count == 1,
                      let quickAction = quickActions.first else {
                    throw RepositoryAIAgentError.invalidQuickActionSelection
                }
                return RepositoryAIAgentRunResult(
                    answer: "",
                    toolResults: [],
                    quickAction: quickAction
                )
            }

            let mutationCalls = turn.toolCalls.filter {
                RepositoryAIMutationProposalDecoder.mutationToolNames.contains($0.name)
            }
            if !mutationCalls.isEmpty {
                guard results.isEmpty,
                      turn.toolCalls.count == 1,
                      let toolCall = mutationCalls.first,
                      let mutationContext else {
                    throw RepositoryAIAgentError.invalidMutationSelection
                }
                switch try RepositoryAIMutationProposalDecoder.decode(
                    toolCall: toolCall,
                    context: mutationContext
                ) {
                case .workflow(let workflow):
                    return RepositoryAIAgentRunResult(
                        answer: "",
                        toolResults: [],
                        mutationWorkflow: workflow
                    )
                case .unsupported(let reason):
                    return RepositoryAIAgentRunResult(
                        answer: "Rejected — \(reason)",
                        toolResults: []
                    )
                case .proposal(let proposal):
                    return RepositoryAIAgentRunResult(
                        answer: "",
                        toolResults: [],
                        mutation: try RepositoryAIMutationPolicy.validate(
                            proposal,
                            context: mutationContext
                        )
                    )
                }
            }

            let remoteOperationCalls = turn.toolCalls.filter {
                RepositoryAIRemoteOperationProposalDecoder.toolNames.contains($0.name)
            }
            if !remoteOperationCalls.isEmpty {
                guard results.isEmpty,
                      turn.toolCalls.count == 1,
                      let toolCall = remoteOperationCalls.first,
                      let remoteOperationContext else {
                    throw RepositoryAIAgentError.invalidRemoteOperationSelection
                }
                guard let operation = try RepositoryAIRemoteOperationProposalDecoder.decode(toolCall) else {
                    throw RepositoryAIAgentError.invalidRemoteOperationSelection
                }
                return RepositoryAIAgentRunResult(
                    answer: "",
                    toolResults: [],
                    remoteOperation: try RepositoryAIRemoteOperationPolicy.validate(
                        operation,
                        context: remoteOperationContext
                    )
                )
            }

            for toolCall in turn.toolCalls {
                guard toolCall.name == RepositoryAIAgentToolSchema.executeGitName else {
                    throw RepositoryAIAgentError.unsupportedTool(toolCall.name)
                }
                let result = try await executeWithTimeout(
                    toolCall.arguments,
                    repositoryURL: repositoryURL,
                    outputCharacterLimit: max(
                        800,
                        (provider.descriptor.inputCharacterBudget - 3_000) / maximumToolCalls
                    )
                )
                results.append(RepositoryAIAgentToolResult(
                    toolCall: toolCall,
                    commandResult: result
                ))
            }
        }
    }

    private func executeWithTimeout(
        _ arguments: [String],
        repositoryURL: URL,
        outputCharacterLimit: Int
    ) async throws -> RepositoryAIGitCommandResult {
        try await withThrowingTaskGroup(of: RepositoryAIGitCommandResult.self) { group in
            group.addTask {
                try await self.commandExecutor.execute(
                    arguments: arguments,
                    in: repositoryURL,
                    outputCharacterLimit: outputCharacterLimit
                )
            }
            group.addTask {
                try await Task.sleep(for: self.commandTimeout)
                throw RepositoryAIAgentError.commandTimedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw RepositoryAIAgentError.commandTimedOut
            }
            return result
        }
    }
}
