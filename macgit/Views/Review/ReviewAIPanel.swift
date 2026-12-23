// SPDX-License-Identifier: AGPL-3.0-or-later
import MarkdownUI
import SwiftUI

/// Streamed AI output at the bottom of the window, rendered like Repository AI answers.
struct ReviewAIPanel: View {
    let panel: ReviewController.AIPanel
    var stop: () -> Void
    var close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(.secondary)
                Text(panel.title).font(.headline).lineLimit(1)
                if panel.isRunning { ProgressView().controlSize(.small) }
                Spacer()
                if panel.isRunning {
                    Button("Stop", action: stop).pointingHandCursor()
                }
                Button("Close", action: close).pointingHandCursor()
            }
            .padding(.horizontal, 12).padding(.vertical, 6)
            if let notice = panel.notice {
                Label(notice, systemImage: "lock.shield")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12).padding(.bottom, 4)
            }
            Divider()
            ScrollView {
                if let error = panel.error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                } else {
                    Markdown(panel.text.isEmpty && panel.isRunning ? "Thinking…" : panel.text)
                        .markdownBlockStyle(\.codeBlock) { configuration in
                            CodeBlockView(text: configuration.content, fileExtension: configuration.language ?? "")
                        }
                        .markdownTextStyle { FontSize(.em(0.94)) }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }
            }
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("AI answer")
    }
}
