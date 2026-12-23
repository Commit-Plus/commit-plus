// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

extension ReviewRiskSeverity {
    var color: Color {
        switch self {
        case .low: .yellow
        case .medium: .orange
        case .high: .red
        }
    }

    var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }

    var symbol: String {
        switch self {
        case .low: "exclamationmark.circle.fill"
        case .medium: "exclamationmark.triangle.fill"
        case .high: "exclamationmark.octagon.fill"
        }
    }
}

extension ReviewChangeStatus {
    var letter: String {
        switch self {
        case .added: "A"
        case .modified: "M"
        case .deleted: "D"
        case .renamed: "R"
        case .copied: "C"
        case .typeChanged: "T"
        }
    }

    var color: Color {
        switch self {
        case .added, .copied: .green
        case .modified, .renamed, .typeChanged: .orange
        case .deleted: .red
        }
    }
}

extension ReviewWholeFileKind {
    /// Why a change is accepted or rejected as a whole.
    var reason: String {
        switch self {
        case .added: "New file: accept or reject as a whole"
        case .deleted: "Deleted file: accept or reject as a whole"
        case .renamed: "Renamed file: accept or reject as a whole"
        case .copied: "Copied file: accept or reject as a whole"
        case .binary: "Binary file: accept or reject as a whole"
        case .modeChange: "Mode change: accept or reject as a whole"
        case .typeChange: "Type change: accept or reject as a whole"
        case .symlink: "Symbolic link: accept or reject as a whole"
        case .submodule: "Submodule: accept as a whole; it cannot be rejected here"
        case .nonText: "Not plain text: accept or reject as a whole"
        case .truncated: "Too large to show: accept or reject as a whole"
        }
    }
}

/// A small coloured capsule naming a risk. One line, never wraps.
struct ReviewRiskBadge: View {
    let finding: ReviewRiskFinding

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: finding.severity.symbol).imageScale(.small)
            Text(finding.ruleName).lineLimit(1)
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(finding.severity.color)
        .padding(.horizontal, 6).padding(.vertical, 2)
        .background(finding.severity.color.opacity(0.14), in: Capsule())
        .fixedSize()
        .help("\(finding.severity.title): \(finding.explanation)")
        .accessibilityLabel("\(finding.severity.title) risk: \(finding.ruleName)")
    }
}

/// The badges for a set of findings; extra ones collapse into a count that opens the explanation.
struct ReviewRiskBadges: View {
    let findings: [ReviewRiskFinding]
    var limit = 2
    @State private var showingDetails = false

    var body: some View {
        let unique = Self.unique(findings)
        if !unique.isEmpty {
            Button { showingDetails.toggle() } label: {
                HStack(spacing: 4) {
                    ForEach(unique.prefix(limit)) { ReviewRiskBadge(finding: $0) }
                    if unique.count > limit {
                        Text("+\(unique.count - limit)").font(.caption2.weight(.medium)).foregroundStyle(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .popover(isPresented: $showingDetails, arrowEdge: .bottom) {
                ReviewRiskExplanation(findings: unique)
            }
            .accessibilityHint("Shows why these were flagged")
        }
    }

    /// One badge per rule, keeping the most severe finding of each.
    static func unique(_ findings: [ReviewRiskFinding]) -> [ReviewRiskFinding] {
        var seen: [String: ReviewRiskFinding] = [:]
        var order: [String] = []
        for finding in findings {
            if let existing = seen[finding.ruleID] {
                if finding.severity > existing.severity { seen[finding.ruleID] = finding }
            } else {
                seen[finding.ruleID] = finding
                order.append(finding.ruleID)
            }
        }
        return order.compactMap { seen[$0] }.sorted { $0.severity > $1.severity }
    }
}

struct ReviewRiskExplanation: View {
    let findings: [ReviewRiskFinding]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(findings) { finding in
                    VStack(alignment: .leading, spacing: 3) {
                        Label("\(finding.ruleName) · \(finding.severity.title)", systemImage: finding.severity.symbol)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(finding.severity.color)
                        Text(finding.explanation).font(.callout).fixedSize(horizontal: false, vertical: true)
                        if let text = finding.matchedText {
                            Text(text).font(.caption.monospaced()).lineLimit(2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 320)
        .frame(maxHeight: 280)
    }
}

/// The small banner used for info and error messages.
struct ReviewBannerView: View {
    let banner: ReviewController.Banner
    let dismiss: () -> Void

    var body: some View {
        let (text, color, icon): (String, Color, String) = {
            switch banner {
            case .info(let text): (text, .green, "checkmark.circle.fill")
            case .error(let text): (text, .orange, "exclamationmark.triangle.fill")
            }
        }()
        HStack {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).font(.callout).textSelection(.enabled).lineLimit(3)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }
                .buttonStyle(.borderless).pointingHandCursor().accessibilityLabel("Dismiss message")
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(color.opacity(0.12))
    }
}
