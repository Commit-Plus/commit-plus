// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class LifetimeOfferTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "LifetimeOfferTests"
    private let calendar = Calendar(identifier: .gregorian)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    private func date(day: Int, hour: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))!
    }

    /// A new schedule over the same defaults is a new app launch.
    private func isDue(on date: Date) -> Bool {
        LifetimeOfferSchedule(defaults: defaults).isDue(now: date, calendar: calendar)
    }

    private func present(on date: Date) {
        LifetimeOfferSchedule(defaults: defaults).didPresent(now: date)
    }

    /// Launches every day and returns the days the offer appeared.
    private func offerDays(launchingOn days: [Int]) -> [Int] {
        days.filter { day in
            let now = date(day: day, hour: 9)
            guard isDue(on: now) else { return false }
            present(on: now)
            return true
        }
    }

    func testShowsOnDaysOneThreeSevenThenEverySevenDays() {
        XCTAssertEqual(offerDays(launchingOn: Array(1...30)), [1, 3, 7, 14, 21, 28])
    }

    func testMissedDaysAreMadeUpOnce() {
        XCTAssertEqual(offerDays(launchingOn: [1, 5, 6, 7, 20, 21]), [1, 5, 7, 20, 21])
    }

    func testDaysCountFromTheCalendarDayOfTheFirstOffer() {
        present(on: date(day: 1, hour: 23))

        XCTAssertFalse(isDue(on: date(day: 2, hour: 23)))
        XCTAssertTrue(isDue(on: date(day: 3, hour: 0)))
    }

    func testDebugScheduleShowsOnEveryLaunch() {
        LifetimeOfferSchedule(defaults: defaults).didPresent(now: date(day: 1, hour: 9))
        let schedule = LifetimeOfferSchedule(defaults: defaults, showsEveryLaunch: true)

        XCTAssertTrue(schedule.isDue(now: date(day: 1, hour: 9), calendar: calendar))
        schedule.didPresent(now: date(day: 1, hour: 9))
        XCTAssertFalse(schedule.isDue(now: date(day: 1, hour: 9), calendar: calendar))
    }

    func testShowsAtMostOncePerLaunch() {
        let schedule = LifetimeOfferSchedule(defaults: defaults)
        schedule.didPresent(now: date(day: 1, hour: 9))

        XCTAssertFalse(schedule.isDue(now: date(day: 20, hour: 9), calendar: calendar))
    }

    func testOfferGetsOneChancePerLaunch() {
        let schedule = LifetimeOfferSchedule(defaults: defaults)

        XCTAssertFalse(schedule.takeChance(isEligible: false, now: date(day: 1, hour: 9), calendar: calendar))
        XCTAssertFalse(schedule.takeChance(isEligible: true, now: date(day: 2, hour: 9), calendar: calendar))
        XCTAssertFalse(schedule.isDoneForThisLaunch, "a missed offer leaves promotions alone")
        XCTAssertTrue(isDue(on: date(day: 1, hour: 10)))
    }

    func testClockMovedBackDoesNotSilenceTheOffer() {
        LifetimeOfferSchedule(defaults: defaults).didPresent(now: date(day: 20, hour: 9))

        XCTAssertTrue(isDue(on: date(day: 10, hour: 9)))
    }
}
