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

struct GitFlowFinishCheckpoint: Codable, Equatable {
    static let supportedSchemaVersion = 2

    enum Step: String, Codable {
        case merge
        case squash
        case rebase
        case fastForward
    }

    var schemaVersion: Int
    var plan: GitFlowFinishPlan
    var sourceTip: String
    /// Finished targets, in plan order. The current target is the next one.
    var targetResults: [GitFlowFinishTargetResult]
    var createdTagName: String?
    var step: Step
    var rewrittenSourceTip: String?
    /// Tip of the current target before this step. Schema 1 recorded it only for rebase finishes.
    var targetTipBeforeIntegration: String?

    var currentTargetBranch: String? {
        plan.targetBranches.dropFirst(targetResults.count).first
    }

    init(
        schemaVersion: Int = GitFlowFinishCheckpoint.supportedSchemaVersion,
        plan: GitFlowFinishPlan,
        sourceTip: String,
        targetResults: [GitFlowFinishTargetResult] = [],
        createdTagName: String? = nil,
        step: Step,
        rewrittenSourceTip: String? = nil,
        targetTipBeforeIntegration: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.plan = plan
        self.sourceTip = sourceTip
        self.targetResults = targetResults
        self.createdTagName = createdTagName
        self.step = step
        self.rewrittenSourceTip = rewrittenSourceTip
        self.targetTipBeforeIntegration = targetTipBeforeIntegration
    }

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, plan, sourceTip, targetResults, createdTagName, step
        case rewrittenSourceTip, targetTipBeforeIntegration
    }

    private enum LegacyCodingKeys: String, CodingKey {
        case phase
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try container.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        plan = try container.decode(GitFlowFinishPlan.self, forKey: .plan)
        sourceTip = try container.decode(String.self, forKey: .sourceTip)
        targetResults = try container.decodeIfPresent(
            [GitFlowFinishTargetResult].self,
            forKey: .targetResults
        ) ?? []
        createdTagName = try container.decodeIfPresent(String.self, forKey: .createdTagName)
        rewrittenSourceTip = try container.decodeIfPresent(String.self, forKey: .rewrittenSourceTip)
        targetTipBeforeIntegration = try container.decodeIfPresent(
            String.self,
            forKey: .targetTipBeforeIntegration
        )
        if schemaVersion >= 2 {
            step = try container.decode(Step.self, forKey: .step)
        } else {
            let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
            let phase = try legacy.decode(String.self, forKey: .phase)
            switch phase {
            case "primaryMerge", "secondaryMerge": step = .merge
            case "topicRebase": step = .rebase
            case "topicFastForward": step = .fastForward
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .phase, in: legacy, debugDescription: "Unknown finish phase."
                )
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.supportedSchemaVersion, forKey: .schemaVersion)
        try container.encode(plan, forKey: .plan)
        try container.encode(sourceTip, forKey: .sourceTip)
        try container.encode(targetResults, forKey: .targetResults)
        try container.encodeIfPresent(createdTagName, forKey: .createdTagName)
        try container.encode(step, forKey: .step)
        try container.encodeIfPresent(rewrittenSourceTip, forKey: .rewrittenSourceTip)
        try container.encodeIfPresent(targetTipBeforeIntegration, forKey: .targetTipBeforeIntegration)
    }
}
