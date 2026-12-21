// SPDX-License-Identifier: AGPL-3.0-or-later
import Foundation

nonisolated protocol GitPatchApplying {
    func applyPatch(_ patch: String, in repositoryURL: URL, cached: Bool, reverse: Bool) async throws
}

extension GitStatusService: GitPatchApplying {}
