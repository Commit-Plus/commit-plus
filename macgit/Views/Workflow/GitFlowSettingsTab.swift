// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

/// Edits the draft workflow in Repository Settings. The settings sheet validates and saves it.
struct GitFlowSettingsTab: View {
    @Binding var configuration: GitFlowConfiguration
    let branches: [String]
    let onCreateBaseBranch: (GitFlowBaseBranch) -> Void

    @State private var expandedTopicIDs: Set<GitFlowTopicID> = []
    @State private var removalMessage: String?

    var body: some View {
        Section {
            Toggle("Enable workflow", isOn: $configuration.isEnabled)
            LabeledContent("Template") {
                Menu("Apply Template") {
                    ForEach(GitFlowTemplate.allCases) { template in
                        Button(template.displayName) { apply(template) }
                    }
                }
                .fixedSize()
            }
            Picker("Sidebar branch labels", selection: $configuration.roleDisplayMode) {
                ForEach(GitFlowRoleDisplayMode.allCases) { mode in
                    Text(mode.displayName).tag(mode)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Workflow")
        } footer: {
            footer("Templates for git-flow, GitHub Flow, and GitLab Flow replace the base branches and topic types below. Nothing changes until you save.")
        }

        Group {
            baseBranchSection
            topicTypeSection
            startSection
            finishSection
        }
        .disabled(!configuration.isEnabled)
    }

    // MARK: - Base branches

    private var baseBranchSection: some View {
        Section {
            ForEach($configuration.baseBranches) { $baseBranch in
                HStack(spacing: 8) {
                    SearchableReferencePicker(
                        title: "Base branch",
                        selection: baseBranch.name,
                        options: branches,
                        searchPrompt: "Search branches",
                        onSelect: { baseBranch.name = $0 }
                    )
                    if canCreate(baseBranch) {
                        Button("Create…") { onCreateBaseBranch(baseBranch) }
                    }
                    GitFlowBaseBranchActions(
                        name: baseBranch.name.isEmpty ? "base branch" : baseBranch.name,
                        canMoveUp: configuration.baseBranches.first?.id != baseBranch.id,
                        canMoveDown: configuration.baseBranches.last?.id != baseBranch.id,
                        canRemove: configuration.baseBranches.count > 1,
                        onMove: { configuration.baseBranches.moveElement(id: baseBranch.id, by: $0) },
                        onRemove: { remove(baseBranch) }
                    )
                }
            }
            Button("Add Base Branch", systemImage: "plus") {
                removalMessage = nil
                configuration.baseBranches.append(GitFlowBaseBranch(id: .custom(), name: ""))
            }
            .disabled(configuration.baseBranches.count >= GitFlowPlanner.maximumBaseBranches)
            if let removalMessage {
                Label(removalMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Base Branches")
        } footer: {
            footer("Long-lived branches that topics start from or finish into.")
        }
    }

    private func canCreate(_ baseBranch: GitFlowBaseBranch) -> Bool {
        !baseBranch.name.isEmpty
            && !branches.contains(baseBranch.name)
            && configuration.creationStartingPoint(in: branches) != nil
    }

    private func remove(_ baseBranch: GitFlowBaseBranch) {
        let users = configuration.topicTypes(using: baseBranch.id)
        guard users.isEmpty else {
            let name = baseBranch.name.isEmpty ? "This base branch" : "'\(baseBranch.name)'"
            removalMessage = "\(name) is used by \(users.map(\.name).formatted(.list(type: .and))). Change those topic types first."
            return
        }
        removalMessage = nil
        configuration.baseBranches.removeAll { $0.id == baseBranch.id }
    }

    // MARK: - Topic types

    private var topicTypeSection: some View {
        Section {
            ForEach($configuration.topicTypes) { $topic in
                DisclosureGroup(isExpanded: isExpanded(topic.id)) {
                    GitFlowTopicTypeEditor(topic: $topic, baseBranches: configuration.baseBranches)
                    // Not in the label: a control there takes over the accessibility press that expands the row.
                    topicActions(topic)
                } label: {
                    // The row's own accessibility press goes to the label, so the label must do the expanding.
                    Button {
                        withAnimation { isExpanded(topic.id).wrappedValue.toggle() }
                    } label: {
                        topicRow(topic)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button("Add Topic Type", systemImage: "plus", action: addTopicType)
                .disabled(configuration.topicTypes.count >= GitFlowPlanner.maximumTopicTypes)
        } header: {
            Text("Topic Types")
        } footer: {
            footer("Each type adds its own Start and Finish commands.")
        }
    }

    private func topicRow(_ topic: GitFlowTopicType) -> some View {
        HStack(spacing: 8) {
            Image(systemName: topic.id.systemImage)
                .foregroundStyle(topic.color.color)
                .frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(topic.name.isEmpty ? "Untitled" : topic.name)
                Text(summary(of: topic))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(.rect)
    }

    private func topicActions(_ topic: GitFlowTopicType) -> some View {
        HStack(spacing: 8) {
            Button("Move Up", systemImage: "arrow.up") {
                configuration.topicTypes.moveElement(id: topic.id, by: -1)
            }
            .disabled(configuration.topicTypes.first?.id == topic.id)
            Button("Move Down", systemImage: "arrow.down") {
                configuration.topicTypes.moveElement(id: topic.id, by: 1)
            }
            .disabled(configuration.topicTypes.last?.id == topic.id)
            Spacer()
            Button("Remove", systemImage: "trash", role: .destructive) {
                configuration.topicTypes.removeAll { $0.id == topic.id }
            }
            .disabled(configuration.topicTypes.count == 1)
        }
        .padding(.bottom, 8)
    }

    private func isExpanded(_ id: GitFlowTopicID) -> Binding<Bool> {
        Binding(
            get: { expandedTopicIDs.contains(id) },
            set: { if $0 { expandedTopicIDs.insert(id) } else { expandedTopicIDs.remove(id) } }
        )
    }

    private func summary(of topic: GitFlowTopicType) -> String {
        let start = configuration.startBranch(for: topic)
        let targets = configuration.finishTargets(for: topic).joined(separator: ", ")
        return "\(topic.prefix.isEmpty ? "No prefix" : topic.prefix)  ·  \(start) → \(targets)  ·  \(topic.strategy.displayName)"
    }

    private func addTopicType() {
        guard let baseBranch = configuration.baseBranches.first else { return }
        let topic = GitFlowTopicType(
            id: .custom(), name: "", prefix: "", color: .blue,
            startBranchID: baseBranch.id, finishTargetIDs: [baseBranch.id],
            strategy: .mergeNoFastForward, createsTag: false
        )
        configuration.topicTypes.append(topic)
        expandedTopicIDs.insert(topic.id)
    }

    private func apply(_ template: GitFlowTemplate) {
        removalMessage = nil
        expandedTopicIDs = []
        let currentMain = configuration.branchName(.main).flatMap { branches.contains($0) ? $0 : nil }
        template.apply(
            to: &configuration,
            mainBranch: currentMain ?? GitFlowTemplate.mainBranch(in: branches)
        )
        configuration.isEnabled = true
    }

    // MARK: - Defaults

    private var startSection: some View {
        Section {
            Picker("Start topics in", selection: $configuration.defaultStartDestination) {
                ForEach(GitFlowStartDestination.allCases) { destination in
                    Text(destination.displayName).tag(destination)
                }
            }
            .pickerStyle(.menu)
        } header: {
            Text("Start Behavior")
        } footer: {
            footer("This is the default on this Mac. You can change it for each topic in the Start sheet.")
        }
    }

    private var finishSection: some View {
        Section {
            switch configuration.defaultStartDestination {
            case .currentWorkingCopy:
                Toggle("Delete local branch", isOn: $configuration.deleteLocalBranchOnFinish)
                    .toggleStyle(.switch)
            case .newWorktree:
                Toggle("Remove local worktree", isOn: $configuration.removeLocalWorktreeOnFinish)
                    .toggleStyle(.switch)
            }
        } header: {
            Text("Finish Behavior")
        } footer: {
            footer("Remote branches are never deleted by Finish.")
        }
    }

    private func footer(_ text: String) -> some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

private struct GitFlowTopicTypeEditor: View {
    @Binding var topic: GitFlowTopicType
    let baseBranches: [GitFlowBaseBranch]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent("Name") {
                TextField("Name", text: $topic.name, prompt: Text("Docs"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            LabeledContent("Prefix") {
                TextField("Prefix", text: $topic.prefix, prompt: Text("docs/"))
                    .labelsHidden()
                    .multilineTextAlignment(.leading)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 220)
            }
            Picker("Color", selection: $topic.color) {
                ForEach(GitFlowColor.allCases) { color in
                    Text(color.displayName).tag(color)
                }
            }
            Picker("Start from", selection: $topic.startBranchID) {
                baseBranchOptions
            }
            ForEach(topic.finishTargetIDs, id: \.self) { targetID in
                HStack(spacing: 8) {
                    Picker(targetTitle(targetID), selection: target(targetID)) {
                        baseBranchOptions
                    }
                    if topic.finishTargetIDs.count > 1 {
                        Button("Remove target", systemImage: "minus.circle") {
                            topic.finishTargetIDs.removeAll { $0 == targetID }
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help("Remove this target")
                    }
                }
            }
            if let unusedTarget, topic.finishTargetIDs.count < GitFlowPlanner.maximumFinishTargets {
                Button("Add Finish Target", systemImage: "plus") {
                    topic.finishTargetIDs.append(unusedTarget)
                    topic.strategy = .mergeNoFastForward
                }
            }
            if topic.finishTargetIDs.count > 1 {
                LabeledContent("Strategy") {
                    Text("Merge commit (required for several targets)")
                        .foregroundStyle(.secondary)
                }
            } else {
                Picker("Strategy", selection: $topic.strategy) {
                    ForEach(GitFlowTopicFinishStrategy.allCases) { strategy in
                        Text(strategy.displayName).tag(strategy)
                    }
                }
            }
            Toggle("Create an annotated tag on finish", isOn: $topic.createsTag)
        }
        .padding(.vertical, 8)
    }

    private var baseBranchOptions: some View {
        ForEach(baseBranches) { baseBranch in
            Text(baseBranch.name.isEmpty ? "Not selected" : baseBranch.name).tag(baseBranch.id)
        }
    }

    private var unusedTarget: GitFlowBaseBranchID? {
        baseBranches.first { !topic.finishTargetIDs.contains($0.id) }?.id
    }

    private func targetTitle(_ id: GitFlowBaseBranchID) -> String {
        topic.finishTargetIDs.first == id ? "Finish into" : "Then into"
    }

    /// Choosing a branch that is already a target swaps the two, which also reorders targets.
    private func target(_ id: GitFlowBaseBranchID) -> Binding<GitFlowBaseBranchID> {
        Binding(
            get: { id },
            set: { newID in
                guard let index = topic.finishTargetIDs.firstIndex(of: id) else { return }
                if let existing = topic.finishTargetIDs.firstIndex(of: newID) {
                    topic.finishTargetIDs.swapAt(index, existing)
                } else {
                    topic.finishTargetIDs[index] = newID
                }
            }
        )
    }
}

private struct GitFlowBaseBranchActions: View {
    let name: String
    let canMoveUp: Bool
    let canMoveDown: Bool
    let canRemove: Bool
    let onMove: (Int) -> Void
    let onRemove: () -> Void

    var body: some View {
        Menu {
            Button("Move Up", systemImage: "arrow.up") { onMove(-1) }
                .disabled(!canMoveUp)
            Button("Move Down", systemImage: "arrow.down") { onMove(1) }
                .disabled(!canMoveDown)
            Divider()
            Button("Remove", systemImage: "trash", role: .destructive, action: onRemove)
                .disabled(!canRemove)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Actions for \(name)")
    }
}

private extension Array where Element: Identifiable {
    mutating func moveElement(id: Element.ID, by offset: Int) {
        guard let index = firstIndex(where: { $0.id == id }), indices.contains(index + offset) else { return }
        swapAt(index, index + offset)
    }
}

extension GitFlowConfiguration {
    /// The branch a missing base branch is created from.
    func creationStartingPoint(in branches: [String]) -> String? {
        baseBranchNames.first(where: branches.contains)
    }
}
