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

struct GitFlowConfiguration: Codable, Equatable {
    static let supportedSchemaVersion = 2

    /// The version the value was loaded from. Schema 1 (the fixed git-flow model) is converted on
    /// read and stays 1 until it is saved, which tells sync that no custom workflow was saved yet.
    private(set) var schemaVersion: Int
    var roleDisplayMode: GitFlowRoleDisplayMode
    var isEnabled: Bool
    var baseBranches: [GitFlowBaseBranch]
    var topicTypes: [GitFlowTopicType]
    var defaultStartDestination: GitFlowStartDestination
    var deleteLocalBranchOnFinish: Bool
    var removeLocalWorktreeOnFinish: Bool

    init(
        schemaVersion: Int = GitFlowConfiguration.supportedSchemaVersion,
        roleDisplayMode: GitFlowRoleDisplayMode = .full,
        isEnabled: Bool = false,
        baseBranches: [GitFlowBaseBranch],
        topicTypes: [GitFlowTopicType],
        defaultStartDestination: GitFlowStartDestination = .currentWorkingCopy,
        deleteLocalBranchOnFinish: Bool = true,
        removeLocalWorktreeOnFinish: Bool = false
    ) {
        self.schemaVersion = schemaVersion
        self.roleDisplayMode = roleDisplayMode
        self.isEnabled = isEnabled
        self.baseBranches = baseBranches
        self.topicTypes = topicTypes
        self.defaultStartDestination = defaultStartDestination
        self.deleteLocalBranchOnFinish = deleteLocalBranchOnFinish
        self.removeLocalWorktreeOnFinish = removeLocalWorktreeOnFinish
    }

