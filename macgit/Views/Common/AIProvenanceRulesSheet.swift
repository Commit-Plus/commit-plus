// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Edits the rules that decide which commit messages count as AI-assisted.
struct AIProvenanceRulesSheet: View {
    private struct Draft: Identifiable {
        var id: String
        var name: String
        var patterns: String
        var isEnabled: Bool

        init(_ rule: AIProvenanceRule) {
            id = rule.id
            name = rule.name
            patterns = rule.patterns.joined(separator: "\n")
            isEnabled = rule.isEnabled
        }

        init() {
            id = UUID().uuidString
            name = ""
            patterns = ""
            isEnabled = true
        }

        var rule: AIProvenanceRule {
            AIProvenanceRule(
                id: id,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                patterns: AIProvenancePattern.normalized([patterns]),
                isEnabled: isEnabled
            )
        }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.appTextScale) private var textScale
    @State private var drafts: [Draft]
    private let settings: AIProvenanceSettings

    init(settings: AIProvenanceSettings = AIProvenanceSettings()) {
        self.settings = settings
        _drafts = State(initialValue: settings.ruleSet.rules.map { Draft($0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                if drafts.isEmpty {
                    Text("No detection rules")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                }
                ForEach($drafts) { $draft in
                    Section {
                        HStack {
                            Toggle("Enabled", isOn: $draft.isEnabled)
                                .labelsHidden()
                                .help("Use this rule")
                            TextField("Name", text: $draft.name, prompt: Text("Name shown on the badge"))
                                .labelsHidden()
                            Button("Delete Rule", systemImage: "trash", role: .destructive) {
                                drafts.removeAll { $0.id == draft.id }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .pointingHandCursor()
                            .help("Delete this rule")
                        }
                        TextEditor(text: $draft.patterns)
                            .font(.system(size: 12, design: .monospaced).scaled(by: textScale))
                            .frame(minHeight: 54)
                            .scrollContentBackground(.hidden)
                            .padding(4)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                            .disabled(!draft.isEnabled)
                            .accessibilityLabel("Patterns, one per line")
                    }
                }
                Section {
                    Button("Add Rule", systemImage: "plus") { drafts.append(Draft()) }
                        .pointingHandCursor()
                } footer: {
                    Text("Write one pattern per line. A pattern matches anywhere within one line of a commit message, ignoring case, and `*` stands for any run of characters. Every other character is matched literally. A missing marker does not prove that a person wrote the commit.")
                }
            }
            .formStyle(.grouped)
            .padding()

            Divider()

            HStack {
                Button("Restore Defaults") {
                    drafts = AIProvenanceRuleSet.defaults.rules.map { Draft($0) }
                }
                .pointingHandCursor()
                Spacer()
                Button("Cancel", action: dismiss.callAsFunction)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
            }
            .padding()
        }
        .frame(minWidth: 560, minHeight: 480)
    }

    private func save() {
        let rules = drafts.map(\.rule).filter { $0.hasName || !$0.patterns.isEmpty }
        settings.save(AIProvenanceRuleSet(rules: rules))
        dismiss()
    }
}
