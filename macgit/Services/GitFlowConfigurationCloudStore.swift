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

@MainActor
protocol GitFlowConfigurationCloudStore {
    func configuration(
        repositoryID: String,
        uid: String
    ) async throws -> GitFlowCloudConfiguration?

    /// The copy of app versions with the fixed Git Flow model. It is only imported, never written.
    func legacyConfiguration(
        repositoryID: String,
        uid: String
    ) async throws -> GitFlowCloudConfiguration?

    /// Throws `unsupportedVersion` instead of replacing a document saved by a newer app.
    func save(
        _ configuration: GitFlowCloudConfiguration,
        repositoryID: String,
        uid: String
    ) async throws
}