    /// The git-flow model, described with the settings schema 1 offered.
    init(
        schemaVersion: Int = GitFlowConfiguration.supportedSchemaVersion,
        roleDisplayMode: GitFlowRoleDisplayMode = .full,
        isEnabled: Bool = false,
        mainBranch: String = "main",
        developBranch: String = "develop",
        featurePrefix: String = "feature/",
        bugfixPrefix: String = "bugfix/",
        releasePrefix: String = "release/",
        hotfixPrefix: String = "hotfix/",
        defaultStartDestination: GitFlowStartDestination = .currentWorkingCopy,
        topicFinishStrategy: GitFlowTopicFinishStrategy = .mergeNoFastForward,
        createReleaseTagOnFinish: Bool = true,
        deleteLocalBranchOnFinish: Bool = true,
        removeLocalWorktreeOnFinish: Bool = false,
        createHotfixTagOnFinish: Bool = true
    ) {
        self.init(
            schemaVersion: schemaVersion,
            roleDisplayMode: roleDisplayMode,
            isEnabled: isEnabled,
            baseBranches: [
                GitFlowBaseBranch(id: .main, name: mainBranch),
                GitFlowBaseBranch(id: .develop, name: developBranch)
            ],
            topicTypes: [
                GitFlowTopicType(
                    id: .feature, name: "Feature", prefix: featurePrefix, color: .purple,
                    startBranchID: .develop, finishTargetIDs: [.develop],
                    strategy: topicFinishStrategy, createsTag: false
                ),
                GitFlowTopicType(
                    id: .bugfix, name: "Bugfix", prefix: bugfixPrefix, color: .orange,
                    startBranchID: .develop, finishTargetIDs: [.develop],
                    strategy: topicFinishStrategy, createsTag: false
                ),
                GitFlowTopicType(
                    id: .release, name: "Release", prefix: releasePrefix, color: .green,
                    startBranchID: .develop, finishTargetIDs: [.main, .develop],
                    strategy: .mergeNoFastForward, createsTag: createReleaseTagOnFinish
                ),
                GitFlowTopicType(
                    id: .hotfix, name: "Hotfix", prefix: hotfixPrefix, color: .red,
                    startBranchID: .main, finishTargetIDs: [.main, .develop],
                    strategy: .mergeNoFastForward, createsTag: createHotfixTagOnFinish
                )
            ],
            defaultStartDestination: defaultStartDestination,
            deleteLocalBranchOnFinish: deleteLocalBranchOnFinish,
            removeLocalWorktreeOnFinish: removeLocalWorktreeOnFinish
        )
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, roleDisplayMode, isEnabled, baseBranches, topicTypes
        case defaultStartDestination, deleteLocalBranchOnFinish, removeLocalWorktreeOnFinish
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case mainBranch, developBranch, featurePrefix, bugfixPrefix, releasePrefix, hotfixPrefix
        case topicFinishStrategy, createReleaseTagOnFinish, createHotfixTagOnFinish
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        let roleDisplayMode = try container.decodeIfPresent(GitFlowRoleDisplayMode.self, forKey: .roleDisplayMode) ?? .full
        let isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        let startDestination = try container.decodeIfPresent(
            GitFlowStartDestination.self,
            forKey: .defaultStartDestination
        ) ?? .currentWorkingCopy
        let deleteLocalBranch = try container.decodeIfPresent(Bool.self, forKey: .deleteLocalBranchOnFinish) ?? true
        let removeLocalWorktree = try container.decodeIfPresent(Bool.self, forKey: .removeLocalWorktreeOnFinish) ?? false

        guard schemaVersion < 2 else {
            self.init(
                schemaVersion: schemaVersion,
                roleDisplayMode: roleDisplayMode,
                isEnabled: isEnabled,
                baseBranches: try container.decode([GitFlowBaseBranch].self, forKey: .baseBranches),
                topicTypes: try container.decode([GitFlowTopicType].self, forKey: .topicTypes),
                defaultStartDestination: startDestination,
                deleteLocalBranchOnFinish: deleteLocalBranch,
                removeLocalWorktreeOnFinish: removeLocalWorktree
            )
            return
        }

        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        self.init(
            schemaVersion: schemaVersion,
            roleDisplayMode: roleDisplayMode,
            isEnabled: isEnabled,
            mainBranch: try legacy.decodeIfPresent(String.self, forKey: .mainBranch) ?? "main",
            developBranch: try legacy.decodeIfPresent(String.self, forKey: .developBranch) ?? "develop",
            featurePrefix: try legacy.decodeIfPresent(String.self, forKey: .featurePrefix) ?? "feature/",
            bugfixPrefix: try legacy.decodeIfPresent(String.self, forKey: .bugfixPrefix) ?? "bugfix/",
            releasePrefix: try legacy.decodeIfPresent(String.self, forKey: .releasePrefix) ?? "release/",
            hotfixPrefix: try legacy.decodeIfPresent(String.self, forKey: .hotfixPrefix) ?? "hotfix/",
            defaultStartDestination: startDestination,
            topicFinishStrategy: try legacy.decodeIfPresent(
                GitFlowTopicFinishStrategy.self,
                forKey: .topicFinishStrategy
            ) ?? .mergeNoFastForward,
            createReleaseTagOnFinish: try legacy.decodeIfPresent(Bool.self, forKey: .createReleaseTagOnFinish) ?? true,
            deleteLocalBranchOnFinish: deleteLocalBranch,
            removeLocalWorktreeOnFinish: removeLocalWorktree,
            createHotfixTagOnFinish: try legacy.decodeIfPresent(Bool.self, forKey: .createHotfixTagOnFinish) ?? true
        )
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.supportedSchemaVersion, forKey: .schemaVersion)
        try container.encode(roleDisplayMode, forKey: .roleDisplayMode)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(baseBranches, forKey: .baseBranches)
        try container.encode(topicTypes, forKey: .topicTypes)
        try container.encode(defaultStartDestination, forKey: .defaultStartDestination)
        try container.encode(deleteLocalBranchOnFinish, forKey: .deleteLocalBranchOnFinish)
        try container.encode(removeLocalWorktreeOnFinish, forKey: .removeLocalWorktreeOnFinish)
    }

    var baseBranchNames: [String] { baseBranches.map(\.name) }

    func topicType(_ id: GitFlowTopicID) -> GitFlowTopicType? {
        topicTypes.first { $0.id == id }
    }

    func branchName(_ id: GitFlowBaseBranchID) -> String? {
        baseBranches.first { $0.id == id }?.name
    }

    func startBranch(for topic: GitFlowTopicType) -> String {
        branchName(topic.startBranchID) ?? ""
    }

    func finishTargets(for topic: GitFlowTopicType) -> [String] {
        topic.finishTargetIDs.compactMap(branchName)
    }

    /// Topic types that start from or finish into the base branch.
    func topicTypes(using id: GitFlowBaseBranchID) -> [GitFlowTopicType] {
        topicTypes.filter { $0.startBranchID == id || $0.finishTargetIDs.contains(id) }
    }

    func normalized() -> GitFlowConfiguration {
        GitFlowConfiguration(
            roleDisplayMode: roleDisplayMode,
            isEnabled: isEnabled,
            baseBranches: baseBranches.map {
                GitFlowBaseBranch(id: $0.id, name: $0.name.trimmingCharacters(in: .whitespacesAndNewlines))
            },
            topicTypes: topicTypes.map { topic in
                var topic = topic
                topic.name = topic.name.trimmingCharacters(in: .whitespacesAndNewlines)
                topic.prefix = Self.normalizedPrefix(topic.prefix)
                return topic
            },
            defaultStartDestination: defaultStartDestination,
            deleteLocalBranchOnFinish: deleteLocalBranchOnFinish,
            removeLocalWorktreeOnFinish: removeLocalWorktreeOnFinish
        )
    }

    private static func normalizedPrefix(_ prefix: String) -> String {
        let trimmed = prefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return trimmed.hasSuffix("/") ? trimmed : "\(trimmed)/"
    }
}
