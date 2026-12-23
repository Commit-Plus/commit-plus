// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Risk rules on this Mac. A saved list is used as it is; defaults are only the starting point.
nonisolated struct ReviewRiskRuleStore: @unchecked Sendable {
    static let defaultsKey = "review.riskRules.v1"

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var hasCustomRules: Bool { defaults.data(forKey: Self.defaultsKey) != nil }

    func rules() -> [ReviewRiskRule] {
        guard let data = defaults.data(forKey: Self.defaultsKey),
              let saved = try? JSONDecoder().decode([ReviewRiskRule].self, from: data) else {
            return ReviewRiskDefaults.rules
        }
        return saved
    }

    func save(_ rules: [ReviewRiskRule]) throws {
        defaults.set(try JSONEncoder().encode(rules), forKey: Self.defaultsKey)
    }

    func resetToDefaults() {
        defaults.removeObject(forKey: Self.defaultsKey)
    }
}
