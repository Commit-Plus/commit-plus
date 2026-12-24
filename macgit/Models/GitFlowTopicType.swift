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

/// Stable identity of a base branch entry, so topic types keep their references when it is renamed.
struct GitFlowBaseBranchID: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    static let main = GitFlowBaseBranchID(rawValue: "main")
    static let develop = GitFlowBaseBranchID(rawValue: "develop")
    static let production = GitFlowBaseBranchID(rawValue: "production")

    static func custom() -> GitFlowBaseBranchID {
        GitFlowBaseBranchID(rawValue: UUID().uuidString)
    }
}

/// A long-lived branch that topics start from or finish into.
struct GitFlowBaseBranch: Codable, Equatable, Identifiable, Sendable {
    var id: GitFlowBaseBranchID
    var name: String
}

/// Stable identity of a topic type. The built-in values keep their icons and issue suggestions.
struct GitFlowTopicID: RawRepresentable, Codable, Hashable, Sendable {
    let rawValue: String

    static let feature = GitFlowTopicID(rawValue: "feature")
    static let bugfix = GitFlowTopicID(rawValue: "bugfix")
    static let release = GitFlowTopicID(rawValue: "release")
    static let hotfix = GitFlowTopicID(rawValue: "hotfix")

    static func custom() -> GitFlowTopicID {
        GitFlowTopicID(rawValue: UUID().uuidString)
    }

    var systemImage: String {
        switch self {
        case .feature: "sparkles"
        case .bugfix: "ladybug"
        case .release: "shippingbox"
        case .hotfix: "bandage"
        default: "arrow.triangle.branch"
        }
    }
}

/// Named colors only, so a synced workflow never carries arbitrary color values.
enum GitFlowColor: String, CaseIterable, Codable, Identifiable, Sendable {
    case purple
    case blue
    case teal
    case green
    case yellow
    case orange
    case red
    case pink
    case brown
    case gray

    var id: String { rawValue }
    var displayName: String { rawValue.capitalized }
}

/// A kind of short-lived branch and how it starts and finishes.
struct GitFlowTopicType: Codable, Equatable, Identifiable, Sendable {
    var id: GitFlowTopicID
    var name: String
    var prefix: String
    var color: GitFlowColor
    var startBranchID: GitFlowBaseBranchID
    /// Integration order. Only merge commits support more than one target.
    var finishTargetIDs: [GitFlowBaseBranchID]
    var strategy: GitFlowTopicFinishStrategy
    var createsTag: Bool
}
