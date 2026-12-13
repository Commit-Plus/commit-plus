// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Places its views on one row when they fit, otherwise on the lines it is given.
///
/// Use it instead of `ViewThatFits` around controls backed by AppKit (buttons, pickers,
/// text fields): `ViewThatFits` builds fresh copies of its arrangements as it measures,
/// and each new control asks for another layout, so the whole window kept laying out on
/// every frame while a list in it scrolled. Here the views are created once and only
/// their positions change.
struct RowOrLinesLayout: Layout {
    struct Line {
        /// Indexes of the views on this line, left to right.
        var views: [Int]
        /// Views from this position on the line sit at its trailing edge.
        var trailingFrom: Int?
        /// Every view takes the full width (a vertical stack of buttons).
        var fillsWidth = false

        init(_ views: [Int], trailingFrom: Int? = nil, fillsWidth: Bool = false) {
            self.views = views
            self.trailingFrom = trailingFrom
            self.fillsWidth = fillsWidth
        }
    }

    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    /// On the single row, views from this index on sit at the trailing edge, at least
    /// `trailingGap` after the others.
    var rowTrailingFrom: Int?
    var trailingGap: CGFloat = 12
    /// Views on the row share its width like flexible views in an `HStack`: as equally as
    /// they can, with none narrower than its own width.
    var rowFillsWidth = false
    /// Views that take the width left over on their row or line, like a `maxWidth: .infinity` frame.
    var flexibleViews: Set<Int> = []
    /// The arrangement used when the row does not fit. Indexes left out are not shown.
    var lines: [Line]

    /// The views on the row, then each on a line of its own.
    static func stack(spacing: CGFloat, count: Int, fillsWidth: Bool = false) -> RowOrLinesLayout {
        RowOrLinesLayout(spacing: spacing, lineSpacing: spacing, rowFillsWidth: fillsWidth,
            lines: (0..<count).map { Line([$0], fillsWidth: fillsWidth) })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let rowWidth = self.rowWidth(sizes)
        guard let width = proposal.width, width < rowWidth else {
            let height = sizes.map(\.height).max() ?? 0
            return CGSize(width: proposal.width ?? rowWidth, height: height)
        }
        let heights = lines.map { line in
            line.views.filter(sizes.indices.contains).map { index in
                line.fillsWidth
                    ? subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil)).height
                    : sizes[index].height
            }.max() ?? 0
        }
        let height = heights.reduce(0, +) + lineSpacing * CGFloat(max(0, heights.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        if bounds.width >= rowWidth(sizes) - 0.5 {
            placeRow(Array(subviews.indices), trailingFrom: rowTrailingFrom, fillsWidth: rowFillsWidth,
                     y: bounds.midY, in: bounds, subviews: subviews, sizes: sizes)
            return
        }
        var shown = Set<Int>()
        var y = bounds.minY
        for line in lines {
            let views = line.views.filter(sizes.indices.contains)
            shown.formUnion(views)
            let height = views.map { index in
                line.fillsWidth
                    ? subviews[index].sizeThatFits(ProposedViewSize(width: bounds.width, height: nil)).height
                    : sizes[index].height
            }.max() ?? 0
            if line.fillsWidth {
                for index in views {
                    subviews[index].place(at: CGPoint(x: bounds.minX, y: y + height / 2), anchor: .leading,
                                          proposal: ProposedViewSize(width: bounds.width, height: nil))
                }
            } else {
                placeRow(views, trailingFrom: line.trailingFrom, fillsWidth: false,
                         y: y + height / 2, in: bounds, subviews: subviews, sizes: sizes)
            }
            y += height + lineSpacing
        }
        // A view no line names is parked out of sight with no size.
        for index in subviews.indices where !shown.contains(index) {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY), proposal: .zero)
        }
    }

    private func placeRow(_ views: [Int], trailingFrom: Int?, fillsWidth: Bool, y: CGFloat, in bounds: CGRect,
                          subviews: Subviews, sizes: [CGSize]) {
        if fillsWidth, !views.isEmpty {
            let widths = Self.sharedWidths(views.map { sizes[$0].width },
                                           total: bounds.width - spacing * CGFloat(views.count - 1))
            var x = bounds.minX
            for (position, index) in views.enumerated() {
                subviews[index].place(at: CGPoint(x: x, y: y), anchor: .leading,
                                      proposal: ProposedViewSize(width: widths[position], height: nil))
                x += widths[position] + spacing
            }
            return
        }
        let split = min(trailingFrom ?? views.count, views.count)
        var sizes = sizes
        let flexible = views.filter(flexibleViews.contains)
        let spare = bounds.width - lineWidth(views, sizes, gap: 0)
        if spare > 0, !flexible.isEmpty {
            for index in flexible { sizes[index].width += spare / CGFloat(flexible.count) }
        }
        var x = bounds.minX
        for index in views[..<split] {
            subviews[index].place(at: CGPoint(x: x, y: y), anchor: .leading, proposal: ProposedViewSize(sizes[index]))
            x += sizes[index].width + spacing
        }
        let trailing = Array(views[split...])
        var end = bounds.maxX - lineWidth(trailing, sizes, gap: 0)
        if trailingFrom == 0 || split == 0 { end = max(bounds.minX, end) }
        for index in trailing {
            subviews[index].place(at: CGPoint(x: end, y: y), anchor: .leading, proposal: ProposedViewSize(sizes[index]))
            end += sizes[index].width + spacing
        }
    }

    private func rowWidth(_ sizes: [CGSize]) -> CGFloat {
        let gap = rowTrailingFrom.map { $0 > 0 && $0 < sizes.count ? trailingGap - spacing : 0 } ?? 0
        return lineWidth(Array(sizes.indices), sizes, gap: gap)
    }

    /// Splits `total` as equally as it can; a view wider than its share keeps its own width
    /// and the others share what is left.
    private static func sharedWidths(_ minimums: [CGFloat], total: CGFloat) -> [CGFloat] {
        var widths = minimums
        var open = Set(minimums.indices)
        var remaining = total
        while !open.isEmpty {
            let share = remaining / CGFloat(open.count)
            let wide = open.filter { minimums[$0] > share }
            if wide.isEmpty {
                for index in open { widths[index] = share }
                break
            }
            for index in wide { widths[index] = minimums[index]; remaining -= minimums[index] }
            open.subtract(wide)
        }
        return widths
    }

    private func lineWidth(_ views: [Int], _ sizes: [CGSize], gap: CGFloat) -> CGFloat {
        let views = views.filter(sizes.indices.contains)
        guard !views.isEmpty else { return 0 }
        return views.map { sizes[$0].width }.reduce(0, +) + spacing * CGFloat(views.count - 1) + gap
    }
}
