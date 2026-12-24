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

enum GitFlowCloudConfigurationDocumentError: LocalizedError, Equatable {
    case invalidDocument
    case unsupportedVersion(Int)
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .invalidDocument:
            return "The synced workflow is malformed."
        case .unsupportedVersion:
            return "The synced workflow was saved by a newer version of Commit+. Update Commit+ to sync it."
        case .tooLarge:
            return "The workflow is too large to sync."
        }
    }
}

/// The part of a repository's workflow that syncs. Machine preferences and recovery state stay local.
struct GitFlowCloudConfiguration: Equatable {
    static let schemaVersion = 1
    /// Mirrored by the Firestore rules.
    static let maximumDefinitionLength = 32_768

    var canonicalKey: String
    var isEnabled: Bool
    var roleDisplayMode: GitFlowRoleDisplayMode
    var baseBranches: [GitFlowBaseBranch]
    var topicTypes: [GitFlowTopicType]

    init(configuration: GitFlowConfiguration, canonicalKey: String) {
        let normalized = configuration.normalized()
        self.canonicalKey = canonicalKey
        isEnabled = normalized.isEnabled
        roleDisplayMode = normalized.roleDisplayMode
        baseBranches = normalized.baseBranches
        topicTypes = normalized.topicTypes
    }

    func applying(to localConfiguration: GitFlowConfiguration) -> GitFlowConfiguration {
        GitFlowConfiguration(
            roleDisplayMode: roleDisplayMode,
            isEnabled: isEnabled,
            baseBranches: baseBranches,
            topicTypes: topicTypes,
            defaultStartDestination: localConfiguration.defaultStartDestination,
            deleteLocalBranchOnFinish: localConfiguration.deleteLocalBranchOnFinish,
            removeLocalWorktreeOnFinish: localConfiguration.removeLocalWorktreeOnFinish
        ).normalized()
    }
}

/// Field mapping of `users/{uid}/gitWorkflowConfigurations/{repositoryID}`. Base branches and topic
/// types are one JSON string because security rules cannot check the items of a list.
enum GitFlowCloudConfigurationDocument {
    private struct Definition: Codable {
        var baseBranches: [GitFlowBaseBranch]
        var topicTypes: [GitFlowTopicType]
    }

    private static let keys: Set<String> = [
        "schemaVersion", "canonicalKey", "isEnabled", "roleDisplayMode", "definition", "updatedAt",
    ]

    static func encode(_ configuration: GitFlowCloudConfiguration, updatedAt: Any) throws -> [String: Any] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let definition = String(
            decoding: try encoder.encode(Definition(
                baseBranches: configuration.baseBranches,
                topicTypes: configuration.topicTypes
            )),
            as: UTF8.self
        )
        guard definition.unicodeScalars.count <= GitFlowCloudConfiguration.maximumDefinitionLength else {
            throw GitFlowCloudConfigurationDocumentError.tooLarge
        }
        return [
            "schemaVersion": GitFlowCloudConfiguration.schemaVersion,
            "canonicalKey": configuration.canonicalKey,
            "isEnabled": configuration.isEnabled,
            "roleDisplayMode": configuration.roleDisplayMode.rawValue,
            "definition": definition,
            "updatedAt": updatedAt,
        ]
    }

    static func decode(_ data: [String: Any]?) throws -> GitFlowCloudConfiguration {
        guard let data else { throw GitFlowCloudConfigurationDocumentError.invalidDocument }
        try requireSupportedVersion(data)
        guard Set(data.keys) == keys,
              let canonicalKey = data["canonicalKey"] as? String,
              !canonicalKey.isEmpty,
              let isEnabled = data["isEnabled"] as? Bool,
              let modeValue = data["roleDisplayMode"] as? String,
              let roleDisplayMode = GitFlowRoleDisplayMode(rawValue: modeValue),
              let definitionText = data["definition"] as? String,
              definitionText.unicodeScalars.count <= GitFlowCloudConfiguration.maximumDefinitionLength,
              let definition = try? JSONDecoder().decode(Definition.self, from: Data(definitionText.utf8)) else {
            throw GitFlowCloudConfigurationDocumentError.invalidDocument
        }
        return GitFlowCloudConfiguration(
            configuration: GitFlowConfiguration(
                roleDisplayMode: roleDisplayMode,
                isEnabled: isEnabled,
                baseBranches: definition.baseBranches,
                topicTypes: definition.topicTypes
            ),
            canonicalKey: canonicalKey
        )
    }

    /// Also checked before saving, so an older app never replaces a newer document.
    static func requireSupportedVersion(_ data: [String: Any]) throws {
        guard let version = data["schemaVersion"] as? Int else {
            throw GitFlowCloudConfigurationDocumentError.invalidDocument
        }
        guard version <= GitFlowCloudConfiguration.schemaVersion else {
            throw GitFlowCloudConfigurationDocumentError.unsupportedVersion(version)
        }
    }
}

