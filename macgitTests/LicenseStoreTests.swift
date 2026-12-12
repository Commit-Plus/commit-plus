// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class LicenseStoreTests: XCTestCase {
    func testKeychainRoundTripAndNothingInUserDefaults() throws {
        let store = KeychainLicenseStore(account: "test", service: "com.commitplus.macgit.license.tests.\(UUID().uuidString)")
        defer { try? store.delete() }
        let license = StoredLicense(key: "SECRET-KEY-123456", activationID: "act", lastValidatedAt: .now)

        try store.save(license)
        XCTAssertEqual(store.load(), license)
        var changed = license
        changed.isRejected = true
        try store.save(changed)
        XCTAssertEqual(store.load(), changed)

        let defaults = UserDefaults.standard.dictionaryRepresentation().description
        XCTAssertFalse(defaults.contains("SECRET-KEY-123456"))

        try store.delete()
        XCTAssertNil(store.load())
    }

    func testMaskedKeyHidesMostOfTheKey() {
        let license = StoredLicense(key: "SECRET-KEY-123456", activationID: "act", lastValidatedAt: .now)
        XCTAssertEqual(license.maskedKey, "••••123456")
    }
}
