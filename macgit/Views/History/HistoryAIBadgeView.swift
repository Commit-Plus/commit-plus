// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit

/// Small sparkles capsule marking a commit whose message carries an AI marker.
final class HistoryAIBadgeView: NSView {
    private let icon = NSImageView()
    private var isEmphasized = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        icon.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityRole(.image)
        updateColors()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func configure(ruleNames: [String], textScale: CGFloat) {
        isHidden = ruleNames.isEmpty
        guard !ruleNames.isEmpty else { return }
        let description = "AI-assisted: " + ruleNames.joined(separator: ", ")
        icon.image = NSImage(systemSymbolName: "sparkles", accessibilityDescription: description)?
            .withSymbolConfiguration(.init(pointSize: 10 * textScale, weight: .semibold))
        toolTip = description
        setAccessibilityLabel(description)
        invalidateIntrinsicContentSize()
    }

    func setEmphasized(_ emphasized: Bool) {
        guard isEmphasized != emphasized else { return }
        isEmphasized = emphasized
        updateColors()
    }

    override var intrinsicContentSize: NSSize {
        let size = icon.intrinsicContentSize
        return NSSize(width: size.width + 12, height: size.height + 4)
    }
    override func layout() { super.layout(); layer?.cornerRadius = bounds.height / 2 }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); updateColors() }

    private func updateColors() {
        icon.contentTintColor = isEmphasized ? .alternateSelectedControlTextColor : .systemPurple
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let color = isEmphasized ? NSColor.alternateSelectedControlTextColor : NSColor.systemPurple
            layer?.backgroundColor = color.withAlphaComponent(isEmphasized ? 0.25 : 0.16).cgColor
        }
    }
}
