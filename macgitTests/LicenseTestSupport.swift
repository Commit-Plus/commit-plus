// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
@testable import macgit

final class StubLicenseService: LicenseServing, @unchecked Sendable {
    var activationError: LicenseError?
    var validationError: LicenseError?
    var deactivationError: LicenseError?
    private(set) var activatedKeys: [String] = []
    private(set) var validations = 0
    private(set) var deactivations = 0

    func activate(key: String, label: String) async throws -> String {
        if let activationError { throw activationError }
        activatedKeys.append(key)
        return "activation-\(activatedKeys.count)"
    }

    func validate(key: String, activationID: String) async throws {
        validations += 1
        if let validationError { throw validationError }
    }

    func deactivate(key: String, activationID: String) async throws {
        deactivations += 1
        if let deactivationError { throw deactivationError }
    }
}
