// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

final class LicenseClientTests: XCTestCase {
    private var client: PolarLicenseClient!

    override func setUp() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [LicenseURLProtocol.self]
        client = PolarLicenseClient(
            configuration: PolarLicenseConfiguration(
                apiURL: URL(string: "https://license.test")!, organizationID: "org", benefitID: "benefit"
            ),
            session: URLSession(configuration: configuration)
        )
        LicenseURLProtocol.requests = []
    }

    func testActivationValidatesTheBenefit() async throws {
        LicenseURLProtocol.responses = ["activate": (200, #"{"id":"act"}"#), "validate": (200, #"{"status":"granted"}"#)]

        let activationID = try await client.activate(key: "KEY", label: "Mac")

        XCTAssertEqual(activationID, "act")
        XCTAssertEqual(LicenseURLProtocol.requests.map(\.action), ["activate", "validate"])
        XCTAssertEqual(LicenseURLProtocol.requests[1].body["benefit_id"], "benefit")
        XCTAssertEqual(LicenseURLProtocol.requests[1].body["organization_id"], "org")
    }

    func testLimitAndRefusalAreDistinguished() async {
        LicenseURLProtocol.responses = ["activate": (403, #"{"error":"NotPermitted","detail":"Activation limit reached"}"#)]
        await assertError(.activationLimitReached) { _ = try await self.client.activate(key: "KEY", label: "Mac") }

        LicenseURLProtocol.responses = ["activate": (403, #"{"error":"NotPermitted","detail":"License key is revoked"}"#)]
        await assertError(.activationRefused) { _ = try await self.client.activate(key: "KEY", label: "Mac") }
    }

    func testKeyFromAnotherProductIsReleased() async {
        LicenseURLProtocol.responses = [
            "activate": (200, #"{"id":"act"}"#),
            "validate": (404, #"{"error":"ResourceNotFound","detail":"Not found"}"#),
            "deactivate": (204, ""),
        ]

        await assertError(.wrongProduct) { _ = try await self.client.activate(key: "KEY", label: "Mac") }
        XCTAssertEqual(LicenseURLProtocol.requests.map(\.action), ["activate", "validate", "deactivate"])
    }

    func testRevokedKeyIsInvalid() async {
        LicenseURLProtocol.responses = ["validate": (404, #"{"error":"ResourceNotFound","detail":"Revoked"}"#)]
        await assertError(.invalidLicense) { try await self.client.validate(key: "KEY", activationID: "act") }
    }

    func testForeignNotFoundAndServerErrorsAreTransient() async {
        LicenseURLProtocol.responses = ["validate": (404, "<html>portal</html>")]
        await assertError(.unreachable) { try await self.client.validate(key: "KEY", activationID: "act") }

        LicenseURLProtocol.responses = ["validate": (500, "")]
        await assertError(.unreachable) { try await self.client.validate(key: "KEY", activationID: "act") }

        LicenseURLProtocol.responses = [:]
        await assertError(.unreachable) { try await self.client.validate(key: "KEY", activationID: "act") }
    }

    func testMissingConfiguration() async {
        client = PolarLicenseClient(configuration: nil)
        await assertError(.notConfigured) { _ = try await self.client.activate(key: "KEY", label: "Mac") }
    }

    private func assertError(_ expected: LicenseError, _ work: () async throws -> Void,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await work()
            XCTFail("Expected \(expected)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? LicenseError, expected, file: file, line: line)
        }
    }
}

private final class LicenseURLProtocol: URLProtocol, @unchecked Sendable {
    struct Recorded {
        let action: String
        let body: [String: String]
    }

    nonisolated(unsafe) static var responses: [String: (Int, String)] = [:]
    nonisolated(unsafe) static var requests: [Recorded] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let action = request.url!.lastPathComponent
        var data = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: String] ?? [:]
        Self.requests.append(Recorded(action: action, body: body))
        guard let (status, text) = Self.responses[action] else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
