// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Edits the rules that flag risky changes in a review.
struct ReviewRiskRulesSheet: View {
    enum TriggerKind: String, CaseIterable, Identifiable {
        case anyChange, fileDeleted, addedLine, removedLine, largeHunk, outsideExpectedArea

        var id: String { rawValue }

        var title: String {
            switch self {
            case .anyChange: "Any change"
            case .fileDeleted: "File deleted"
            case .addedLine: "Added line matches"
            case .removedLine: "Removed line matches"
            case .largeHunk: "Large change"
            case .outsideExpectedArea: "Outside expected area"
            }
        }
    }

    struct Draft: Identifiable, Equatable {
        var id: String
        var name: String
        var detail: String
        var severity: ReviewRiskSeverity
        var isEnabled: Bool
        var paths: String
        var kind: TriggerKind
        var patterns: String
        var netRemoval: Bool
        var threshold: Int
        var hidesMatchedText: Bool

        init(_ rule: ReviewRiskRule) {
            id = rule.id
            name = rule.name
            detail = rule.detail
            severity = rule.severity
            isEnabled = rule.isEnabled
            paths = rule.pathPatterns.joined(separator: "\n")
            hidesMatchedText = rule.hidesMatchedText
            patterns = ""
            netRemoval = false
            threshold = 200
            switch rule.trigger {
            case .anyChange: kind = .anyChange
            case .fileDeleted: kind = .fileDeleted
            case .addedLine(let list):
                kind = .addedLine
                patterns = list.joined(separator: "\n")
            case .removedLine(let list, let net):
                kind = .removedLine
                patterns = list.joined(separator: "\n")
                netRemoval = net
            case .largeHunk(let minimum):
                kind = .largeHunk
                threshold = minimum
            case .outsideExpectedArea: kind = .outsideExpectedArea
            }
        }

        init() {
            self.init(ReviewRiskRule(
                id: UUID().uuidString, name: "", detail: "", severity: .medium,
                trigger: .addedLine([])
            ))
        }

        static func lines(_ text: String) -> [String] {
            text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }

        var rule: ReviewRiskRule {
            let trigger: ReviewRiskTrigger
            switch kind {
            case .anyChange: trigger = .anyChange
            case .fileDeleted: trigger = .fileDeleted
            case .addedLine: trigger = .addedLine(Self.lines(patterns))
            case .removedLine: trigger = .removedLine(Self.lines(patterns), onlyWhenNetRemoval: netRemoval)
            case .largeHunk: trigger = .largeHunk(minChangedLines: max(1, threshold))
            case .outsideExpectedArea: trigger = .outsideExpectedArea
            }
            return ReviewRiskRule(
                id: id, name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                detail: detail, severity: severity, isEnabled: isEnabled,
                pathPatterns: Self.lines(paths), trigger: trigger, hidesMatchedText: hidesMatchedText
            )
        }

        var needsPatterns: Bool { kind == .addedLine || kind == .removedLine }

        var error: String? {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the rule a name." }
            if needsPatterns && Self.lines(patterns).isEmpty { return "Add at least one pattern." }
            return rule.validationError
        }
    }

    @ObservedObject var controller: ReviewController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    @State private var drafts: [Draft]

    init(controller: ReviewController) {
        self.controller = controller
        _drafts = State(initialValue: controller.riskRules.map(Draft.init))
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if drafts.isEmpty {
                    Text("No risk rules").foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                ForEach($drafts) { $draft in
                    ruleSection($draft)
                }
                Section {
                    Button("Add Rule", systemImage: "plus") { drafts.append(Draft()) }.pointingHandCursor()
                } footer: {
                    Text("Patterns are regular expressions, one per line, matched against single lines. File patterns use * and ** and match paths from the repository root; leave them empty for every file.")
                }
            }
            .formStyle(.grouped)
            .padding()
            Divider()
            HStack {
                Button("Restore Defaults") { drafts = ReviewRiskDefaults.rules.map(Draft.init) }.pointingHandCursor()
                Spacer()
                if let first = drafts.compactMap(\.error).first {
                    Label(first, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).lineLimit(1)
                }
                Button("Cancel", action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
                Button("Save", action: save).keyboardShortcut(.defaultAction)
                    .disabled(drafts.contains { $0.error != nil })
            }
            .padding()
        }
        .frame(minWidth: 620, minHeight: 520)
    }

    @ViewBuilder
    private func ruleSection(_ draft: Binding<Draft>) -> some View {
        Section {
            HStack {
                Toggle("Enabled", isOn: draft.isEnabled).labelsHidden().help("Use this rule")
                TextField("Name", text: draft.name, prompt: Text("Name shown on the badge")).labelsHidden()
                Picker("Severity", selection: draft.severity) {
                    ForEach(ReviewRiskSeverity.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize()
                Button("Delete Rule", systemImage: "trash", role: .destructive) {
                    drafts.removeAll { $0.id == draft.wrappedValue.id }
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).pointingHandCursor().help("Delete this rule")
            }
            TextField("Explanation", text: draft.detail, prompt: Text("Why this is worth a second look"))
            Picker("Flag when", selection: draft.kind) {
                ForEach(TriggerKind.allCases) { Text($0.title).tag($0) }
            }
            if draft.wrappedValue.needsPatterns {
                editor(draft.patterns, label: "Patterns, one per line")
                if draft.wrappedValue.kind == .removedLine {
                    Toggle("Only when the file loses more lines than it gains", isOn: draft.netRemoval)
                }
            }
            if draft.wrappedValue.kind == .largeHunk {
                Stepper("At least \(draft.wrappedValue.threshold) changed lines", value: draft.threshold, in: 10...5000, step: 10)
            }
            editor(draft.paths, label: "Files, one pattern per line (empty means every file)")
            if let error = draft.wrappedValue.error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red)
            }
        }
        .disabled(false)
    }

    private func editor(_ text: Binding<String>, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextEditor(text: text)
                .font(.system(size: 12, design: .monospaced).scaled(by: textScale))
                .frame(minHeight: 40, maxHeight: 64)
                .scrollContentBackground(.hidden).padding(4)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .accessibilityLabel(label)
        }
    }

    private func save() {
        do {
            try controller.saveRiskRules(drafts.map(\.rule))
            dismiss()
        } catch {
            controller.banner = .error(error.localizedDescription)
        }
    }
}

/// Paths a change is expected to touch; anything else can be flagged.
struct ReviewExpectedAreaSheet: View {
    @ObservedObject var controller: ReviewController
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    @State private var text: String

    init(controller: ReviewController) {
        self.controller = controller
        _text = State(initialValue: controller.expectedArea.joined(separator: "\n"))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Expected Area").font(.headline)
            Text("List the folders and files this work should touch, one path per line, for example `Sources/Payments/` or `**/*.md`. The rule “Outside expected area” flags every other change. It is kept in this checkout only.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $text)
                .font(.system(size: 12, design: .monospaced).scaled(by: textScale))
                .scrollContentBackground(.hidden).padding(6)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .frame(minHeight: 160)
                .accessibilityLabel("Expected paths, one per line")
            HStack {
                Spacer()
                Button("Cancel", action: dismiss.callAsFunction).keyboardShortcut(.cancelAction)
                Button("Save") {
                    let paths = text.split(whereSeparator: \.isNewline).map(String.init)
                    Task {
                        await controller.setExpectedArea(paths)
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(minWidth: 460, minHeight: 320)
    }
}
