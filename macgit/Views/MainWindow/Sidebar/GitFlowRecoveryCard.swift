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

import SwiftUI

struct GitFlowRecoveryCard: View {
    @Environment(\.appTextScale) private var textScale
    let checkpoint: GitFlowFinishCheckpoint?
    let issue: GitFlowLocalStateIssue?
    let actionsEnabled: Bool
    let onResume: () -> Void
    let onAbort: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let checkpoint {
                Label("Finish paused", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    .bold()
                Text("\(checkpoint.plan.topicName): \(checkpoint.plan.sourceBranch)")
                    .lineLimit(2)
                Text(checkpoint.recoveryDescription)
                    .foregroundStyle(.secondary)
                Text(checkpoint.recoveryGuidance)
                    .foregroundStyle(.secondary)

                HStack {
                    Button("Resume", action: onResume)
                        .disabled(!actionsEnabled)
                        .accessibilityHint("Continues the paused finish after conflicts are resolved.")
                    Button("Abort", role: .destructive, action: onAbort)
                        .disabled(!actionsEnabled)
                        .accessibilityHint("Aborts the paused finish and restores guarded refs.")
                }
            } else if let issue {
                Label("Recovery state unavailable", systemImage: "exclamationmark.triangle.fill")
                    .bold()
                Text(issue.message)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.subheadline.scaled(by: textScale))
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Workflow recovery")
    }
}

private extension GitFlowFinishCheckpoint {
    var recoveryDescription: String {
        guard let target = currentTargetBranch else { return "Step: finish the remaining steps" }
        switch step {
        case .merge:
            return "Step: merge into \(target)"
        case .squash:
            return "Step: squash into \(target)"
        case .rebase:
            return "Step: rebase onto \(target)"
        case .fastForward:
            return "Step: fast-forward \(target)"
        }
    }

    var recoveryGuidance: String {
        switch step {
        case .merge, .squash, .rebase:
            return "If Git reports conflicts, resolve them in File Status before Resume."
        case .fastForward:
            return "Resume to continue the recorded fast-forward step."
        }
    }
}
