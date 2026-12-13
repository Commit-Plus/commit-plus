// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// When Code Remote is introduced at launch: not before day 3, then every 14 days, three times
/// at most, and never again once the user opened it. Debug builds ignore those limits.
/// It only uses a launch that no other announcement wants.
@MainActor
final class CodeRemoteOfferSchedule {
    static let shared: CodeRemoteOfferSchedule = {
        #if DEBUG
        CodeRemoteOfferSchedule(showsEveryLaunch: true)
        #else
        CodeRemoteOfferSchedule()
        #endif
    }()
    static let daysBeforeFirstOffer = 2
    static let daysBetweenOffers = 14
    static let maximumOffers = 3
    static let firstLaunchKey = "codeRemoteOffer.firstLaunch"
    static let lastShownKey = "codeRemoteOffer.lastShown"
    static let countKey = "codeRemoteOffer.count"
    static let openedKey = "codeRemoteOffer.opened"

    private let defaults: UserDefaults
    private let showsEveryLaunch: Bool
    private var hasTakenChance = false

    init(defaults: UserDefaults = .standard, showsEveryLaunch: Bool = false) {
        self.defaults = defaults
        self.showsEveryLaunch = showsEveryLaunch
    }

    /// One chance per launch. Returns true when it should be shown now, and records that it was.
    /// A launch whose slot is taken costs nothing: the offer stays due for a later one.
    func takeChance(isSlotFree: Bool, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !hasTakenChance else { return false }
        hasTakenChance = true
        let first = defaults.object(forKey: Self.firstLaunchKey) as? Date ?? now
        defaults.set(first, forKey: Self.firstLaunchKey)
        guard isSlotFree, showsEveryLaunch || isDue(since: first, now: now, calendar: calendar) else {
            return false
        }
        defaults.set(now, forKey: Self.lastShownKey)
        defaults.set(defaults.integer(forKey: Self.countKey) + 1, forKey: Self.countKey)
        return true
    }

    /// The user went to get Code Remote, so there is nothing left to introduce.
    func didOpen() {
        defaults.set(true, forKey: Self.openedKey)
    }

    private func isDue(since first: Date, now: Date, calendar: Calendar) -> Bool {
        guard !defaults.bool(forKey: Self.openedKey),
              defaults.integer(forKey: Self.countKey) < Self.maximumOffers else { return false }
        let last = defaults.object(forKey: Self.lastShownKey) as? Date
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: last ?? first), to: calendar.startOfDay(for: now)
        ).day ?? 0
        return days >= (last == nil ? Self.daysBeforeFirstOffer : Self.daysBetweenOffers)
    }
}
