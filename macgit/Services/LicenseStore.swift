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

    func load() -> StoredLicense? {
        guard let data = try? AppKeychain.read(service: service, account: account) else { return nil }
        return try? JSONDecoder().decode(StoredLicense.self, from: data)
    }

    func save(_ license: StoredLicense) throws {
        let data = try JSONEncoder().encode(license)
        do { try AppKeychain.save(data, service: service, account: account) }
        catch { throw LicenseError.storage }
    }

    func delete() throws {
        do { try AppKeychain.delete(service: service, account: account) }
        catch { throw LicenseError.storage }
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
