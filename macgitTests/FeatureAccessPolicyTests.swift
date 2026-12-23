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

import XCTest
@testable import macgit

final class FeatureAccessPolicyTests: XCTestCase {
    func testMatrixListsEveryFeature() {
        XCTAssertEqual(Set(FeatureAccessPolicy.bundled.features.keys), Set(PlanFeature.allCases))
    }

    func testEveryAIFeatureIsFree() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        for feature in [PlanFeature.aiCommitMessage, .repositoryChat, .repositoryAIActions, .aiConflictResolution, .aiBringYourOwnKey] {
            XCTAssertEqual(resolver.decision(for: feature, entitlement: .free), .allowed)
        }
    }

    func testCheckpointsAreFreeInEveryRepository() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        for visibility in [RepositoryVisibility.local, .public, .private, .unknown] {
            XCTAssertEqual(
                resolver.decision(for: .checkpoints, entitlement: .free, repositoryVisibility: visibility),
                .allowed, "\(visibility)"
            )
        }
    }

    func testLongerCheckpointHistoryIsPro() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(
            resolver.decision(for: .extendedCheckpointRetention, entitlement: .free), .denied(.requiresPro)
        )
        XCTAssertEqual(resolver.decision(for: .extendedCheckpointRetention, entitlement: .lifetimeLicense), .allowed)
    }

    func testBundledPolicyMatchesReleasePlanMatrix() {
        let resolver = FeatureAccessResolver(policy: .bundled)

        XCTAssertEqual(
            resolver.decision(
                for: .privateRepositories,
                entitlement: .free,
                repositoryVisibility: .private
            ),
            .denied(.requiresPro)
        )
        XCTAssertEqual(
            resolver.decision(
                for: .pullRequests,
                entitlement: .free,
                repositoryVisibility: .public
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(
                for: .pullRequests,
                entitlement: .free,
                repositoryVisibility: .private
            ),
            .denied(.requiresPro)
        )
        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: .free,
                repositoryVisibility: .local
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(for: .aiCommitMessage, entitlement: .free),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(for: .multipleProviderAccounts, entitlement: .free),
            .denied(.requiresPro)
        )
        XCTAssertEqual(
            resolver.decision(for: .multipleProviderAccounts, entitlement: activePro),
            .allowed
        )
    }

    func testGitLFSPlanAndRepositoryMatrix() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        for entitlement in [AccountEntitlement.free, inactivePro] {
            XCTAssertEqual(resolver.decision(for: .gitLFS, entitlement: entitlement, repositoryVisibility: .public), .allowed)
            for visibility in [RepositoryVisibility.private, .local] {
                XCTAssertEqual(resolver.decision(for: .gitLFS, entitlement: entitlement, repositoryVisibility: visibility), .denied(.requiresPro))
            }
        }
        for visibility in [RepositoryVisibility.public, .private, .local] {
            XCTAssertEqual(resolver.decision(for: .gitLFS, entitlement: activePro, repositoryVisibility: visibility), .allowed)
        }
        for entitlement in [AccountEntitlement.free, activePro] {
            XCTAssertEqual(resolver.decision(for: .gitLFS, entitlement: entitlement, repositoryVisibility: .unknown), .denied(.repositoryVisibilityUnavailable))
        }
    }

    func testOnlyActiveProEntitlementReceivesProRules() {
        let resolver = FeatureAccessResolver(policy: .bundled)

        XCTAssertEqual(
            resolver.decision(
                for: .privateRepositories,
                entitlement: activePro,
                repositoryVisibility: .private
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(
                for: .privateRepositories,
                entitlement: inactivePro,
                repositoryVisibility: .private
            ),
            .denied(.requiresPro)
        )
    }

    func testUnknownVisibilityFailsClosedForScopedFreeFeature() {
        let resolver = FeatureAccessResolver(policy: .bundled)

        XCTAssertEqual(
            resolver.decision(
                for: .pullRequests,
                entitlement: .free,
                repositoryVisibility: .unknown
            ),
            .denied(.repositoryVisibilityUnavailable)
        )
    }

    func testUnknownVisibilityFailsClosedForScopedProFeature() {
        let resolver = FeatureAccessResolver(policy: .bundled)

        XCTAssertEqual(
            resolver.decision(
                for: .pullRequests,
                entitlement: activePro,
                repositoryVisibility: .unknown
            ),
            .denied(.repositoryVisibilityUnavailable)
        )
    }

    func testGitFlowReleaseMatrixUsesSharedRepositoryScopeBoundary() {
        let resolver = FeatureAccessResolver(policy: .bundled)

        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: .free,
                repositoryVisibility: .public
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: .free,
                repositoryVisibility: .local
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: .free,
                repositoryVisibility: .private
            ),
            .denied(.requiresPro)
        )
        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: activePro,
                repositoryVisibility: .private
            ),
            .allowed
        )
        XCTAssertEqual(
            resolver.decision(
                for: .gitFlow,
                entitlement: activePro,
                repositoryVisibility: .unknown
            ),
            .denied(.repositoryVisibilityUnavailable)
        )
    }

    private var activePro: AccountEntitlement {
        AccountEntitlement(plan: .pro, access: .active, billingStatus: .active)
    }

    func testBranchMergeDetectionIsProOnly() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(
            resolver.decision(for: .branchMergeDetection, entitlement: .free),
            .denied(.requiresPro)
        )
        XCTAssertEqual(
            resolver.decision(for: .branchMergeDetection, entitlement: activePro),
            .allowed
        )
    }

    func testJiraIssuesIsProOnly() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(resolver.decision(for: .jiraIssues, entitlement: .free), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .jiraIssues, entitlement: inactivePro), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .jiraIssues, entitlement: activePro), .allowed)
    }

    func testWorktreeDashboardIsProOnly() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(resolver.decision(for: .worktreeDashboard, entitlement: .free), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .worktreeDashboard, entitlement: inactivePro), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .worktreeDashboard, entitlement: activePro), .allowed)
        XCTAssertEqual(resolver.decision(for: .worktreeDashboard, entitlement: .lifetimeLicense), .allowed)
    }

    func testReviewModeIsProOnly() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(resolver.decision(for: .reviewMode, entitlement: .free), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .reviewMode, entitlement: inactivePro), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .reviewMode, entitlement: activePro), .allowed)
        XCTAssertEqual(resolver.decision(for: .reviewMode, entitlement: .lifetimeLicense), .allowed)
        XCTAssertEqual(FeatureAccessPolicy.bundled.plans(for: .reviewMode), FeaturePlans(free: .no, pro: .yes))
    }

    func testHostedIssuesFollowsPullRequestRepositoryScope() {
        let resolver = FeatureAccessResolver(policy: .bundled)
        XCTAssertEqual(resolver.decision(for: .hostedIssues, entitlement: .free, repositoryVisibility: .public), .allowed)
        XCTAssertEqual(resolver.decision(for: .hostedIssues, entitlement: .free, repositoryVisibility: .private), .denied(.requiresPro))
        XCTAssertEqual(resolver.decision(for: .hostedIssues, entitlement: activePro, repositoryVisibility: .private), .allowed)
        XCTAssertEqual(FeatureAccessPolicy.bundled.plans(for: .hostedIssues), FeatureAccessPolicy.bundled.plans(for: .pullRequests))
    }

    private var inactivePro: AccountEntitlement {
        AccountEntitlement(plan: .pro, access: .inactive, billingStatus: .canceled)
    }
}
