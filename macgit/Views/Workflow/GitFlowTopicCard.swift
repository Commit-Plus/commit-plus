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

struct GitFlowTopicCard: View {
    let topic: GitFlowTopicType
    let startBranch: String
    let finishTargets: [String]
    let canStart: Bool
    let canFinish: Bool
    let onStart: () -> Void
    let onFinish: () -> Void

    private var finishDescription: String {
        let targets = finishTargets.joined(separator: ", then ")
        let integration = switch topic.strategy {
        case .mergeNoFastForward: "Merges into \(targets)"
        case .squash: "Squashes into one commit on \(targets)"
        case .rebaseFastForward: "Rebases onto \(targets) and fast-forwards it"
        }
        return topic.createsTag ? "\(integration), and creates a tag." : "\(integration)."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: topic.id.systemImage)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(topic.color.color)
                    .frame(width: 36, height: 36)
                    .background(topic.color.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))

                VStack(alignment: .leading, spacing: 2) {
                    Text(topic.name)
                        .font(.headline)
                    Text("\(topic.prefix) · from \(startBranch)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Text(finishDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                Button("Start…", systemImage: "play.fill", action: onStart)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)

                Button("Finish…", systemImage: "checkmark", action: onFinish)
                    .buttonStyle(.bordered)
                    .disabled(!canFinish)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 190, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(.separator.opacity(0.7), lineWidth: 1)
        }
    }
}

extension GitFlowColor {
    var color: Color { Color(nsColor: nsColor) }
}
