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

struct FinishGitFlowSheet: View {
    @Environment(\.dismiss) private var dismiss

    let initialPlan: GitFlowFinishPlan
    let onRunRepositoryOperation: RepositoryOperationRunner
    let onValidateTag: @MainActor (String) async -> String?
    let onFinish: @MainActor (GitFlowFinishPlan) async -> Bool

    @State private var isFinishing = false
    @State private var strategy: GitFlowTopicFinishStrategy
    @State private var commitMessage: String
    @State private var createTag: Bool
    @State private var tagName: String
    @State private var tagValidationMessage: String?
    @State private var isValidatingTag = false
    @State private var removeWorktree: Bool
    @State private var deleteSourceBranch: Bool
    @FocusState private var isTagNameFocused: Bool

    init(
        plan: GitFlowFinishPlan,
        onRunRepositoryOperation: @escaping RepositoryOperationRunner,
        onValidateTag: @escaping @MainActor (String) async -> String?,
        onFinish: @escaping @MainActor (GitFlowFinishPlan) async -> Bool
    ) {
        initialPlan = plan
        self.onRunRepositoryOperation = onRunRepositoryOperation
        self.onValidateTag = onValidateTag
        self.onFinish = onFinish
        _removeWorktree = State(initialValue: plan.removeWorktree)
        _strategy = State(initialValue: plan.strategy)
        _commitMessage = State(initialValue: plan.squashMessage)
        _createTag = State(initialValue: plan.createTag)
        _tagName = State(initialValue: plan.tagName ?? "")
        _deleteSourceBranch = State(initialValue: plan.deleteSourceBranch)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Finish \(initialPlan.topicName)")
                .font(.title2)
                .bold()

            LabeledContent("Source") { Text(initialPlan.sourceBranch).bold() }
            targetSummary
            finishControls
            executionPreview

            Toggle("Delete local branch", isOn: $deleteSourceBranch)
                .toggleStyle(.switch)
                .accessibilityHint("Deletes only the local topic branch after every finish step succeeds.")

            if let path = initialPlan.worktreePath {
                Toggle("Remove local worktree", isOn: $removeWorktree)
                    .toggleStyle(.switch)
                Text(path.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Text("Only clean, unlocked worktrees are removed after Finish succeeds.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Spacer()
                Button("Cancel", role: .cancel, action: dismiss.callAsFunction)
                    .keyboardShortcut(.cancelAction)
                    .disabled(isFinishing)
                if isFinishing { ProgressView().controlSize(.small) }
                Button("Finish \(initialPlan.topicName)", action: finish)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(GlassProminentButtonStyle(tint: .accentColor, fontSize: 13))
                    .disabled(isFinishDisabled)
            }
        }
        .padding(24)
        .frame(minWidth: 500, idealWidth: 540)
        .interactiveDismissDisabled(isFinishing)
        .task(id: tagValidationKey) {
            await validateTagIfNeeded()
        }
        .onAppear {
            isTagNameFocused = createTag
        }
        .onChange(of: createTag) { _, isEnabled in
            if isEnabled { isTagNameFocused = true }
        }
    }

    private var hasSeveralTargets: Bool { initialPlan.targetBranches.count > 1 }

    private var trimmedCommitMessage: String {
        commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @ViewBuilder
    private var targetSummary: some View {
        if hasSeveralTargets {
            LabeledContent("Merge order") {
                Text(initialPlan.targetBranches.joined(separator: " → ")).bold()
            }
            LabeledContent("Strategy") { Text(GitFlowTopicFinishStrategy.mergeNoFastForward.displayName) }
        } else {
            LabeledContent("Finish into") { Text(initialPlan.firstTargetBranch).bold() }
        }
    }

    @ViewBuilder
    private var finishControls: some View {
        if !hasSeveralTargets {
            Picker("Strategy", selection: $strategy) {
                ForEach(GitFlowTopicFinishStrategy.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Finish strategy")
            .accessibilityValue(strategy.displayName)
            .accessibilityHint("Choose a merge commit, one squashed commit, or rebase followed by fast-forward.")
        }
        if strategy == .squash {
            VStack(alignment: .leading, spacing: 4) {
                Text("Commit message")
                    .font(.subheadline)
                TextField("Commit message", text: $commitMessage, axis: .vertical)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...6)
                    .accessibilityLabel("Squash commit message")
            }
        }

        Toggle("Create annotated tag", isOn: $createTag)
            .toggleStyle(.checkbox)
            .accessibilityHint("Creates the tag on \(initialPlan.firstTargetBranch). No remote tag is pushed.")
        if createTag {
            LabeledContent("Tag name") {
                TextField("Version tag", text: $tagName)
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 220)
                    .focused($isTagNameFocused)
                    .accessibilityLabel("Annotated tag name")
            }
            if isValidatingTag {
                Label("Checking tag…", systemImage: "clock")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let tagValidationMessage {
                Label(tagValidationMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Tag validation error: \(tagValidationMessage)")
            }
        }
    }

    private var executionPreview: some View {
        Label(previewText, systemImage: strategyIcon)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .accessibilityLabel("Finish preview: \(previewText)")
    }

    private var previewText: String {
        let source = initialPlan.sourceBranch
        let target = initialPlan.firstTargetBranch
        let integration = switch strategy {
        case .mergeNoFastForward:
            "Commit+ will create a merge commit on \(initialPlan.targetBranches.joined(separator: ", then "))."
        case .squash:
            "Commit+ will add the changes of \(source) to \(target) as one new commit."
        case .rebaseFastForward:
            "Commit+ will rebase \(source) onto \(target), then fast-forward \(target). This rewrites the local topic branch and will not force-push it."
        }
        guard createTag else { return integration }
        let tag = tagName.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(integration) The annotated tag '\(tag)' will be created on \(target)."
    }

    private var strategyIcon: String {
        switch strategy {
        case .mergeNoFastForward: "arrow.triangle.merge"
        case .squash: "arrow.down.right.and.arrow.up.left"
        case .rebaseFastForward: "arrow.triangle.2.circlepath"
        }
    }

    private var tagValidationKey: String {
        "\(createTag):\(tagName)"
    }

    private var isFinishDisabled: Bool {
        isFinishing
            || (strategy == .squash && trimmedCommitMessage.isEmpty)
            || (createTag && (isValidatingTag || tagValidationMessage != nil))
    }

    private func validateTagIfNeeded() async {
        guard createTag else {
            tagValidationMessage = nil
            isValidatingTag = false
            return
        }
        isValidatingTag = true
        let message = await onValidateTag(tagName)
        guard !Task.isCancelled else { return }
        tagValidationMessage = message
        isValidatingTag = false
    }

    private func finish() {
        guard !isFinishing else { return }
        isFinishing = true
        let plan = GitFlowFinishPlan(
            topicID: initialPlan.topicID,
            topicName: initialPlan.topicName,
            sourceBranch: initialPlan.sourceBranch,
            targetBranches: initialPlan.targetBranches,
            tagName: createTag ? tagName.trimmingCharacters(in: .whitespacesAndNewlines) : nil,
            createTag: createTag,
            deleteSourceBranch: deleteSourceBranch,
            worktreePath: initialPlan.worktreePath,
            removeWorktree: removeWorktree,
            strategy: strategy,
            commitMessage: strategy == .squash ? trimmedCommitMessage : nil
        )
        onRunRepositoryOperation("Finishing \(plan.sourceBranch)…") {
            let succeeded = await onFinish(plan)
            await MainActor.run {
                isFinishing = false
                if succeeded { dismiss() }
            }
        }
    }
}
