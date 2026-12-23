// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

enum PlanFeature: String, CaseIterable, Hashable {
    case privateRepositories
    case pullRequests
    case gitFlow
    case gitLFS
    case aiCommitMessage
    case repositoryChat
    case repositoryAIActions
    case aiConflictResolution
    case aiBringYourOwnKey
    case multipleProviderAccounts
    case branchMergeDetection
    case jiraIssues
    case hostedIssues
    case checkpoints
    case extendedCheckpointRetention
    case worktreeDashboard
    case reviewMode
}

/// What one plan gets for one feature.
enum PlanAccess: Equatable {
    case no
    case yes
    /// The next three depend on the repository the feature is used in.
    case publicRepositories
    case publicAndLocalRepositories
    case allRepositories
}

struct FeaturePlans: Equatable {
    let free: PlanAccess
    let pro: PlanAccess
}

struct FeatureAccessPolicy: Equatable {
    let features: [PlanFeature: FeaturePlans]

    func plans(for feature: PlanFeature) -> FeaturePlans {
        features[feature] ?? FeaturePlans(free: .no, pro: .no)
    }

    /// The plan matrix, and the only place that decides what Free and Pro get.
    /// A lifetime license counts as Pro. Changing it needs an app release.
    static let bundled = FeatureAccessPolicy(features: [
        //                                       Free                                         Pro
        .privateRepositories:      FeaturePlans(free: .no,                         pro: .allRepositories),
        .pullRequests:             FeaturePlans(free: .publicRepositories,         pro: .allRepositories),
        .hostedIssues:             FeaturePlans(free: .publicRepositories,         pro: .allRepositories),
        .gitLFS:                   FeaturePlans(free: .publicRepositories,         pro: .allRepositories),
        .gitFlow:                  FeaturePlans(free: .publicAndLocalRepositories, pro: .allRepositories),

        .aiCommitMessage:          FeaturePlans(free: .yes,                        pro: .yes),
        .repositoryChat:           FeaturePlans(free: .yes,                        pro: .yes),
        .repositoryAIActions:      FeaturePlans(free: .yes,                        pro: .yes),
        .aiConflictResolution:     FeaturePlans(free: .yes,                        pro: .yes),
        .aiBringYourOwnKey:        FeaturePlans(free: .yes,                        pro: .yes),

        .multipleProviderAccounts: FeaturePlans(free: .no,                         pro: .yes),
        .branchMergeDetection:     FeaturePlans(free: .no,                         pro: .yes),
        .jiraIssues:               FeaturePlans(free: .no,                         pro: .yes),

        // A safety net for agent edits, so every plan gets it in every repository. Pro extras get
        // their own entries; never gate restoring checkpoints that already exist.
        .checkpoints:              FeaturePlans(free: .yes,                        pro: .yes),
        // Free keeps automatic checkpoints for 6 hours, Pro for 3 days (WorkingTreeCheckpointRetentionPolicy).
        .extendedCheckpointRetention: FeaturePlans(free: .no,                      pro: .yes),
        .worktreeDashboard:        FeaturePlans(free: .no,                         pro: .yes),
        .reviewMode:               FeaturePlans(free: .no,                         pro: .yes),
    ])
}

enum RepositoryVisibility: String, Codable, Equatable {
    case local
    case `public`
    case `private`
    case unknown
}

enum FeatureAccessDenial: Equatable {
    case featureDisabled
    case requiresPro
    case repositoryVisibilityUnavailable
    case repositoryScopeNotAllowed
}

enum FeatureAccessDecision: Equatable {
    case allowed
    case denied(FeatureAccessDenial)

    var isAllowed: Bool {
        self == .allowed
    }
}
