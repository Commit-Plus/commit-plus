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

final class GitFlowFinishPlan: Identifiable, Codable, Equatable, Sendable {
    let topicID: GitFlowTopicID
    let topicName: String
    let sourceBranch: String
    /// Integration order.
    let targetBranches: [String]
    let tagName: String?
    let createTag: Bool
    let deleteSourceBranch: Bool
    let worktreePath: URL?
    let removeWorktree: Bool
    let strategy: GitFlowTopicFinishStrategy
    /// Message of the squash commit; other strategies ignore it.
    let commitMessage: String?

    var id: String { "\(topicID.rawValue):\(sourceBranch)" }

    var firstTargetBranch: String { targetBranches.first ?? "" }

    var finishMessage: String { "Finish \(topicName.lowercased()) '\(sourceBranch)'" }

    var squashMessage: String {
        let message = commitMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return message.isEmpty ? finishMessage : message
    }

    func tagMessage(for tagName: String) -> String { "\(topicName) \(tagName)" }

    init(
        topicID: GitFlowTopicID,
        topicName: String? = nil,
        sourceBranch: String,
        targetBranches: [String],
        tagName: String? = nil,
        createTag: Bool = false,
        deleteSourceBranch: Bool,
        worktreePath: URL? = nil,
        removeWorktree: Bool = false,
        strategy: GitFlowTopicFinishStrategy = .mergeNoFastForward,
        commitMessage: String? = nil
    ) {
        self.topicID = topicID
        self.topicName = topicName ?? topicID.rawValue.capitalized
        self.sourceBranch = sourceBranch
        self.targetBranches = targetBranches
        self.tagName = tagName
        self.createTag = createTag
        self.deleteSourceBranch = deleteSourceBranch
        self.worktreePath = worktreePath
        self.removeWorktree = removeWorktree
        self.strategy = targetBranches.count > 1 ? .mergeNoFastForward : strategy
        self.commitMessage = commitMessage
    }

    static func == (lhs: GitFlowFinishPlan, rhs: GitFlowFinishPlan) -> Bool {
        lhs.topicID == rhs.topicID
            && lhs.topicName == rhs.topicName
            && lhs.sourceBranch == rhs.sourceBranch
            && lhs.targetBranches == rhs.targetBranches
            && lhs.tagName == rhs.tagName
            && lhs.createTag == rhs.createTag
            && lhs.deleteSourceBranch == rhs.deleteSourceBranch
            && lhs.worktreePath == rhs.worktreePath
            && lhs.removeWorktree == rhs.removeWorktree
            && lhs.strategy == rhs.strategy
            && lhs.commitMessage == rhs.commitMessage
    }

    func normalizedForExecution() -> GitFlowFinishPlan {
        GitFlowFinishPlan(
            topicID: topicID,
            topicName: topicName,
            sourceBranch: sourceBranch,
            targetBranches: targetBranches,
            tagName: createTag
                ? tagName?.trimmingCharacters(in: .whitespacesAndNewlines)
                : nil,
            createTag: createTag,
            deleteSourceBranch: deleteSourceBranch,
            worktreePath: worktreePath,
            removeWorktree: removeWorktree,
            strategy: strategy,
            commitMessage: strategy == .squash ? squashMessage : nil
        )
    }

    private enum CodingKeys: String, CodingKey {
        case topicID, topicName, sourceBranch, targetBranches, tagName, createTag
        case deleteSourceBranch, strategy, worktreePath, removeWorktree, commitMessage
    }

    /// Keys of plans saved in schema 1 checkpoints.
    private enum LegacyCodingKeys: String, CodingKey {
        case kind, primaryTargetBranch, secondaryTargetBranch
    }

