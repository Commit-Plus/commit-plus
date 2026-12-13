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

struct AIProviderRegistry: Sendable {
    let providers: [any CommitMessageAIProvider]

    var descriptors: [AIProviderDescriptor] {
        providers.map(\.descriptor)
    }

    func provider(for id: AIProviderID) -> (any CommitMessageAIProvider)? {
        providers.first { $0.descriptor.id == id }
    }

    static func live(
        credentialStore: any AIProviderCredentialStore = KeychainAIProviderCredentialStore(),
        modelStore: any AIProviderModelStore = UserDefaultsAIProviderModelStore(),
        httpClient: any AIProviderHTTPClient = URLSessionAIProviderHTTPClient(),
        chatGPTSession: ChatGPTAccountSession? = nil,
        chatGPTCodexSession: ChatGPTAccountSession? = nil,
        copilotSession: GitHubCopilotAccountSession? = nil,
        cliRunner: any LocalCLIRunning = ProcessLocalCLIRunner()
    ) -> Self {
        let providers: [any CommitMessageAIProvider] = [
            AppleIntelligenceCommitMessageProvider(),
            OpenAICommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
            GeminiCommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
            GitHubCopilotProvider(
                session: copilotSession ?? .shared,
                modelStore: modelStore
            ),
            // Providers requiring Commit+ Pro are listed after the Free-plan providers.
            ChatGPTSubscriptionProvider(
                session: chatGPTSession ?? ChatGPTAccountSession(httpClient: httpClient),
                modelStore: modelStore,
                httpClient: httpClient
            ),
            ChatGPTCodexProvider(
                session: chatGPTCodexSession ?? ChatGPTAccountSession(
                    store: KeychainChatGPTCredentialStore.codex,
                    httpClient: httpClient,
                    configuration: .codex
                ),
                modelStore: modelStore,
                httpClient: httpClient
            ),
            LocalCLIAIProvider(kind: .claude, runner: cliRunner, modelStore: modelStore),
            LocalCLIAIProvider(kind: .codex, runner: cliRunner, modelStore: modelStore),
            AnthropicCommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
            DeepSeekCommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
            OpenRouterCommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
            GroqCommitMessageProvider(
                credentialStore: credentialStore,
                modelStore: modelStore,
                httpClient: httpClient
            ),
        ]
        return Self(providers: providers)
    }
}
