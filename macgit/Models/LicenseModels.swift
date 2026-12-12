// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// A lifetime license activated on this Mac. Persisted only in the Keychain.
struct StoredLicense: Codable, Equatable {
    var key: String
    var activationID: String
    var lastValidatedAt: Date
    /// Set when Polar says the key or this activation is no longer valid.
    var isRejected: Bool = false

    var maskedKey: String {
        "••••" + key.suffix(6)
    }
}

enum LicenseState: Equatable {
    case unlicensed
    case active(maskedKey: String)
    /// Not validated within the grace period. The key is kept.
    case verificationRequired(maskedKey: String)
    /// Revoked, disabled, or deactivated elsewhere.
    case rejected(maskedKey: String)

    var grantsProAccess: Bool {
        if case .active = self { return true }
        return false
    }

    var maskedKey: String? {
        switch self {
        case .unlicensed: nil
        case .active(let key), .verificationRequired(let key), .rejected(let key): key
        }
    }
}

enum LicenseError: LocalizedError, Equatable {
    case notConfigured
    case unknownKey
    case activationLimitReached
    case activationRefused
    case wrongProduct
    /// Polar states that the key or activation is not valid.
    case invalidLicense
    case unreachable
    case storage

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            "License keys are not available in this build."
        case .unknownKey:
            "That license key was not found. Check the key and try again."
        case .activationLimitReached:
            "This key is already active on 3 Macs. Deactivate one of them in Settings on that Mac, or from the Polar customer portal, then try again."
        case .activationRefused:
            "This key can't be activated. It may have been revoked or disabled."
        case .wrongProduct:
            "This key is not a Commit+ Pro Lifetime license."
        case .invalidLicense:
            "This license is no longer valid on this Mac."
        case .unreachable:
            "Commit+ could not reach the license server. Check your connection and try again."
        case .storage:
            "Commit+ could not save the license in your Keychain."
        }
    }
}
