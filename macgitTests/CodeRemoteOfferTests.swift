// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class CodeRemoteOfferTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "CodeRemoteOfferTests"
    private let calendar = Calendar(identifier: .gregorian)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A new schedule over the same defaults is a new app launch.
    private func launch(day: Int, isSlotFree: Bool = true) -> Bool {
        let date = calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: 9))!
        return CodeRemoteOfferSchedule(defaults: defaults)
            .takeChance(isSlotFree: isSlotFree, now: date, calendar: calendar)
    }

    func testStartsOnDayThreeThenEveryFourteenDaysThreeTimes() {
        let shown = (1...80).filter { launch(day: $0) }

        XCTAssertEqual(shown, [3, 17, 31])
    }

    func testWaitsForALaunchNoOtherAnnouncementWants() {
        XCTAssertFalse(launch(day: 1))
        XCTAssertFalse(launch(day: 3, isSlotFree: false))
        XCTAssertTrue(launch(day: 4))
    }

    func testStopsOnceTheUserOpenedCodeRemote() {
        _ = launch(day: 1)
        CodeRemoteOfferSchedule(defaults: defaults).didOpen()

        XCTAssertFalse(launch(day: 20))
    }
}
