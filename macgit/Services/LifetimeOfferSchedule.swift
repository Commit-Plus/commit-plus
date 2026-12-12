// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// When the lifetime license is advertised: on days 1, 3 and 7 counted from the first
/// offer, then every 7 days. Debug builds show it on every launch.
@MainActor
final class LifetimeOfferSchedule {
    static let shared: LifetimeOfferSchedule = {
        #if DEBUG
        LifetimeOfferSchedule(showsEveryLaunch: true)
        #else
        LifetimeOfferSchedule()
        #endif
    }()
    static let firstShownKey = "lifetimeOffer.firstShown"
    static let lastShownKey = "lifetimeOffer.lastShown"

    private let defaults: UserDefaults
    private let showsEveryLaunch: Bool
    /// One offer per process, however many windows open.
    private(set) var isDoneForThisLaunch = false
    private var hasTakenChance = false

    init(defaults: UserDefaults = .standard, showsEveryLaunch: Bool = false) {
        self.defaults = defaults
        self.showsEveryLaunch = showsEveryLaunch
    }

    /// Calendar days, so a launch in the morning counts even if the last one was in the evening.
    func isDue(now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !isDoneForThisLaunch else { return false }
        guard !showsEveryLaunch,
              let first = defaults.object(forKey: Self.firstShownKey) as? Date,
              let last = defaults.object(forKey: Self.lastShownKey) as? Date else { return true }
        let today = Self.dayNumber(of: now, since: first, calendar: calendar)
        let lastShownDay = Self.dayNumber(of: last, since: first, calendar: calendar)
        // A clock moved back must not silence the offer until it catches up.
        guard today >= lastShownDay else { return true }
        // A day without a launch is made up on the next one, once.
        return Self.latestOfferDay(upTo: today) > lastShownDay
    }

    /// Calendar days, with the day of the first offer as day 1.
    private static func dayNumber(of date: Date, since first: Date, calendar: Calendar) -> Int {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: first), to: calendar.startOfDay(for: date)
        ).day ?? 0
        return days + 1
    }

    private static func latestOfferDay(upTo day: Int) -> Int {
        switch day {
        case ..<3: 1
        case ..<7: 3
        default: day / 7 * 7
        }
    }

    /// The offer gets one chance per launch, so it never interrupts work later on.
    /// Returns true when it should be shown now, and records that it was.
    func takeChance(isEligible: Bool, now: Date = .now, calendar: Calendar = .current) -> Bool {
        guard !hasTakenChance else { return false }
        hasTakenChance = true
        guard isEligible, isDue(now: now, calendar: calendar) else { return false }
        didPresent(now: now)
        return true
    }

    func didPresent(now: Date = .now) {
        let first = defaults.object(forKey: Self.firstShownKey) as? Date
        if first.map({ now < $0 }) ?? true {
            defaults.set(now, forKey: Self.firstShownKey)
        }
        defaults.set(now, forKey: Self.lastShownKey)
        isDoneForThisLaunch = true
    }

    /// Another announcement took this launch; try again on the next one.
    func skipThisLaunch() {
        isDoneForThisLaunch = true
    }
}
