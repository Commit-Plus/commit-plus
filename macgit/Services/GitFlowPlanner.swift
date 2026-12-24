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

enum GitFlowPlannerError: LocalizedError, Equatable {
    case disabled
    case unknownTopicType
    case emptyTopicName
    case invalidConfiguration(String)

    var errorDescription: String? {
        switch self {
        case .disabled:
            return "The workflow is not enabled for this repository."
        case .unknownTopicType:
            return "The workflow changed and no longer has this topic type."
        case .emptyTopicName:
            return "Enter a name for the new branch."
        case .invalidConfiguration(let message):
            return message
        }
    }
}

struct GitFlowPlanner {
    static let maximumBaseBranches = 10
    static let maximumTopicTypes = 12
    static let maximumFinishTargets = 5
    /// Topic type names label sidebar rows and menu items.
    static let maximumTopicNameLength = 24
    static let maximumBranchNameLength = 255

    func startPlan(
        topicID: GitFlowTopicID,
        topicName: String,
        configuration: GitFlowConfiguration,
        destination: GitFlowStartDestination? = nil,
        worktreePath: URL? = nil,
        worktreeLabel: String? = nil
    ) throws -> GitFlowStartPlan {
        let configuration = configuration.normalized()
        guard configuration.isEnabled else { throw GitFlowPlannerError.disabled }
        try validate(configuration)
        guard let topic = configuration.topicType(topicID) else { throw GitFlowPlannerError.unknownTopicType }

        let name = topicName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw GitFlowPlannerError.emptyTopicName }