    convenience init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyCodingKeys.self)
        let topicID: GitFlowTopicID
        let targetBranches: [String]
        if let kind = try legacy.decodeIfPresent(GitFlowTopicID.self, forKey: .kind) {
            topicID = kind
            targetBranches = [try legacy.decode(String.self, forKey: .primaryTargetBranch)]
                + [try legacy.decodeIfPresent(String.self, forKey: .secondaryTargetBranch)].compactMap { $0 }
        } else {
            topicID = try container.decode(GitFlowTopicID.self, forKey: .topicID)
            targetBranches = try container.decode([String].self, forKey: .targetBranches)
        }
        guard !targetBranches.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .targetBranches, in: container, debugDescription: "A finish needs a target branch."
            )
        }
        self.init(
            topicID: topicID,
            topicName: try container.decodeIfPresent(String.self, forKey: .topicName),
            sourceBranch: try container.decode(String.self, forKey: .sourceBranch),
            targetBranches: targetBranches,
            tagName: try container.decodeIfPresent(String.self, forKey: .tagName),
            createTag: try container.decodeIfPresent(Bool.self, forKey: .createTag) ?? false,
            deleteSourceBranch: try container.decodeIfPresent(Bool.self, forKey: .deleteSourceBranch) ?? true,
            worktreePath: try container.decodeIfPresent(URL.self, forKey: .worktreePath),
            removeWorktree: try container.decodeIfPresent(Bool.self, forKey: .removeWorktree) ?? false,
            strategy: try container.decodeIfPresent(GitFlowTopicFinishStrategy.self, forKey: .strategy) ?? .mergeNoFastForward,
            commitMessage: try container.decodeIfPresent(String.self, forKey: .commitMessage)
        )
    }
}

struct GitFlowFinishResult: Equatable {
    let plan: GitFlowFinishPlan
    let sourceTip: String
    let targetResults: [GitFlowFinishTargetResult]
    let createdTagName: String?
    let didDeleteSourceBranch: Bool
    let deletionWarning: String?
    /// Set when the finish rebased the topic branch.
    let rewrittenSourceTip: String?

    /// The commit that was integrated.
    var finalSourceTip: String { rewrittenSourceTip ?? sourceTip }

    /// Every expectation is checked before the first ref moves, so a refused undo changes nothing.
    var undoOperation: GitUndoOperation {
        var operations: [GitUndoOperation] = [
            .requireCleanWorkingTree,
            didDeleteSourceBranch
                ? .requireLocalBranchAbsent(plan.sourceBranch)
                : .requireLocalBranchTip(name: plan.sourceBranch, expectedTip: finalSourceTip)
        ]
        operations += targetResults.map { .requireLocalBranchTip(name: $0.branch, expectedTip: $0.tipAfterMerge) }
        if let createdTagName, let target = targetResults.first {
            operations.append(.deleteTag(name: createdTagName, expectedTarget: target.tipAfterMerge))
        }
        for target in targetResults.reversed() {
            operations.append(.checkoutRef(ref: target.branch))
            operations.append(.resetHead(target: target.tipBeforeMerge, mode: .hard, expectedHead: target.tipAfterMerge))
        }
        if didDeleteSourceBranch {
            operations.append(.createLocalBranch(name: plan.sourceBranch, startPoint: sourceTip, checkout: true))
        } else {
            if let rewrittenSourceTip, rewrittenSourceTip != sourceTip {
                operations.append(.updateLocalBranch(
                    name: plan.sourceBranch, newTip: sourceTip, expectedTip: rewrittenSourceTip
                ))
            }
            operations.append(.checkoutRef(ref: plan.sourceBranch))
        }
        return .sequence(operations)
    }

    /// Moves the targets back to the recorded commits instead of integrating again, so commits and
    /// the tag are the same as before the undo.
    var redoOperation: GitUndoOperation {
        var operations: [GitUndoOperation] = [
            .requireCleanWorkingTree,
            .requireLocalBranchTip(name: plan.sourceBranch, expectedTip: sourceTip)
        ]
        operations += targetResults.map { .requireLocalBranchTip(name: $0.branch, expectedTip: $0.tipBeforeMerge) }
        if let createdTagName, let target = targetResults.first {
            operations.append(.createTag(
                name: createdTagName,
                commit: target.tipAfterMerge,
                annotated: true,
                message: plan.tagMessage(for: createdTagName)
            ))
        }
        for target in targetResults {
            operations.append(.checkoutRef(ref: target.branch))
            operations.append(.resetHead(target: target.tipAfterMerge, mode: .hard, expectedHead: target.tipBeforeMerge))
        }
        if didDeleteSourceBranch {
            operations.append(.deleteLocalBranch(name: plan.sourceBranch, force: true, expectedTip: sourceTip))
        } else if let rewrittenSourceTip, rewrittenSourceTip != sourceTip {
            operations.append(.updateLocalBranch(
                name: plan.sourceBranch, newTip: rewrittenSourceTip, expectedTip: sourceTip
            ))
        }
        return .sequence(operations)
    }
}

struct GitFlowFinishTargetResult: Codable, Equatable {
    let branch: String
    let tipBeforeMerge: String
    let tipAfterMerge: String
}
