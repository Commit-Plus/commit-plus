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
import Security

protocol AIProviderCredentialStore: Sendable {
    func apiKey(for providerID: AIProviderID) throws -> String?
    func saveAPIKey(_ apiKey: String, for providerID: AIProviderID) throws
    func deleteAPIKey(for providerID: AIProviderID) throws
}

struct AIProviderCredentialStoreError: LocalizedError {
    let status: OSStatus

    var errorDescription: String? {
        SecCopyErrorMessageString(status, nil) as String? ?? "Keychain error \(status)"
    }
}

final class KeychainAIProviderCredentialStore: AIProviderCredentialStore, @unchecked Sendable {
    private let service = "com.commitplus.macgit.ai-provider-api-keys"
    private static let cacheLock = NSLock()
    private static var apiKeyCache: [AIProviderID: String] = [:]
    private static var missingAPIKeyCache: Set<AIProviderID> = []

    func apiKey(for providerID: AIProviderID) throws -> String? {
        if let cachedKey = cachedAPIKey(for: providerID) {
            return cachedKey
        }
        if isKnownMissing(providerID) {
            return nil
        }

        let item: Data?
        do { item = try AppKeychain.read(service: service, account: providerID.rawValue) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
        guard let data = item else {
            cacheMissingAPIKey(for: providerID)
            return nil
        }
        guard let apiKey = String(data: data, encoding: .utf8),
              !apiKey.isEmpty else {
            throw AIProviderCredentialStoreError(status: errSecDecode)
        }
        cacheAPIKey(apiKey, for: providerID)
        return apiKey
    }

    func saveAPIKey(_ apiKey: String, for providerID: AIProviderID) throws {
        do { try AppKeychain.save(Data(apiKey.utf8), service: service, account: providerID.rawValue) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
        cacheAPIKey(apiKey, for: providerID)
    }

    func deleteAPIKey(for providerID: AIProviderID) throws {
        do { try AppKeychain.delete(service: service, account: providerID.rawValue) }
        catch { throw AIProviderCredentialStoreError(status: error.status) }
        cacheMissingAPIKey(for: providerID)
    }

    private func cachedAPIKey(for providerID: AIProviderID) -> String? {
        Self.cacheLock.withLock {
            Self.apiKeyCache[providerID]
        }
    }

    private func isKnownMissing(_ providerID: AIProviderID) -> Bool {
        Self.cacheLock.withLock {
            Self.missingAPIKeyCache.contains(providerID)
        }
    }

    private func cacheAPIKey(_ apiKey: String, for providerID: AIProviderID) {
        Self.cacheLock.withLock {
            Self.apiKeyCache[providerID] = apiKey
            Self.missingAPIKeyCache.remove(providerID)
        }
    }

    private func cacheMissingAPIKey(for providerID: AIProviderID) {
        Self.cacheLock.withLock {
            Self.apiKeyCache.removeValue(forKey: providerID)
            Self.missingAPIKeyCache.insert(providerID)
        }
    }
}
