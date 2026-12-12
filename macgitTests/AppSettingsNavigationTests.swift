// SPDX-License-Identifier: AGPL-3.0-or-later

import XCTest
@testable import macgit

@MainActor
final class AppSettingsNavigationTests: XCTestCase {
    func testSidebarListsEverySectionOnce() {
        let listed = AppSettingsSection.sidebarGroups.flatMap { $0 }

        XCTAssertEqual(listed.count, AppSettingsSection.allCases.count)
        XCTAssertEqual(Set(listed), Set(AppSettingsSection.allCases))
    }

    func testSidebarHidesLicenseWithoutLicensingAndFiltersByText() {
        let unlicensed = AppSettingsSection.sidebarGroups(matching: "", licensingAvailable: false)
        XCTAssertFalse(unlicensed.flatMap { $0 }.contains(.license))

        let providers = AppSettingsSection.sidebarGroups(matching: "provider accounts", licensingAvailable: true)
        XCTAssertEqual(providers, [[.git]])
    }

    func testTabBarTogglesOnlyWhenItDiffersFromThePreference() {
        func toggles(_ alwaysShows: Bool, _ isVisible: Bool, _ tabCount: Int) -> Bool {
            RepositoryWindowReader.shouldToggleTabBar(
                alwaysShows: alwaysShows, isVisible: isVisible, tabCount: tabCount
            )
        }

        XCTAssertTrue(toggles(true, false, 1))
        XCTAssertFalse(toggles(true, true, 1))
        XCTAssertTrue(toggles(false, true, 1))
        XCTAssertFalse(toggles(false, true, 2), "tabs stay reachable")
        XCTAssertFalse(toggles(false, false, 1))
    }

    func testHistoryMovesBackAndForward() {
        var history = AppSettingsHistory(current: .general)
        history.visit(.git)
        history.visit(.account)

        XCTAssertEqual(history.goBack(), .git)
        history.visit(.git)
        XCTAssertTrue(history.canGoForward, "showing the restored pane is not a new visit")
        XCTAssertEqual(history.goForward(), .account)
        XCTAssertEqual(history.goBack(), .git)
        history.visit(.diff)
        XCTAssertFalse(history.canGoForward)
    }
}
