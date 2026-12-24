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

import FirebaseFirestore
import Foundation

@MainActor
final class FirestoreGitFlowConfigurationStore: GitFlowConfigurationCloudStore {
    private let firestore: Firestore

    init(firestore: Firestore = Firestore.firestore()) {
        self.firestore = firestore
    }

    func configuration(
        repositoryID: String,
        uid: String
    ) async throws -> GitFlowCloudConfiguration? {
        let snapshot = try await document(repositoryID: repositoryID, uid: uid).getDocument()
        guard snapshot.exists else { return nil }
        return try GitFlowCloudConfigurationDocument.decode(snapshot.data(with: .estimate))
    }

    func legacyConfiguration(
        repositoryID: String,
        uid: String
    ) async throws -> GitFlowCloudConfiguration? {
        let snapshot = try await userDocument(uid)
            .collection("gitFlowConfigurations")
            .document(repositoryID)
            .getDocument()
        guard snapshot.exists else { return nil }
        return try LegacyGitFlowCloudConfigurationDocument.decode(snapshot.data(with: .estimate))
    }

    func save(
        _ configuration: GitFlowCloudConfiguration,
        repositoryID: String,
        uid: String
    ) async throws {
        let document = document(repositoryID: repositoryID, uid: uid)
        // The security rules reject a downgrade too; reading first gives a message that explains it.
        if let current = try await document.getDocument().data(with: .estimate) {
            try GitFlowCloudConfigurationDocument.requireSupportedVersion(current)
        }
        try await document.setData(
            GitFlowCloudConfigurationDocument.encode(
                configuration,
                updatedAt: FieldValue.serverTimestamp()
            )
        )
    }

    private func document(repositoryID: String, uid: String) -> DocumentReference {
        userDocument(uid).collection("gitWorkflowConfigurations").document(repositoryID)
    }

    private func userDocument(_ uid: String) -> DocumentReference {
        firestore.collection("users").document(uid)
    }
}
