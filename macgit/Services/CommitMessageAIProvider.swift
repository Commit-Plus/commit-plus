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

protocol CommitMessageAIProvider: Sendable {
    var descriptor: AIProviderDescriptor { get }
    var supportsRepositoryAgent: Bool { get }

    func availability() async -> AIProviderAvailability
    func generateCommitMessage(
        request: CommitMessageGenerationRequest
    ) async throws -> GeneratedCommitMessage
    func generateRepositoryResponse(
        request: RepositoryAIRequest
    ) async throws -> RepositoryAIAnswer
    func streamRepositoryResponse(
        request: RepositoryAIRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAnswer
    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest
    ) async throws -> RepositoryAIAgentTurn
    /// Like the above, also reporting the turn's `text` while it is being written.
    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAgentTurn
    func generateConflictResolution(
        request: ConflictAIResolutionRequest
    ) async throws -> ConflictAIResolutionResponse
}

extension CommitMessageAIProvider {
    var supportsRepositoryAgent: Bool { false }

    func generateRepositoryResponse(
        request: RepositoryAIRequest
    ) async throws -> RepositoryAIAnswer {
        throw CommitMessageGenerationError.providerNotImplemented
    }

    /// Providers without a native streaming endpoint still participate in the
    /// Repository AI rendering flow. They publish their completed response as
    /// one delta, while providers that support SSE override this method.
    func streamRepositoryResponse(
        request: RepositoryAIRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAnswer {
        let answer = try await generateRepositoryResponse(request: request)
        try Task.checkCancellation()
        await onTextDelta(answer.text)
        return answer
    }

    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest
    ) async throws -> RepositoryAIAgentTurn {
        throw CommitMessageGenerationError.providerNotImplemented
    }

    /// Providers without a streaming agent endpoint report nothing until the turn ends.
    func generateRepositoryAgentTurn(
        request: RepositoryAIAgentRequest,
        onTextDelta: @escaping @Sendable (String) async -> Void
    ) async throws -> RepositoryAIAgentTurn {
        try await generateRepositoryAgentTurn(request: request)
    }

    func generateConflictResolution(
        request: ConflictAIResolutionRequest
    ) async throws -> ConflictAIResolutionResponse {
        let snapshot = request.snapshot
        let context = try ConflictAIPrompt.context(
            for: snapshot,
            characterBudget: descriptor.inputCharacterBudget
        )
        let repositoryRequest = RepositoryAIRequest(
            repositoryName: snapshot.repositoryName,
            branchName: snapshot.branchName,
            question: ConflictAIPrompt.question,
            toolResult: RepositoryAIToolResult(
                toolName: "merge_conflict",
                title: "Conflict in \(snapshot.filePath)",
                fingerprint: snapshot.fingerprint,
                content: context,
                isTruncated: snapshot.isTruncated
            )
        )
        let answer = try await generateRepositoryResponse(request: repositoryRequest)
        return try ConflictAIResolutionResponse.decode(from: answer.text)
    }
}

struct PlaceholderCommitMessageAIProvider: CommitMessageAIProvider {
    let descriptor: AIProviderDescriptor

    func availability() async -> AIProviderAvailability {
        .comingSoon
    }

    func generateCommitMessage(
        request: CommitMessageGenerationRequest
    ) async throws -> GeneratedCommitMessage {
        throw CommitMessageGenerationError.providerNotImplemented
    }
}
