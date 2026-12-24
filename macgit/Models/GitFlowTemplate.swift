// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Starting points for a workflow. Applying one edits the configuration; it is not stored.
enum GitFlowTemplate: CaseIterable, Identifiable {
    case gitFlow
    case gitHubFlow
    case gitLabFlow

    var id: Self { self }

    var displayName: String {
        switch self {
        case .gitFlow: "git-flow"
        case .gitHubFlow: "GitHub Flow"
        case .gitLabFlow: "GitLab Flow"
        }
    }

    static func suggested(for branches: [String]) -> GitFlowTemplate {
        if branches.contains("develop") { return .gitFlow }
        if branches.contains("production") { return .gitLabFlow }
        return .gitHubFlow
    }

    static func mainBranch(in branches: [String]) -> String {
        if branches.contains("main") { return "main" }
        if branches.contains("master") { return "master" }
        return branches.first { $0 != "develop" && $0 != "production" } ?? "main"
    }

    /// Replaces base branches and topic types and keeps every other preference.
    func apply(to configuration: inout GitFlowConfiguration, mainBranch: String) {
        switch self {
        case .gitFlow:
            let model = GitFlowConfiguration(mainBranch: mainBranch)
            configuration.baseBranches = model.baseBranches
            configuration.topicTypes = model.topicTypes
        case .gitHubFlow:
            configuration.baseBranches = [GitFlowBaseBranch(id: .main, name: mainBranch)]
            configuration.topicTypes = Self.mainlineTopics(strategy: .squash)
        case .gitLabFlow:
            configuration.baseBranches = [
                GitFlowBaseBranch(id: .main, name: mainBranch),
                GitFlowBaseBranch(id: .production, name: "production")
            ]
            configuration.topicTypes = Self.mainlineTopics(strategy: .mergeNoFastForward)
        }
    }

    private static func mainlineTopics(strategy: GitFlowTopicFinishStrategy) -> [GitFlowTopicType] {
        [
            GitFlowTopicType(
                id: .feature, name: "Feature", prefix: "feature/", color: .purple,
                startBranchID: .main, finishTargetIDs: [.main], strategy: strategy, createsTag: false
            ),
            GitFlowTopicType(
                id: .bugfix, name: "Bugfix", prefix: "bugfix/", color: .orange,
                startBranchID: .main, finishTargetIDs: [.main], strategy: strategy, createsTag: false
            )
        ]
    }
}

extension GitFlowConfiguration {
    /// A disabled workflow for a repository that has none yet, based on its local branches.
    static func detected(branches: [String]) -> GitFlowConfiguration {
        var configuration = GitFlowConfiguration()
        GitFlowTemplate.suggested(for: branches)
            .apply(to: &configuration, mainBranch: GitFlowTemplate.mainBranch(in: branches))
        return configuration
    }
}
