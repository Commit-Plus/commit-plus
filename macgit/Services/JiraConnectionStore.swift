// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Security

protocol JiraTokenStoring {
    func token(for connection: JiraConnection) throws -> String?
    func saveToken(_ token: String, for connection: JiraConnection) throws
    func deleteToken(for connection: JiraConnection) throws
}

/// Jira API tokens, kept on this Mac only and scoped to the Commit+ account through `JiraConnection.id`.
final class KeychainJiraTokenStore: JiraTokenStoring {
    private let service = "com.commitplus.macgit.jira-tokens"
    private static let cacheLock = NSLock()
    private static var tokenCache: [String: String] = [:]

    func token(for connection: JiraConnection) throws -> String? {
        if let cached = Self.cacheLock.withLock({ Self.tokenCache[connection.id] }) {
            return cached
        }
        let item: Data?
        do { item = try AppKeychain.read(service: service, account: connection.id) }
        catch { throw GitProviderTokenVaultError(status: error.status) }
        guard let data = item else { return nil }
        guard let token = String(data: data, encoding: .utf8) else {
            throw GitProviderTokenVaultError(status: errSecDecode)
        }
        Self.cacheLock.withLock { Self.tokenCache[connection.id] = token }
        return token
    }

    func saveToken(_ token: String, for connection: JiraConnection) throws {
        do { try AppKeychain.save(Data(token.utf8), service: service, account: connection.id) }
        catch { throw GitProviderTokenVaultError(status: error.status) }
        Self.cacheLock.withLock { Self.tokenCache[connection.id] = token }
    }

    func deleteToken(for connection: JiraConnection) throws {
        do { try AppKeychain.delete(service: service, account: connection.id) }
        catch { throw GitProviderTokenVaultError(status: error.status) }
        Self.cacheLock.withLock { _ = Self.tokenCache.removeValue(forKey: connection.id) }
    }
}

protocol JiraConnectionPersisting {
    func connection(for macgitUID: String) async throws -> JiraConnection?
    func save(_ connection: JiraConnection) async throws
    func removeConnection(for macgitUID: String) async throws
}

/// Connection metadata in local SQLite, one per Commit+ account. Never synced.
final class LocalJiraConnectionStore: JiraConnectionPersisting {
    static let collection = "jiraConnections"
    private let dataStore: LocalDataStore

    init(dataStore: LocalDataStore? = nil) {
        self.dataStore = dataStore ?? .shared
    }

    func connection(for macgitUID: String) async throws -> JiraConnection? {
        try await dataStore.readValue(JiraConnection.self, in: Self.collection, id: macgitUID)
    }

    func save(_ connection: JiraConnection) async throws {
        try await dataStore.transaction { transaction in
            try transaction.set(connection, in: Self.collection, id: connection.macgitUID)
        }
    }

    func removeConnection(for macgitUID: String) async throws {
        try await dataStore.transaction { transaction in
            transaction.remove(in: Self.collection, id: macgitUID)
        }
    }
}