        let resolvedDestination = destination ?? configuration.defaultStartDestination
        return GitFlowStartPlan(
            topicID: topicID,
            topicName: topic.name,
            branchName: topic.prefix + name,
            baseBranch: configuration.startBranch(for: topic),
            destination: resolvedDestination,
            worktreePath: resolvedDestination == .newWorktree ? worktreePath?.standardizedFileURL : nil,
            worktreeLabel: resolvedDestination == .newWorktree
                ? Self.trimmedOptional(worktreeLabel)
                : nil
        )
    }

    /// The topic type a branch belongs to. Base branches never count as topics, and the longest
    /// matching prefix wins.
    func topicType(
        for branch: String,
        configuration: GitFlowConfiguration
    ) -> GitFlowTopicType? {
        let configuration = configuration.normalized()
        guard !configuration.baseBranchNames.contains(branch) else { return nil }
        return configuration.topicTypes
            .filter { !$0.prefix.isEmpty && branch.hasPrefix($0.prefix) && branch.count > $0.prefix.count }
            .max { $0.prefix.count < $1.prefix.count }
    }

    func finishPlan(
        topicID: GitFlowTopicID,
        currentBranch: String,
        configuration: GitFlowConfiguration,
        deleteSourceBranch: Bool? = nil,
        worktreePath: URL? = nil
    ) throws -> GitFlowFinishPlan {
        let configuration = configuration.normalized()
        guard configuration.isEnabled else { throw GitFlowPlannerError.disabled }
        try validate(configuration)
        guard let topic = configuration.topicType(topicID) else { throw GitFlowPlannerError.unknownTopicType }
        guard topicType(for: currentBranch, configuration: configuration)?.id == topicID else {
            throw GitFlowPlannerError.invalidConfiguration(
                "Check out a \(topic.name) branch before finishing it."
            )
        }

        return GitFlowFinishPlan(
            topicID: topicID,
            topicName: topic.name,
            sourceBranch: currentBranch,
            targetBranches: configuration.finishTargets(for: topic),
            tagName: String(currentBranch.dropFirst(topic.prefix.count)),
            createTag: topic.createsTag,
            deleteSourceBranch: deleteSourceBranch ?? configuration.deleteLocalBranchOnFinish,
            worktreePath: worktreePath,
            removeWorktree: worktreePath != nil && configuration.removeLocalWorktreeOnFinish,
            strategy: topic.strategy
        )
    }

    func validate(_ configuration: GitFlowConfiguration) throws {
        let configuration = configuration.normalized()
        try validateBaseBranches(configuration.baseBranches)
        try validatePrefixes(configuration.topicTypes)

        guard (1...Self.maximumTopicTypes).contains(configuration.topicTypes.count) else {
            throw invalid("Add between 1 and \(Self.maximumTopicTypes) topic types.")
        }
        var names: Set<String> = []
        var ids: Set<GitFlowTopicID> = []
        for topic in configuration.topicTypes {
            guard !topic.name.isEmpty else { throw invalid("Every topic type must have a name.") }
            guard topic.name.count <= Self.maximumTopicNameLength else {
                throw invalid("The topic type name '\(topic.name)' is too long. Use up to \(Self.maximumTopicNameLength) characters.")
            }
            guard names.insert(topic.name.lowercased()).inserted, ids.insert(topic.id).inserted else {
                throw invalid("The topic type '\(topic.name)' is listed more than once.")
            }
            try validateBranches(of: topic, in: configuration)
        }
    }

    func validate(_ configuration: GitFlowConfiguration, in repositoryURL: URL) async throws {
        let configuration = configuration.normalized()
        try validate(configuration)
        let git = GitStatusService.shared
        let branches = await git.localBranches(in: repositoryURL)
        for name in configuration.baseBranchNames {
            guard branches.contains(name) else {
                throw invalid("The base branch '\(name)' does not exist.")
            }
        }
        for topic in configuration.topicTypes {
            guard await git.isValidBranchName(topic.prefix + "topic", in: repositoryURL) else {
                throw invalid("The \(topic.name) prefix does not produce valid Git branch names.")
            }
        }
    }

    private func validateBaseBranches(_ baseBranches: [GitFlowBaseBranch]) throws {
        guard (1...Self.maximumBaseBranches).contains(baseBranches.count) else {
            throw invalid("Add between 1 and \(Self.maximumBaseBranches) base branches.")
        }
        var names: Set<String> = []
        var ids: Set<GitFlowBaseBranchID> = []
        for branch in baseBranches {
            guard !branch.name.isEmpty else { throw invalid("Select a branch for every base branch.") }
            guard branch.name.count <= Self.maximumBranchNameLength else {
                throw invalid("The base branch name '\(branch.name)' is too long.")
            }
            guard names.insert(branch.name).inserted, ids.insert(branch.id).inserted else {
                throw invalid("The base branch '\(branch.name)' is listed more than once.")
            }
        }
    }

    private func validatePrefixes(_ topicTypes: [GitFlowTopicType]) throws {
        let prefixes = topicTypes.map(\.prefix)
        guard prefixes.allSatisfy({ !$0.isEmpty }) else {
            throw invalid("Every topic type prefix must have a value.")
        }
        guard prefixes.allSatisfy({ $0.count <= Self.maximumBranchNameLength }) else {
            throw invalid("A topic type prefix is too long.")
        }
        guard Set(prefixes).count == prefixes.count else {
            throw invalid("Topic type prefixes must be unique.")
        }
        for prefix in prefixes where prefixes.contains(where: { $0 != prefix && $0.hasPrefix(prefix) }) {
            throw invalid("Topic type prefixes must not overlap. Choose clearly distinct prefix paths.")
        }
    }

    private func validateBranches(of topic: GitFlowTopicType, in configuration: GitFlowConfiguration) throws {
        guard configuration.branchName(topic.startBranchID) != nil else {
            throw invalid("Select a base branch that \(topic.name) starts from.")
        }
        let targets = topic.finishTargetIDs
        guard (1...Self.maximumFinishTargets).contains(targets.count) else {
            throw invalid("\(topic.name) must finish into 1 to \(Self.maximumFinishTargets) base branches.")
        }
        guard Set(targets).count == targets.count,
              targets.allSatisfy({ configuration.branchName($0) != nil }) else {
            throw invalid("\(topic.name) must finish into different base branches of this workflow.")
        }
        guard targets.count == 1 || topic.strategy == .mergeNoFastForward else {
            throw invalid("\(topic.name) finishes into several branches. Only merge commits support several targets.")
        }
    }

    private func invalid(_ message: String) -> GitFlowPlannerError {
        .invalidConfiguration(message)
    }

    private static func trimmedOptional(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}
