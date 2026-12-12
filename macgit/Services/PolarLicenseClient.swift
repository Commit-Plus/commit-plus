// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

protocol LicenseServing: Sendable {
    /// Returns the new activation ID once the key is confirmed to be a lifetime license.
    func activate(key: String, label: String) async throws -> String
    func validate(key: String, activationID: String) async throws
    func deactivate(key: String, activationID: String) async throws
}

struct PolarLicenseConfiguration: Equatable, Sendable {
    let apiURL: URL
    let organizationID: String
    let benefitID: String

    static func app(bundle: Bundle = .main) -> PolarLicenseConfiguration? {
        func value(_ key: String) -> String? {
            guard let value = bundle.object(forInfoDictionaryKey: key) as? String, !value.isEmpty else { return nil }
            return value
        }
        guard let apiURL = value("CommitPlusPolarAPIURL").flatMap(URL.init(string:)), apiURL.scheme == "https",
              let organizationID = value("CommitPlusPolarOrganizationID"),
              let benefitID = value("CommitPlusPolarLicenseBenefitID") else { return nil }
        return PolarLicenseConfiguration(apiURL: apiURL, organizationID: organizationID, benefitID: benefitID)
    }
}

/// Polar's public license-key endpoints. They take no access token.
struct PolarLicenseClient: LicenseServing {
    let configuration: PolarLicenseConfiguration?
    var session: URLSession = .shared

    private struct Activation: Decodable { let id: String }
    private struct Validation: Decodable { let status: String }
    private struct Failure: Decodable {
        let error: String?
        let detail: String?
    }

    func activate(key: String, label: String) async throws -> String {
        let (status, data) = try await post("activate", ["key": key, "label": label])
        let failure = try? JSONDecoder().decode(Failure.self, from: data)
        switch (status, failure?.error) {
        case (200, _):
            break
        case (403, "NotPermitted"):
            let isLimit = failure?.detail?.localizedCaseInsensitiveContains("limit") == true
            throw isLimit ? LicenseError.activationLimitReached : LicenseError.activationRefused
        case (404, "ResourceNotFound"):
            throw LicenseError.unknownKey
        case (422, _):
            throw LicenseError.unknownKey
        default:
            throw LicenseError.unreachable
        }
        guard let activation = try? JSONDecoder().decode(Activation.self, from: data) else {
            throw LicenseError.unreachable
        }
        // Activation does not check the benefit, so a key for another product is rejected here.
        do {
            try await validate(key: key, activationID: activation.id)
        } catch {
            try? await deactivate(key: key, activationID: activation.id)
            throw error as? LicenseError == .invalidLicense ? LicenseError.wrongProduct : error
        }
        return activation.id
    }

    func validate(key: String, activationID: String) async throws {
        guard let configuration else { throw LicenseError.notConfigured }
        let (status, data) = try await post("validate", [
            "key": key, "activation_id": activationID, "benefit_id": configuration.benefitID,
        ])
        if status == 200, let validation = try? JSONDecoder().decode(Validation.self, from: data) {
            guard validation.status == "granted" else { throw LicenseError.invalidLicense }
            return
        }
        throw isNotFound(status, data) ? LicenseError.invalidLicense : LicenseError.unreachable
    }

    func deactivate(key: String, activationID: String) async throws {
        let (status, data) = try await post("deactivate", ["key": key, "activation_id": activationID])
        if status == 204 { return }
        throw isNotFound(status, data) ? LicenseError.invalidLicense : LicenseError.unreachable
    }

    /// Only Polar's own error body counts, so a proxy or captive-portal 404 never ends a license.
    private func isNotFound(_ status: Int, _ data: Data) -> Bool {
        status == 404 && (try? JSONDecoder().decode(Failure.self, from: data))?.error == "ResourceNotFound"
    }

    private func post(_ action: String, _ fields: [String: String]) async throws -> (Int, Data) {
        guard let configuration else { throw LicenseError.notConfigured }
        var request = URLRequest(url: configuration.apiURL.appending(path: "v1/customer-portal/license-keys/\(action)"))
        request.httpMethod = "POST"
        request.timeoutInterval = 20
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = fields
        body["organization_id"] = configuration.organizationID
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        do {
            let (data, response) = try await session.data(for: request)
            guard let response = response as? HTTPURLResponse else { throw LicenseError.unreachable }
            return (response.statusCode, data)
        } catch {
            throw LicenseError.unreachable
        }
    }
}
