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

extension GitStatusService {
    func isValidBranchName(_ branch: String, in repositoryURL: URL) async -> Bool {
        do {
            _ = try await runGit(arguments: ["check-ref-format", "--branch", branch], in: repositoryURL)
            return true
        } catch {
            return false
        }
    }

    func isValidTagName(_ tag: String, in repositoryURL: URL) async -> Bool {
        guard !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        do {
            _ = try await runGit(
                arguments: ["check-ref-format", "refs/tags/\(tag)"],
                in: repositoryURL
            )
            return true
        } catch {
            return false
        }
    }

    func hasUnfinishedGitFlowStartOperation(in repositoryURL: URL) async -> Bool {
        if await isMergeInProgress(in: repositoryURL) { return true }
        if await inProgressOperation(in: repositoryURL) != nil { return true }
        return await isRebaseInProgress(in: repositoryURL)
    }
}
