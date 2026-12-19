// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Security

/// The ChatGPT sign-in tokens. Stored only in this Mac's Keychain.
struct ChatGPTTokenSet: Codable, Equatable, Sendable {
    var clientID: String
    var accessToken: String
    var refreshToken: String
    var idToken: String?
    var expiresAt: Date
    var scopes: [String]
    var email: String?
    var accountID: String?
    /// The ChatGPT plan type from the Codex ID token, for example "free" or "plus".
    var planType: String?
}

/// Non-secret registration kept across disconnects, so later sign-ins reuse the
/// issued client ID and this Mac's host identifier.
struct ChatGPTRegistration: Codable, Equatable, Sendable {
    var hostID: String
    var clientID: String?
    var email: String?
}

protocol ChatGPTCredentialStoring: Sendable {
    func loadTokens() throws -> ChatGPTTokenSet?
    func saveTokens(_ tokens: ChatGPTTokenSet) throws
    func deleteTokens() throws
    func loadRegistration() throws -> ChatGPTRegistration?
    func saveRegistration(_ registration: ChatGPTRegistration) throws
}

struct KeychainChatGPTCredentialStore: ChatGPTCredentialStoring {
    private let service = "com.commitplus.macgit.ai-provider-accounts"
    private let tokensAccount: String
    private let registrationAccount: String

    /// `accountPrefix` keeps each sign-in flow's Keychain items separate.
    init(accountPrefix: String = "chatgpt") {
        tokensAccount = "\(accountPrefix).tokens"
        registrationAccount = "\(accountPrefix).registration"
    }

    static let codex = Self(accountPrefix: "chatgpt-codex")

    func loadTokens() throws -> ChatGPTTokenSet? {
        try load(ChatGPTTokenSet.self, account: tokensAccount)
    }

    func saveTokens(_ tokens: ChatGPTTokenSet) throws {
        try save(tokens, account: tokensAccount)
    }

    func deleteTokens() throws {
        do { try AppKeychain.delete(service: service, account: tokensAccount) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
    }

    func loadRegistration() throws -> ChatGPTRegistration? {
        try load(ChatGPTRegistration.self, account: registrationAccount)
    }

    func saveRegistration(_ registration: ChatGPTRegistration) throws {
        try save(registration, account: registrationAccount)
    }

    private func load<Value: Decodable>(_ type: Value.Type, account: String) throws -> Value? {
        let item: Data?
        do { item = try AppKeychain.read(service: service, account: account) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
        guard let data = item else { return nil }
        return try JSONDecoder().decode(Value.self, from: data)
    }

    private func save<Value: Encodable>(_ value: Value, account: String) throws {
        let data = try JSONEncoder().encode(value)
        do { try AppKeychain.save(data, service: service, account: account) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
    }
}
