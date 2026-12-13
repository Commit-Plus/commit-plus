// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class CommandLineReminderPolicyTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suite = "CommandLineReminderPolicyTests"
    private let calendar = Calendar(identifier: .gregorian)

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    /// A new policy over the same defaults is a new app launch.
    private func launch(day: Int, isReady: Bool = false) -> Bool {
        let date = calendar.date(from: DateComponents(year: 2027, month: 1, day: day, hour: 9))!
        return CommandLineReminderPolicy(defaults: defaults)
            .claimPresentation(isReady: isReady, now: date, calendar: calendar)
    }

    func testRemindsOnceAWeek() {
        XCTAssertEqual((1...20).filter { launch(day: $0) }, [1, 8, 15])
    }

    func testStaysQuietOnceInstalledOrDismissed() {
        XCTAssertFalse(launch(day: 1, isReady: true))
        CommandLineReminderPolicy(defaults: defaults).dontRemind()

        XCTAssertFalse(launch(day: 30))
    }
}
