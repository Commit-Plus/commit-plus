//
//  macgit (Commit+) - a macOS Git client built with Swift and SwiftUI.
//  Copyright (C) 2026  Thanh Tran <trantienthanh2412@gmail.com>
//
//  This program is free software: you can redistribute it and/or modify
//  it under the terms of the GNU Affero General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  This program is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
//  GNU Affero General Public License for more details.
//
//  You should have received a copy of the GNU Affero General Public License
//  along with this program.  If not, see <https://www.gnu.org/licenses/>.
//

import Foundation

@MainActor
final class CommandLineReminderPolicy {
    static let shared = CommandLineReminderPolicy()
    /// Rare enough to leave most launches to other announcements.
    static let daysBetweenReminders = 7
    static let lastShownKey = "commandLineSetupLastShown"
    private let defaults: UserDefaults
    private var presentedThisLaunch = false
    private static let suppressionKey = "commandLineSetupDontRemind"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func claimPresentation(isReady: Bool, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !isReady, !presentedThisLaunch,
              !defaults.bool(forKey: Self.suppressionKey),
              isDue(now: now, calendar: calendar) else { return false }
        presentedThisLaunch = true
        defaults.set(now, forKey: Self.lastShownKey)
        return true
    }

    private func isDue(now: Date, calendar: Calendar) -> Bool {
        guard let last = defaults.object(forKey: Self.lastShownKey) as? Date else { return true }
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: last), to: calendar.startOfDay(for: now)
        ).day ?? 0
        // A negative count means the clock moved back; do not stay silent until it catches up.
        return days < 0 || days >= Self.daysBetweenReminders
    }

    func dontRemind() {
        defaults.set(true, forKey: Self.suppressionKey)
    }
}
