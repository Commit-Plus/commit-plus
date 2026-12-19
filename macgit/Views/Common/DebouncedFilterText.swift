// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

enum FilterDebounce {
    /// Delay before typed filter text is applied to a list.
    static let delay: Duration = .milliseconds(700)
}

private struct DebouncedFilterTextModifier: ViewModifier {
    let text: String
    @Binding var applied: String
    let delay: Duration

    func body(content: Content) -> some View {
        content.task(id: text) {
            // Clearing the field restores the full list immediately.
            guard !text.isEmpty else {
                applied = ""
                return
            }
            do { try await Task.sleep(for: delay) } catch { return }
            applied = text
        }
    }
}

extension View {
    /// Copies `text` into `applied` once typing pauses for `delay`. Filter lists on `applied`.
    func debouncedFilterText(
        _ text: String,
        into applied: Binding<String>,
        delay: Duration = FilterDebounce.delay
    ) -> some View {
        modifier(DebouncedFilterTextModifier(text: text, applied: applied, delay: delay))
    }
}
