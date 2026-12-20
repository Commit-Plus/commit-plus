// SPDX-License-Identifier: AGPL-3.0-or-later
import SwiftUI

struct CreateCheckpointSheet: View {
    let repositoryName: String
    let onCreate: @MainActor (String?) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var label = ""
    @State private var isCreating = false
    @State private var errorMessage: String?
    @FocusState private var isLabelFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Create Checkpoint")
                    .font(.headline)
                Text("Captures the working tree (tracked and untracked files, excluding ignored files) and index for \(repositoryName) without changing HEAD, branches, or stashes.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Label (optional)")
                    .font(.subheadline.weight(.medium))
                TextField(
                    "Label",
                    text: $label,
                    prompt: Text("e.g. Before agent run")
                )
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .focused($isLabelFocused)
                .disabled(isCreating)
                .onSubmit(submit)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                if isCreating {
                    ProgressView()
                        .controlSize(.small)
                    Text("Capturing checkpoint…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel", role: .cancel) {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isCreating)

                Button("Create Checkpoint", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(isCreating)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            isLabelFocused = true
        }
    }

    private func submit() {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalLabel: String? = trimmed.isEmpty ? nil : trimmed
        Task {
            do {
                try await onCreate(finalLabel)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
                isCreating = false
            }
        }
    }
}
