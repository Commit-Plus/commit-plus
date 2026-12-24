// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

/// Files written by app versions that only supported the fixed Git Flow model (schema 1).
enum GitWorkflowLegacyFixtures {
    static let configuration = Data(#"""
    {
      "bugfixPrefix" : "fix/",
      "createHotfixTagOnFinish" : true,
      "createReleaseTagOnFinish" : false,
      "defaultStartDestination" : "newWorktree",
      "deleteLocalBranchOnFinish" : false,
      "developBranch" : "next",
      "featurePrefix" : "feat/",
      "hotfixPrefix" : "urgent/",
      "isEnabled" : true,
      "mainBranch" : "trunk",
      "releasePrefix" : "ship/",
      "removeLocalWorktreeOnFinish" : true,
      "roleDisplayMode" : "initial",
      "schemaVersion" : 1,
      "topicFinishStrategy" : "rebaseFastForward"
    }
    """#.utf8)

    static func releaseCheckpoint(sourceTip: String, targetResults: String = "", phase: String) -> Data {
        Data(#"""
        {
          "phase" : "\#(phase)",
          "plan" : {
            "createTag" : true,
            "deleteSourceBranch" : true,
            "kind" : "release",
            "primaryTargetBranch" : "main",
            "removeWorktree" : false,
            "secondaryTargetBranch" : "develop",
            "sourceBranch" : "release/2.0",
            "strategy" : "mergeNoFastForward",
            "tagName" : "2.0"
          },
          "schemaVersion" : 1,
          "sourceTip" : "\#(sourceTip)",
          "targetResults" : [\#(targetResults)]
        }
        """#.utf8)
    }

    static func featureRebaseCheckpoint(
        sourceTip: String,
        targetTip: String,
        rewrittenTip: String? = nil,
        phase: String
    ) -> Data {
        let rewritten = rewrittenTip.map { #""rewrittenSourceTip" : "\#($0)","# } ?? ""
        return Data(#"""
        {
          "phase" : "\#(phase)",
          "plan" : {
            "createTag" : false,
            "deleteSourceBranch" : true,
            "kind" : "feature",
            "primaryTargetBranch" : "develop",
            "removeWorktree" : false,
            "sourceBranch" : "feature/search",
            "strategy" : "rebaseFastForward"
          },
          \#(rewritten)
          "schemaVersion" : 1,
          "sourceTip" : "\#(sourceTip)",
          "targetResults" : [],
          "targetTipBeforeIntegration" : "\#(targetTip)"
        }
        """#.utf8)
    }

    static func targetResult(branch: String, before: String, after: String) -> String {
        #"{ "branch" : "\#(branch)", "tipAfterMerge" : "\#(after)", "tipBeforeMerge" : "\#(before)" }"#
    }
}
