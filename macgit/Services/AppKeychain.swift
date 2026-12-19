// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Security

/// Generic-password Keychain access shared by the credential stores.
///
/// Items live in the data protection keychain, where access is decided by the app's
/// Keychain access group rather than by per-item ACLs tied to one code signature, so
/// rebuilding or updating the app does not ask for the login keychain password again.
/// Items left in the legacy login keychain move over the first time they are read.
/// Builds without the access-group entitlement keep using the legacy keychain.
///
/// Reads are serialized per item and remembered, so concurrent callers at launch
/// trigger at most one Keychain lookup (and at most one legacy prompt) per item.
enum AppKeychain {
    struct Failure: Error {
        let status: OSStatus
    }

    private struct ItemKey: Hashable {
        let service: String
        let account: String
    }

    private enum CachedValue {
        case present(Data)
        case missing
    }

    private static let stateLock = NSLock()
    private static var itemLocks: [ItemKey: NSLock] = [:]
    private static var cache: [ItemKey: CachedValue] = [:]
    private static var dataProtectionAvailable: Bool?

    private static let retiredLegacyItemsKey = "dev.thanhtran.macgit.keychain.retiredLegacyItems"

    /// Returns the item's data, or nil when no item exists.
    static func read(service: String, account: String) throws(Failure) -> Data? {
        let key = ItemKey(service: service, account: account)
        return try withItemLock(key) { () throws(Failure) -> Data? in
            if let cached = stateLock.withLock({ cache[key] }) {
                if case .present(let data) = cached { return data }
                return nil
            }
            let data = try uncachedRead(key)
            stateLock.withLock { cache[key] = data.map(CachedValue.present) ?? .missing }
            return data
        }
    }

    static func save(_ data: Data, service: String, account: String) throws(Failure) {
        let key = ItemKey(service: service, account: account)
        try withItemLock(key) { () throws(Failure) in
            stateLock.withLock { cache[key] = nil }
            let savedToDataProtection = try withDataProtection { () throws(Failure) in
                try upsert(data, key: key, dataProtection: true)
            }
            if savedToDataProtection != nil {
                retireLegacyItem(key)
            } else {
                try upsert(data, key: key, dataProtection: false)
                // A later build with the entitlement must still find and migrate this item.
                unmarkLegacyItemRetired(key)
            }
            stateLock.withLock { cache[key] = .present(data) }
        }
    }

    static func delete(service: String, account: String) throws(Failure) {
        let key = ItemKey(service: service, account: account)
        try withItemLock(key) { () throws(Failure) in
            stateLock.withLock { cache[key] = nil }
            let deletedFromDataProtection = try withDataProtection { () throws(Failure) in
                try deleteItem(key, dataProtection: true)
            }
            if deletedFromDataProtection != nil {
                retireLegacyItem(key)
            } else {
                try deleteItem(key, dataProtection: false)
            }
            stateLock.withLock { cache[key] = .missing }
        }
    }

    // MARK: - Lookup

    private static func uncachedRead(_ key: ItemKey) throws(Failure) -> Data? {
        let lookup = try withDataProtection { () throws(Failure) in
            try copyData(key, dataProtection: true)
        }
        guard let lookup else {
            return try copyData(key, dataProtection: false)
        }
        if let data = lookup {
            return data
        }
        return try migrateLegacyItem(key)
    }

    /// Moves a legacy login-keychain item into the data protection keychain.
    private static func migrateLegacyItem(_ key: ItemKey) throws(Failure) -> Data? {
        guard !isLegacyItemRetired(key) else { return nil }
        // A missing legacy item is reported without a password prompt.
        guard let data = try copyData(key, dataProtection: false) else { return nil }
        // Keep the legacy item if the copy fails, so the credential is not lost.
        let copied = try? withDataProtection { () throws(Failure) in
            try upsert(data, key: key, dataProtection: true)
        }
        if copied != nil {
            retireLegacyItem(key)
        }
        return data
    }

    private static func copyData(_ key: ItemKey, dataProtection: Bool) throws(Failure) -> Data? {
        var lookup = query(key, dataProtection: dataProtection)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = item as? Data else { throw Failure(status: errSecDecode) }
        return data
    }

    private static func upsert(_ data: Data, key: ItemKey, dataProtection: Bool) throws(Failure) {
        var item = query(key, dataProtection: dataProtection)
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        var status = SecItemAdd(item as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(
                query(key, dataProtection: dataProtection) as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    private static func deleteItem(_ key: ItemKey, dataProtection: Bool) throws(Failure) {
        let status = SecItemDelete(query(key, dataProtection: dataProtection) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }

    private static func query(_ key: ItemKey, dataProtection: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: key.service,
            kSecAttrAccount as String: key.account,
            kSecUseDataProtectionKeychain as String: dataProtection,
        ]
    }

    /// Runs a data protection keychain operation, or returns nil when this build cannot use
    /// that keychain. Unsigned or ad-hoc builds lack the access-group entitlement and get
    /// `errSecMissingEntitlement`, sometimes only on writes; after that, callers use the
    /// legacy keychain for the rest of the process.
    private static func withDataProtection<T>(_ operation: () throws(Failure) -> T) throws(Failure) -> T? {
        guard stateLock.withLock({ dataProtectionAvailable }) != false else { return nil }
        do {
            return try operation()
        } catch where error.status == errSecMissingEntitlement {
            stateLock.withLock { dataProtectionAvailable = false }
            return nil
        }
    }

    // MARK: - Legacy items

    /// Deletes the legacy copy and remembers not to look for it again, so a credential
    /// that was removed or replaced cannot come back from the legacy keychain.
    private static func retireLegacyItem(_ key: ItemKey) {
        if !isLegacyItemRetired(key) {
            _ = SecItemDelete(query(key, dataProtection: false) as CFDictionary)
        }
        markLegacyItemRetired(key)
    }

    private static func legacyItemID(_ key: ItemKey) -> String {
        "\(key.service)\u{1F}\(key.account)"
    }

    private static func isLegacyItemRetired(_ key: ItemKey) -> Bool {
        let retired = UserDefaults.standard.stringArray(forKey: retiredLegacyItemsKey) ?? []
        return retired.contains(legacyItemID(key))
    }

    private static func markLegacyItemRetired(_ key: ItemKey) {
        stateLock.withLock {
            var retired = UserDefaults.standard.stringArray(forKey: retiredLegacyItemsKey) ?? []
            let id = legacyItemID(key)
            guard !retired.contains(id) else { return }
            retired.append(id)
            UserDefaults.standard.set(retired, forKey: retiredLegacyItemsKey)
        }
    }

    private static func unmarkLegacyItemRetired(_ key: ItemKey) {
        stateLock.withLock {
            var retired = UserDefaults.standard.stringArray(forKey: retiredLegacyItemsKey) ?? []
            let id = legacyItemID(key)
            guard retired.contains(id) else { return }
            retired.removeAll { $0 == id }
            UserDefaults.standard.set(retired, forKey: retiredLegacyItemsKey)
        }
    }

    // MARK: - Locking

    private static func withItemLock<T>(_ key: ItemKey, _ body: () throws(Failure) -> T) throws(Failure) -> T {
        let lock = stateLock.withLock {
            if let lock = itemLocks[key] { return lock }
            let lock = NSLock()
            itemLocks[key] = lock
            return lock
        }
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
