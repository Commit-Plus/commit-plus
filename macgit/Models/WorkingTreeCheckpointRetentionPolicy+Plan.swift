// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

extension WorkingTreeCheckpointRetentionPolicy {
    /// The policy for the account's plan. While the plan is still loading, a Pro account can look
    /// like Free, so the longer Pro policy is used until the plan is known: pruning deletes
    /// checkpoints and cannot be undone.
    nonisolated static func forPlan(extendedRetention: FeatureAccessDecision, isPlanKnown: Bool) -> Self {
        if extendedRetention == .allowed || !isPlanKnown { return .pro }
        return .free
    }
}
