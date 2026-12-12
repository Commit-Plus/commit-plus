// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class LicenseControllerTests: XCTestCase {
    private var service: StubLicenseService!
    private var store: InMemoryLicenseStore!
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    override func setUp() async throws {
        service = StubLicenseService()
        store = InMemoryLicenseStore()
    }

    private func makeController() -> LicenseController {
        LicenseController(client: service, store: store, now: { [unowned self] in date }, activationLabel: { "Mac" })
    }

    private func activatedController() async -> LicenseController {
        let controller = makeController()
        await controller.activate(key: " KEY-123456 ")
        return controller
    }

    func testActivationStoresTrimmedKey() async {
        let controller = await activatedController()

        XCTAssertTrue(controller.state.grantsProAccess)
        XCTAssertEqual(store.license?.key, "KEY-123456")
        XCTAssertTrue(makeController().state.grantsProAccess, "a relaunch is licensed immediately")
    }

    func testFailedActivationGrantsNothing() async {
        service.activationError = .activationLimitReached
        let controller = await activatedController()

        XCTAssertEqual(controller.state, .unlicensed)
        XCTAssertNil(store.license)
        XCTAssertEqual(controller.errorMessage, LicenseError.activationLimitReached.localizedDescription)
    }

    func testRevalidatesAtMostOncePerDay() async {
        let controller = await activatedController()

        await controller.revalidateIfNeeded()
        XCTAssertEqual(service.validations, 0)

        date += day
        await controller.revalidateIfNeeded()
        await controller.revalidateIfNeeded()
        XCTAssertEqual(service.validations, 1)
    }

    func testOfflineKeepsAccessUntilGraceExpiresThenRecovers() async {
        let controller = await activatedController()
        service.validationError = .unreachable

        date += 29 * day
        await controller.revalidateIfNeeded()
        XCTAssertTrue(controller.state.grantsProAccess)

        date += 2 * day
        await controller.revalidateIfNeeded()
        XCTAssertEqual(controller.state, .verificationRequired(maskedKey: "••••123456"))
        XCTAssertNotNil(store.license)

        service.validationError = nil
        date += 2 * 60 * 60
        await controller.revalidateIfNeeded()
        XCTAssertTrue(controller.state.grantsProAccess)
    }

    func testClockMovedBackwardsRequiresValidation() async {
        _ = await activatedController()
        date -= 2 * day

        XCTAssertFalse(makeController().state.grantsProAccess)
    }

    func testRevocationEndsAccess() async {
        let controller = await activatedController()
        service.validationError = .invalidLicense

        date += day
        await controller.revalidateIfNeeded()

        XCTAssertEqual(controller.state, .rejected(maskedKey: "••••123456"))
        XCTAssertEqual(controller.errorMessage, LicenseError.invalidLicense.localizedDescription)
        XCTAssertFalse(makeController().state.grantsProAccess)

        await controller.removeRejectedLicense()
        XCTAssertEqual(controller.state, .unlicensed)
        XCTAssertNil(store.license)
    }

    func testDeactivationRemovesTheLicense() async {
        let controller = await activatedController()

        await controller.deactivate()

        XCTAssertEqual(service.deactivations, 1)
        XCTAssertEqual(controller.state, .unlicensed)
        XCTAssertNil(store.license)
    }

    func testOfflineDeactivationKeepsTheLicense() async {
        let controller = await activatedController()
        service.deactivationError = .unreachable

        await controller.deactivate()

        XCTAssertTrue(controller.state.grantsProAccess)
        XCTAssertNotNil(store.license)
    }

    func testEnteringTheStoredKeyAgainKeepsTheActivation() async {
        let controller = await activatedController()
        date += 31 * day

        let activated = await controller.activate(key: "KEY-123456")

        XCTAssertTrue(activated)
        XCTAssertEqual(service.activatedKeys.count, 1)
        XCTAssertEqual(store.license?.activationID, "activation-1")
        XCTAssertTrue(controller.state.grantsProAccess)
    }

    func testStoredKeyIsNotActivatedAgainWhileOffline() async {
        let controller = await activatedController()
        service.validationError = .unreachable

        let activated = await controller.activate(key: "KEY-123456")

        XCTAssertFalse(activated)
        XCTAssertEqual(service.activatedKeys.count, 1)
    }

    func testRemovedActivationIsReplaced() async {
        let controller = await activatedController()
        service.validationError = .invalidLicense

        let activated = await controller.activate(key: "KEY-123456")

        XCTAssertTrue(activated)
        XCTAssertEqual(store.license?.activationID, "activation-2")
    }

    func testRotatedKeyReusesThisMacsActivation() async {
        let controller = await activatedController()
        service.rotatedKeys = ["KEY-ROTATED": "KEY-123456"]

        await controller.activate(key: "KEY-ROTATED")

        XCTAssertEqual(service.activatedKeys, ["KEY-123456"])
        XCTAssertEqual(service.deactivations, 0)
        XCTAssertEqual(store.license?.key, "KEY-ROTATED")
        XCTAssertTrue(controller.state.grantsProAccess)
    }

    func testDeactivatingARotatedKeyKeepsTheActivationForTheNewOne() async {
        let controller = await activatedController()
        service.deactivationError = .invalidLicense
        service.rotatedKeys = ["KEY-ROTATED": "KEY-123456"]

        await controller.deactivate()

        XCTAssertEqual(store.license?.activationID, "activation-1")
        XCTAssertFalse(controller.state.grantsProAccess)

        await controller.activate(key: "KEY-ROTATED")

        XCTAssertEqual(service.activatedKeys, ["KEY-123456"])
        XCTAssertTrue(controller.state.grantsProAccess)
    }

    func testAnotherKeyReleasesThePreviousActivation() async {
        let controller = await activatedController()

        await controller.activate(key: "KEY-654321")

        XCTAssertEqual(store.license?.key, "KEY-654321")
        XCTAssertEqual(service.deactivations, 1)
    }

    func testClockMovedBackDoesNotStallRetries() async {
        let controller = await activatedController()
        service.validationError = .unreachable
        date += 40 * day
        await controller.revalidateIfNeeded()

        service.validationError = nil
        date -= 40 * day - 60
        await controller.validate()
        date -= 2 * day
        await controller.revalidateIfNeeded()

        XCTAssertEqual(service.validations, 3)
        XCTAssertTrue(controller.state.grantsProAccess)
    }

    func testBackgroundNetworkFailureIsQuietWhileStillLicensed() async {
        let controller = await activatedController()
        service.validationError = .unreachable

        date += day
        await controller.revalidateIfNeeded()
        XCTAssertNil(controller.errorMessage)

        await controller.validate()
        XCTAssertEqual(controller.errorMessage, LicenseError.unreachable.localizedDescription)
    }
}