/// Read-only access to `users/{uid}/gitFlowConfigurations/{repositoryID}`, which app versions with
/// the fixed Git Flow model still read and write.
enum LegacyGitFlowCloudConfigurationDocument {
    private static let allowedKeys: Set<String> = [
        "roleDisplayMode", "schemaVersion", "canonicalKey", "isEnabled", "mainBranch", "developBranch",
        "featurePrefix", "bugfixPrefix", "releasePrefix", "hotfixPrefix", "topicFinishStrategy",
        "createReleaseTagOnFinish", "createHotfixTagOnFinish", "updatedAt",
    ]

    static func decode(_ data: [String: Any]?) throws -> GitFlowCloudConfiguration {
        guard let data,
              Set(data.keys).isSubset(of: allowedKeys),
              data["schemaVersion"] as? Int == 1,
              let canonicalKey = data["canonicalKey"] as? String,
              !canonicalKey.isEmpty,
              let isEnabled = data["isEnabled"] as? Bool,
              let mainBranch = data["mainBranch"] as? String,
              !mainBranch.isEmpty,
              let developBranch = data["developBranch"] as? String,
              !developBranch.isEmpty,
              let featurePrefix = data["featurePrefix"] as? String,
              let bugfixPrefix = data["bugfixPrefix"] as? String,
              let releasePrefix = data["releasePrefix"] as? String,
              let hotfixPrefix = data["hotfixPrefix"] as? String,
              let strategyValue = data["topicFinishStrategy"] as? String,
              let strategy = GitFlowTopicFinishStrategy(rawValue: strategyValue),
              let createReleaseTag = data["createReleaseTagOnFinish"] as? Bool,
              let createHotfixTag = data["createHotfixTagOnFinish"] as? Bool else {
            throw GitFlowCloudConfigurationDocumentError.invalidDocument
        }
        // Documents written before branch labels were configurable have no display mode.
        let modeValue = data["roleDisplayMode"] ?? GitFlowRoleDisplayMode.full.rawValue
        guard let roleDisplayMode = (modeValue as? String).flatMap(GitFlowRoleDisplayMode.init(rawValue:)) else {
            throw GitFlowCloudConfigurationDocumentError.invalidDocument
        }
        return GitFlowCloudConfiguration(
            configuration: GitFlowConfiguration(
                roleDisplayMode: roleDisplayMode,
                isEnabled: isEnabled,
                mainBranch: mainBranch,
                developBranch: developBranch,
                featurePrefix: featurePrefix,
                bugfixPrefix: bugfixPrefix,
                releasePrefix: releasePrefix,
                hotfixPrefix: hotfixPrefix,
                topicFinishStrategy: strategy,
                createReleaseTagOnFinish: createReleaseTag,
                createHotfixTagOnFinish: createHotfixTag
            ),
            canonicalKey: canonicalKey
        )
    }
}
