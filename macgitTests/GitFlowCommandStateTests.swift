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

final class GitFlowCommandStateTests: XCTestCase {
    func testFinishIsEnabledOnlyForMatchingPhaseTwoTopic() {
        let state = GitFlowCommandState(
            isEnabled: true,
            topicTypes: GitFlowConfiguration().topicTypes,
            currentTopicID: .feature,
            operationInProgress: false,
            hasPendingFinish: false,
            hasInvalidRecoveryState: false
        )

        XCTAssertTrue(state.canStart(.hotfix))
        XCTAssertTrue(state.canFinish(.feature))
        XCTAssertFalse(state.canFinish(.bugfix))
    }

    func testOperationInProgressDisablesGitFlowCommands() {
        let state = GitFlowCommandState(
            isEnabled: true,
            topicTypes: GitFlowConfiguration().topicTypes,
            currentTopicID: .bugfix,
            operationInProgress: true,
            hasPendingFinish: false,
            hasInvalidRecoveryState: false
        )

        XCTAssertFalse(state.canStart(.feature))
        XCTAssertFalse(state.canFinish(.bugfix))
    }

    func testPendingFinishDisablesStartAndEnablesRecoveryCommands() {
        let state = GitFlowCommandState(
            isEnabled: true,
            topicTypes: GitFlowConfiguration().topicTypes,
            currentTopicID: .release,
            operationInProgress: false,
            hasPendingFinish: true,
            hasInvalidRecoveryState: false
        )

        XCTAssertFalse(state.canStart(.feature))
        XCTAssertFalse(state.canFinish(.release))
        XCTAssertTrue(state.canResumeOrAbortFinish)
    }

    func testCommandsFollowConfiguredTopicTypes() {
        var configuration = GitFlowConfiguration.detected(branches: ["main"])
        configuration.topicTypes.removeAll { $0.id == .bugfix }
        let state = GitFlowCommandState(
            isEnabled: true,
            topicTypes: configuration.topicTypes,
            currentTopicID: .bugfix,
            operationInProgress: false,
            hasPendingFinish: false,
            hasInvalidRecoveryState: false
        )

        XCTAssertTrue(state.canStart(.feature))
        XCTAssertFalse(state.canStart(.bugfix))
        XCTAssertFalse(state.canFinish(.bugfix))
        XCTAssertFalse(state.canStart(.release))
    }
}
