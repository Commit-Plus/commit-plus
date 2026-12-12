// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Security

protocol LicenseStoring {
    func load() -> StoredLicense?
    func save(_ license: StoredLicense) throws
    func delete() throws
}

struct KeychainLicenseStore: LicenseStoring {
    /// Separates sandbox and production licenses on a development Mac.
    let account: String
    var service = "com.commitplus.macgit.license"

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    func load() -> StoredLicense? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(lookup as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(StoredLicense.self, from: data)
    }

    func save(_ license: StoredLicense) throws {
        let data = try JSONEncoder().encode(license)
        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw LicenseError.storage }
    }

    func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw LicenseError.storage }
    }
}

/// Used by unit-test hosts, which must not read the developer's Keychain.
final class InMemoryLicenseStore: LicenseStoring {
    var license: StoredLicense?

    init(license: StoredLicense? = nil) {
        self.license = license
    }

    func load() -> StoredLicense? { license }
    func save(_ license: StoredLicense) throws { self.license = license }
    func delete() throws { license = nil }
}
