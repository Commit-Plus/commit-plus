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

import Foundation

enum GitFlowStartError: LocalizedError, Equatable {
    case dirtyWorkingTree
    case unfinishedOperation
    case missingBaseBranch(String)
    case branchAlreadyExists(String)
    case invalidBranchName(String)
    case missingWorktreePath
    case invalidWorktreePath
    case worktreePathAlreadyExists(String)
    case worktreePathAlreadyRegistered(String)
    case partialWorktreeCreation(String)
    case pendingFinishRecovery
    case invalidRecoveryState(String)

    var errorDescription: String? {
        switch self {
        case .dirtyWorkingTree:
            return "Commit, stash, or discard the current changes before starting a topic."
        case .unfinishedOperation:
            return "Finish or abort the current Git operation before starting a topic."
        case .missingBaseBranch(let branch):
            return "The starting branch '\(branch)' does not exist."
        case .branchAlreadyExists(let branch):
            return "The branch '\(branch)' already exists."
        case .invalidBranchName(let branch):
            return "'\(branch)' is not a valid Git branch name."
        case .missingWorktreePath:
            return "Choose an absolute path for the new worktree."
        case .invalidWorktreePath:
            return "The worktree path must be absolute and normalized."
        case .worktreePathAlreadyExists(let path):
            return "A file or folder already exists at '\(path)'."
        case .worktreePathAlreadyRegistered(let path):
            return "'\(path)' is already registered as a worktree."
        case .partialWorktreeCreation(let message):
            return message
        case .pendingFinishRecovery:
            return "Resume or abort the pending finish before starting another topic."
        case .invalidRecoveryState(let message):
            return message
        }
    }
}

enum GitFlowFinishError: LocalizedError, Equatable {
    case dirtyWorkingTree
    case unfinishedOperation
    case currentBranchChanged(expected: String)
    case missingTargetBranch(String)
    case targetCheckedOutInWorktree(String)
    case tagAlreadyExists(String)
    case invalidTagName(String)
    case missingCheckpoint
    case pendingFinishRecovery
    case invalidRecoveryState(String)
    case sourceRefMoved(String)
    case targetRefMoved(String)
    case nothingToFinish(source: String, target: String)
    case unresolvedChanges

    var errorDescription: String? {
        switch self {
        case .dirtyWorkingTree:
            return "Commit, stash, or discard the current changes before finishing a topic."
        case .unfinishedOperation:
            return "Finish or abort the current Git operation before finishing a topic."
        case .currentBranchChanged(let expected):
            return "Check out '\(expected)' again before finishing it."
        case .missingTargetBranch(let branch):
            return "The target branch '\(branch)' does not exist."
        case .targetCheckedOutInWorktree(let branch):
            return "The target branch '\(branch)' is checked out in another worktree."
        case .tagAlreadyExists(let tag):
            return "The tag '\(tag)' already exists."
        case .invalidTagName(let tag):
            return "'\(tag)' is not a valid Git tag name."
        case .missingCheckpoint:
            return "There is no finish operation to resume."
        case .pendingFinishRecovery:
            return "Resume or abort the pending finish before starting another finish."
        case .invalidRecoveryState(let message):
            return message
        case .sourceRefMoved(let branch):
            return "The source branch '\(branch)' moved after this finish started. Commit+ left the recovery checkpoint unchanged."
        case .targetRefMoved(let branch):
            return "The target branch '\(branch)' moved after this finish started. Commit+ did not reset it."
        case .nothingToFinish(let source, let target):
            return "'\(source)' has no changes that are not already in '\(target)'. There is nothing to finish."
        case .unresolvedChanges:
            return "Resolve the conflicts and stage every change in File Status before resuming."
        }
    }
}

enum GitFlowBaseBranchCreationError: LocalizedError, Equatable {
    case emptyBranchName
    case missingStartingPoint(String)
    case branchAlreadyExists(String)
    case invalidBranchName(String)

    var errorDescription: String? {
        switch self {
        case .emptyBranchName:
            return "Enter a name for the base branch."
        case .missingStartingPoint(let branch):
            return "The starting branch '\(branch)' does not exist."
        case .branchAlreadyExists(let branch):
            return "The branch '\(branch)' already exists. Select it from the branch menu."
        case .invalidBranchName(let branch):
            return "'\(branch)' is not a valid Git branch name."
        }
    }
}

struct GitFlowService {
    private let recoveryStore = GitFlowRecoveryStore()

    func createBaseBranch(
        _ request: GitFlowBaseBranchRequest,
        in repositoryURL: URL
    ) async throws -> String {
        let branchName = request.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !branchName.isEmpty else {
            throw GitFlowBaseBranchCreationError.emptyBranchName
        }

        let git = GitStatusService.shared
        let branches = await git.localBranches(in: repositoryURL)
        guard branches.contains(request.startingPoint) else {
            throw GitFlowBaseBranchCreationError.missingStartingPoint(request.startingPoint)
        }
        guard !branches.contains(branchName) else {
            throw GitFlowBaseBranchCreationError.branchAlreadyExists(branchName)
        }
        guard await git.isValidBranchName(branchName, in: repositoryURL) else {
            throw GitFlowBaseBranchCreationError.invalidBranchName(branchName)
        }

        _ = try await git.createBranch(
            name: branchName,
            checkout: false,
            commit: request.startingPoint,
            in: repositoryURL
        )
        return branchName
    }

    func start(_ plan: GitFlowStartPlan, in repositoryURL: URL) async throws -> GitFlowStartResult {
        let git = GitStatusService.shared
        switch await recoveryStore.loadResult(in: repositoryURL) {
        case .none:
            break
        case .value:
            throw GitFlowStartError.pendingFinishRecovery
        case .invalid(let issue):
            throw GitFlowStartError.invalidRecoveryState(issue.message)
        }
        guard await git.hasUnfinishedGitFlowStartOperation(in: repositoryURL) == false else {
            throw GitFlowStartError.unfinishedOperation
        }

        guard await localBranchExists(plan.baseBranch, in: repositoryURL) else {
            throw GitFlowStartError.missingBaseBranch(plan.baseBranch)
        }
        guard await localBranchExists(plan.branchName, in: repositoryURL) == false else {
            throw GitFlowStartError.branchAlreadyExists(plan.branchName)
        }
        guard await git.isValidBranchName(plan.branchName, in: repositoryURL) else {
            throw GitFlowStartError.invalidBranchName(plan.branchName)
        }

        let support = GitBranchUndoSupport()
        let baseTip = try await support.tip(of: plan.baseBranch, in: repositoryURL)

        switch plan.destination {
        case .currentWorkingCopy:
            guard await git.dirtyCount(in: repositoryURL) == 0 else {
                throw GitFlowStartError.dirtyWorkingTree
            }
            let previousRef = try await support.currentRef(in: repositoryURL)
            _ = try await git.createBranch(
                name: plan.branchName,
                checkout: true,
                commit: plan.baseBranch,
                in: repositoryURL
            )
            return GitFlowStartResult(
                plan: plan,
                placement: .currentWorkingCopy(previousRef: previousRef),
                baseTip: baseTip,
                createdTip: baseTip
            )

        case .newWorktree:
            return try await startInNewWorktree(
                plan,
                baseTip: baseTip,
                repositoryURL: repositoryURL
            )
        }
    }

    private func startInNewWorktree(
        _ plan: GitFlowStartPlan,
        baseTip: String,
        repositoryURL: URL
    ) async throws -> GitFlowStartResult {
        guard let path = plan.worktreePath else {
            throw GitFlowStartError.missingWorktreePath
        }
        let normalizedPath = path.standardizedFileURL
        guard path.isFileURL,
              (path.path as NSString).isAbsolutePath,
              WorktreeLabelStore.key(for: path) == WorktreeLabelStore.key(for: normalizedPath) else {
            throw GitFlowStartError.invalidWorktreePath
        }

        let fileManager = FileManager.default
        guard !fileManager.fileExists(atPath: normalizedPath.path) else {
            throw GitFlowStartError.worktreePathAlreadyExists(normalizedPath.path)
        }

        let git = GitStatusService.shared
        let worktrees = await git.worktrees(in: repositoryURL)
        let normalizedKey = WorktreeLabelStore.key(for: normalizedPath)
        guard !worktrees.contains(where: { WorktreeLabelStore.key(for: $0.path) == normalizedKey }) else {
            throw GitFlowStartError.worktreePathAlreadyRegistered(normalizedPath.path)
        }

        do {
            // Recheck the ref immediately before `git worktree add -b`.
            guard await localBranchExists(plan.baseBranch, in: repositoryURL),
                  try await GitBranchUndoSupport().tip(of: plan.baseBranch, in: repositoryURL) == baseTip else {
                throw GitFlowStartError.missingBaseBranch(plan.baseBranch)
            }
            guard await localBranchExists(plan.branchName, in: repositoryURL) == false else {
                throw GitFlowStartError.branchAlreadyExists(plan.branchName)
            }
            guard await git.isValidBranchName(plan.branchName, in: repositoryURL) else {
                throw GitFlowStartError.invalidBranchName(plan.branchName)
            }
            try await git.addWorktree(
                at: normalizedPath,
                target: .newBranch(name: plan.branchName, base: baseTip),
                label: plan.worktreeLabel,
                in: repositoryURL,
                notifyChange: false
            )
        } catch {
            do {
                try await cleanUpFailedWorktreeStart(
                    plan: plan,
                    path: normalizedPath,
                    baseTip: baseTip,
                    repositoryURL: repositoryURL
                )
            } catch let cleanupError {
                throw GitFlowStartError.partialWorktreeCreation(
                    "Worktree creation failed and Commit+ could not safely clean up: \(cleanupError.localizedDescription)"
                )
            }
            throw error
        }

        return GitFlowStartResult(
            plan: plan,
            placement: .newWorktree(path: normalizedPath, label: plan.worktreeLabel),
            baseTip: baseTip,
            createdTip: baseTip
        )
    }

    private func cleanUpFailedWorktreeStart(
        plan: GitFlowStartPlan,
        path: URL,
        baseTip: String,
        repositoryURL: URL
    ) async throws {
        let git = GitStatusService.shared
        let worktrees = await git.worktrees(in: repositoryURL)
        let pathKey = WorktreeLabelStore.key(for: path)
        let matchingPath = worktrees.first { WorktreeLabelStore.key(for: $0.path) == pathKey }
        let branchWorktree = worktrees.first { $0.branch == plan.branchName }

        if let matchingPath {
            guard matchingPath.branch == plan.branchName,
                  matchingPath.isLocked == false,
                  matchingPath.dirtyCount == 0,
                  try await GitBranchUndoSupport().tip(of: "HEAD", in: path) == baseTip else {
                throw GitError.commandFailed("The partially created worktree no longer matches the requested branch and tip.")
            }
            try await git.removeWorktree(
                at: path,
                force: false,
                in: repositoryURL,
                notifyChange: false
            )
        } else if branchWorktree != nil {
            throw GitError.commandFailed("The new branch is attached to an unexpected worktree path.")
        }

        if let actualTip = try? await GitBranchUndoSupport().tip(of: plan.branchName, in: repositoryURL) {
            guard actualTip == baseTip else {
                throw GitError.commandFailed("The partially created branch moved and was left untouched.")
            }
            _ = try await git.deleteBranch(
                name: plan.branchName,
                force: true,
                in: repositoryURL
            )
        }

        if fileManagerDirectoryIsEmpty(path) {
            try FileManager.default.removeItem(at: path)
        }
    }

    private func fileManagerDirectoryIsEmpty(_ path: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: path.path),
              let contents = try? FileManager.default.contentsOfDirectory(atPath: path.path) else {
            return false
        }
        return contents.isEmpty
    }

    func finish(_ plan: GitFlowFinishPlan, in repositoryURL: URL) async throws -> GitFlowFinishResult {
        let plan = plan.normalizedForExecution()
        let git = GitStatusService.shared
        switch await recoveryStore.loadResult(in: repositoryURL) {
        case .none:
            break
        case .value:
            throw GitFlowFinishError.pendingFinishRecovery
        case .invalid(let issue):
            throw GitFlowFinishError.invalidRecoveryState(issue.message)
        }
        guard await git.hasUnfinishedGitFlowStartOperation(in: repositoryURL) == false else {
            throw GitFlowFinishError.unfinishedOperation
        }
        guard await git.dirtyCount(in: repositoryURL) == 0 else {
            throw GitFlowFinishError.dirtyWorkingTree
        }
        guard await git.currentBranch(in: repositoryURL) == plan.sourceBranch else {
            throw GitFlowFinishError.currentBranchChanged(expected: plan.sourceBranch)
        }
        try await validateTargets(for: plan, in: repositoryURL)
        if plan.createTag, let validationError = await tagValidationError(
            plan.tagName ?? "",
            in: repositoryURL
        ) {
            throw validationError
        }

        let sourceTip = try await GitBranchUndoSupport().tip(of: plan.sourceBranch, in: repositoryURL)
        if plan.strategy == .squash,
           await isAncestor(sourceTip, of: plan.firstTargetBranch, in: repositoryURL) {
            throw GitFlowFinishError.nothingToFinish(source: plan.sourceBranch, target: plan.firstTargetBranch)
        }
        let checkpoint = GitFlowFinishCheckpoint(plan: plan, sourceTip: sourceTip, step: firstStep(for: plan))
        return try await run(checkpoint, in: repositoryURL)
    }

    func resumeFinish(in repositoryURL: URL) async throws -> GitFlowFinishResult {
        var checkpoint = try await pendingCheckpoint(in: repositoryURL)
        if checkpoint.currentTargetBranch != nil {
            switch checkpoint.step {
            case .merge:
                checkpoint = try await completeInterruptedMerge(checkpoint, in: repositoryURL)
            case .squash:
                checkpoint = try await completeInterruptedSquash(checkpoint, in: repositoryURL)
            case .rebase:
                checkpoint = try await completeInterruptedRebase(checkpoint, in: repositoryURL)
            case .fastForward:
                checkpoint = try await fastForwardTarget(checkpoint, in: repositoryURL)
            }
        }
        return try await run(checkpoint, in: repositoryURL)
    }

    /// Integrates the remaining targets in order, tags the first one, then cleans up.
    private func run(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishResult {
        var checkpoint = checkpoint
        while true {
            checkpoint = try await createTagIfNeeded(checkpoint, in: repositoryURL)
            guard let target = checkpoint.currentTargetBranch else { break }
            try await validateTarget(target, for: checkpoint.plan, in: repositoryURL)
            switch checkpoint.plan.strategy {
            case .mergeNoFastForward:
                checkpoint = try await merge(checkpoint, into: target, in: repositoryURL)
            case .squash:
                checkpoint = try await squash(checkpoint, into: target, in: repositoryURL)
            case .rebaseFastForward:
                checkpoint = try await rebase(checkpoint, onto: target, in: repositoryURL)
            }
        }

        let deletion = await deleteSourceIfRequested(checkpoint, in: repositoryURL)
        try await recoveryStore.clear(in: repositoryURL)
        return GitFlowFinishResult(
            plan: checkpoint.plan,
            sourceTip: checkpoint.sourceTip,
            targetResults: checkpoint.targetResults,
            createdTagName: checkpoint.createdTagName,
            didDeleteSourceBranch: deletion.didDelete,
            deletionWarning: deletion.warning,
            rewrittenSourceTip: checkpoint.rewrittenSourceTip
        )
    }

    private func firstStep(for plan: GitFlowFinishPlan) -> GitFlowFinishCheckpoint.Step {
        switch plan.strategy {
        case .mergeNoFastForward: .merge
        case .squash: .squash
        case .rebaseFastForward: .rebase
        }
    }

    private func pendingCheckpoint(in repositoryURL: URL) async throws -> GitFlowFinishCheckpoint {
        switch await recoveryStore.loadResult(in: repositoryURL) {
        case .none:
            throw GitFlowFinishError.missingCheckpoint
        case .value(let checkpoint):
            return checkpoint
        case .invalid(let issue):
            throw GitFlowFinishError.invalidRecoveryState(issue.message)
        }
    }

    // MARK: - Abort

    /// Checks every ref before changing anything, so a refused abort leaves the repository as it was.
    func abortFinish(in repositoryURL: URL) async throws {
        let checkpoint = try await pendingCheckpoint(in: repositoryURL)
        let plan = checkpoint.plan
        let git = GitStatusService.shared
        let support = GitBranchUndoSupport()

        let isRebasing = await git.isRebaseInProgress(in: repositoryURL)
        let isMerging = await git.isMergeInProgress(in: repositoryURL)
        // Git does not record a squash in progress, so its changes are only recognized on the target.
        var isSquashing = false
        if checkpoint.step == .squash, let target = checkpoint.currentTargetBranch {
            isSquashing = await git.currentBranch(in: repositoryURL) == target
        }
        if !isRebasing, !isMerging, !isSquashing, await git.dirtyCount(in: repositoryURL) != 0 {
            throw GitFlowFinishError.dirtyWorkingTree
        }

        let actualSourceTip = try await support.tip(of: plan.sourceBranch, in: repositoryURL)
        // An interrupted rebase may have moved the branch before Commit+ could record its new tip.
        guard actualSourceTip == checkpoint.sourceTip
            || actualSourceTip == checkpoint.rewrittenSourceTip
            || checkpoint.step == .rebase else {
            throw GitFlowFinishError.sourceRefMoved(plan.sourceBranch)
        }
        if let target = checkpoint.currentTargetBranch, let expectedTip = checkpoint.targetTipBeforeIntegration {
            guard try await support.tip(of: target, in: repositoryURL) == expectedTip else {
                throw GitFlowFinishError.targetRefMoved(target)
            }
        }
        for target in checkpoint.targetResults {
            guard try await support.tip(of: target.branch, in: repositoryURL) == target.tipAfterMerge else {
                throw GitFlowFinishError.targetRefMoved(target.branch)
            }
        }
        if let tagName = checkpoint.createdTagName {
            guard try await support.tip(of: "\(tagName)^{commit}", in: repositoryURL)
                == checkpoint.targetResults.first?.tipAfterMerge else {
                throw GitFlowFinishError.targetRefMoved("tag \(tagName)")
            }
        }

        if isRebasing {
            _ = try await git.runGit(arguments: ["rebase", "--abort"], in: repositoryURL)
        } else if isMerging {
            try await git.abortMerge(in: repositoryURL)
        } else if isSquashing {
            _ = try await git.runGit(arguments: ["reset", "--hard", "HEAD"], in: repositoryURL)
        }
        if let tagName = checkpoint.createdTagName {
            try await git.deleteTag(name: tagName, in: repositoryURL)
        }
        for target in checkpoint.targetResults.reversed() {
            _ = try await git.runGit(arguments: ["checkout", target.branch], in: repositoryURL)
            _ = try await git.runGit(arguments: ["reset", "--hard", target.tipBeforeMerge], in: repositoryURL)
        }
        _ = try await git.runGit(arguments: ["checkout", plan.sourceBranch], in: repositoryURL)
        if try await support.tip(of: plan.sourceBranch, in: repositoryURL) != checkpoint.sourceTip {
            _ = try await git.runGit(arguments: ["reset", "--hard", checkpoint.sourceTip], in: repositoryURL)
        }
        try await recoveryStore.clear(in: repositoryURL)
    }

    // MARK: - Integration steps

    /// Checks out the target and records its tip, so an interrupted step can be recognized later.
    private func begin(
        _ step: GitFlowFinishCheckpoint.Step,
        _ checkpoint: GitFlowFinishCheckpoint,
        into target: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        var checkpoint = checkpoint
        let support = GitBranchUndoSupport()
        guard try await support.tip(of: checkpoint.plan.sourceBranch, in: repositoryURL) == checkpoint.sourceTip else {
            throw GitFlowFinishError.sourceRefMoved(checkpoint.plan.sourceBranch)
        }
        checkpoint.step = step
        checkpoint.targetTipBeforeIntegration = try await support.tip(of: target, in: repositoryURL)
        try await recoveryStore.save(checkpoint, in: repositoryURL)
        if step != .rebase {
            _ = try await GitStatusService.shared.runGit(arguments: ["checkout", target], in: repositoryURL)
        }
        return checkpoint
    }

    private func record(
        _ checkpoint: GitFlowFinishCheckpoint,
        target: String,
        tipBefore: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        var checkpoint = checkpoint
        let tipAfter = try await GitBranchUndoSupport().tip(of: target, in: repositoryURL)
        checkpoint.targetResults.append(
            GitFlowFinishTargetResult(branch: target, tipBeforeMerge: tipBefore, tipAfterMerge: tipAfter)
        )
        checkpoint.targetTipBeforeIntegration = nil
        try await recoveryStore.save(checkpoint, in: repositoryURL)
        return checkpoint
    }

    private func merge(
        _ checkpoint: GitFlowFinishCheckpoint,
        into target: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        let checkpoint = try await begin(.merge, checkpoint, into: target, in: repositoryURL)
        let plan = checkpoint.plan
        _ = try await GitStatusService.shared.runGit(
            arguments: ["merge", "--no-ff", plan.sourceBranch, "-m", plan.finishMessage],
            in: repositoryURL
        )
        return try await record(
            checkpoint, target: target, tipBefore: checkpoint.targetTipBeforeIntegration ?? "", in: repositoryURL
        )
    }

    private func completeInterruptedMerge(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        guard let target = checkpoint.currentTargetBranch else { return checkpoint }
        let git = GitStatusService.shared
        let support = GitBranchUndoSupport()
        if await git.isMergeInProgress(in: repositoryURL) {
            guard await git.currentBranch(in: repositoryURL) == target else {
                throw GitFlowFinishError.currentBranchChanged(expected: target)
            }
            let tipBefore = try await support.tip(of: target, in: repositoryURL)
            if let expectedTip = checkpoint.targetTipBeforeIntegration, expectedTip != tipBefore {
                throw GitFlowFinishError.targetRefMoved(target)
            }
            // Without an editor: the app has no terminal for `git merge --continue` to open one in.
            _ = try await git.runGit(arguments: ["commit", "--no-edit"], in: repositoryURL)
            return try await record(checkpoint, target: target, tipBefore: tipBefore, in: repositoryURL)
        }
        guard await git.dirtyCount(in: repositoryURL) == 0 else {
            throw GitFlowFinishError.dirtyWorkingTree
        }
        let currentTip = try await support.tip(of: target, in: repositoryURL)
        if currentTip == checkpoint.targetTipBeforeIntegration {
            return checkpoint
        }
        // The merge was committed outside Resume.
        let parents = try await parents(of: currentTip, in: repositoryURL)
        if parents.count == 2, parents[1] == checkpoint.sourceTip,
           checkpoint.targetTipBeforeIntegration == nil || parents[0] == checkpoint.targetTipBeforeIntegration {
            return try await record(checkpoint, target: target, tipBefore: parents[0], in: repositoryURL)
        }
        // Schema 1 did not record the tip; the merge had not started if there is no merge commit.
        guard checkpoint.targetTipBeforeIntegration == nil else {
            throw GitFlowFinishError.targetRefMoved(target)
        }
        return checkpoint
    }

    private func squash(
        _ checkpoint: GitFlowFinishCheckpoint,
        into target: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        let git = GitStatusService.shared
        let checkpoint = try await begin(.squash, checkpoint, into: target, in: repositoryURL)
        let plan = checkpoint.plan
        // `--ff` overrides `merge.ff` settings that Git refuses to combine with `--squash`.
        _ = try await git.runGit(arguments: ["merge", "--squash", "--ff", plan.sourceBranch], in: repositoryURL)
        guard try await hasStagedChanges(in: repositoryURL) else {
            _ = try await git.runGit(arguments: ["checkout", plan.sourceBranch], in: repositoryURL)
            try await recoveryStore.clear(in: repositoryURL)
            throw GitFlowFinishError.nothingToFinish(source: plan.sourceBranch, target: target)
        }
        return try await commitSquash(checkpoint, target: target, in: repositoryURL)
    }

    private func commitSquash(
        _ checkpoint: GitFlowFinishCheckpoint,
        target: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        _ = try await GitStatusService.shared.runGit(
            arguments: ["commit", "-m", checkpoint.plan.squashMessage],
            in: repositoryURL
        )
        return try await record(
            checkpoint, target: target, tipBefore: checkpoint.targetTipBeforeIntegration ?? "", in: repositoryURL
        )
    }

    private func completeInterruptedSquash(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        guard let target = checkpoint.currentTargetBranch,
              let tipBefore = checkpoint.targetTipBeforeIntegration else { return checkpoint }
        let git = GitStatusService.shared
        let currentTip = try await GitBranchUndoSupport().tip(of: target, in: repositoryURL)
        if currentTip != tipBefore {
            // The squash was committed in File Status instead of with Resume.
            guard try await parents(of: currentTip, in: repositoryURL) == [tipBefore] else {
                throw GitFlowFinishError.targetRefMoved(target)
            }
            guard await git.dirtyCount(in: repositoryURL) == 0 else {
                throw GitFlowFinishError.dirtyWorkingTree
            }
            return try await record(checkpoint, target: target, tipBefore: tipBefore, in: repositoryURL)
        }
        guard await git.dirtyCount(in: repositoryURL) != 0 else {
            return checkpoint
        }
        guard await git.currentBranch(in: repositoryURL) == target else {
            throw GitFlowFinishError.currentBranchChanged(expected: target)
        }
        let unstaged = try await git.runGit(arguments: ["diff", "--name-only"], in: repositoryURL)
        guard unstaged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              try await hasStagedChanges(in: repositoryURL) else {
            throw GitFlowFinishError.unresolvedChanges
        }
        return try await commitSquash(checkpoint, target: target, in: repositoryURL)
    }

    private func rebase(
        _ checkpoint: GitFlowFinishCheckpoint,
        onto target: String,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        var checkpoint = try await begin(.rebase, checkpoint, into: target, in: repositoryURL)
        // A finish resumed after the rebase was aborted elsewhere may start on another branch.
        _ = try await GitStatusService.shared.runGit(
            arguments: ["rebase", target, checkpoint.plan.sourceBranch],
            in: repositoryURL
        )
        checkpoint = try await recordRebase(checkpoint, in: repositoryURL)
        return try await fastForwardTarget(checkpoint, in: repositoryURL)
    }

    private func completeInterruptedRebase(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        let git = GitStatusService.shared
        if await git.isRebaseInProgress(in: repositoryURL) {
            _ = try await git.runGit(
                arguments: ["-c", "core.editor=true", "rebase", "--continue"],
                in: repositoryURL
            )
        } else if await git.dirtyCount(in: repositoryURL) != 0 {
            throw GitFlowFinishError.dirtyWorkingTree
        } else if try await GitBranchUndoSupport().tip(of: checkpoint.plan.sourceBranch, in: repositoryURL)
            == checkpoint.sourceTip {
            // The rebase never ran or was aborted elsewhere; run it again.
            return checkpoint
        }
        return try await fastForwardTarget(
            try await recordRebase(checkpoint, in: repositoryURL),
            in: repositoryURL
        )
    }

    private func recordRebase(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        var checkpoint = checkpoint
        checkpoint.rewrittenSourceTip = try await GitBranchUndoSupport().tip(
            of: checkpoint.plan.sourceBranch,
            in: repositoryURL
        )
        checkpoint.step = .fastForward
        try await recoveryStore.save(checkpoint, in: repositoryURL)
        return checkpoint
    }

    private func fastForwardTarget(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        let git = GitStatusService.shared
        let support = GitBranchUndoSupport()
        guard let target = checkpoint.currentTargetBranch,
              let tipBefore = checkpoint.targetTipBeforeIntegration,
              let rewrittenSourceTip = checkpoint.rewrittenSourceTip else {
            throw GitFlowFinishError.missingCheckpoint
        }
        try await validateTarget(target, for: checkpoint.plan, in: repositoryURL)
        guard try await support.tip(of: checkpoint.plan.sourceBranch, in: repositoryURL) == rewrittenSourceTip else {
            throw GitFlowFinishError.sourceRefMoved(checkpoint.plan.sourceBranch)
        }
        let currentTip = try await support.tip(of: target, in: repositoryURL)
        guard currentTip == tipBefore || currentTip == rewrittenSourceTip else {
            throw GitFlowFinishError.targetRefMoved(target)
        }
        _ = try await git.runGit(arguments: ["checkout", target], in: repositoryURL)
        _ = try await git.runGit(
            arguments: ["merge", "--ff-only", checkpoint.plan.sourceBranch],
            in: repositoryURL
        )
        return try await record(checkpoint, target: target, tipBefore: tipBefore, in: repositoryURL)
    }

    // MARK: - Checks and helpers

    private func isAncestor(_ commit: String, of ref: String, in repositoryURL: URL) async -> Bool {
        (try? await GitStatusService.shared.runGit(
            arguments: ["merge-base", "--is-ancestor", commit, ref],
            in: repositoryURL
        )) != nil
    }

    private func parents(of commit: String, in repositoryURL: URL) async throws -> [String] {
        try await GitStatusService.shared.runGit(
            arguments: ["rev-list", "--parents", "-n", "1", commit],
            in: repositoryURL
        ).split(whereSeparator: \.isWhitespace).dropFirst().map(String.init)
    }

    private func hasStagedChanges(in repositoryURL: URL) async throws -> Bool {
        let staged = try await GitStatusService.shared.runGit(
            arguments: ["diff", "--cached", "--name-only"],
            in: repositoryURL
        )
        return !staged.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func validateTargets(for plan: GitFlowFinishPlan, in repositoryURL: URL) async throws {
        let git = GitStatusService.shared
        let branches = await git.localBranches(in: repositoryURL)
        for branch in plan.targetBranches {
            guard branches.contains(branch) else {
                throw GitFlowFinishError.missingTargetBranch(branch)
            }
            if try await git.worktreePath(for: branch, in: repositoryURL) != nil {
                throw GitFlowFinishError.targetCheckedOutInWorktree(branch)
            }
        }
    }

    private func createTagIfNeeded(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async throws -> GitFlowFinishCheckpoint {
        var checkpoint = checkpoint
        guard checkpoint.createdTagName == nil,
              checkpoint.plan.createTag,
              let tagName = checkpoint.plan.tagName,
              let target = checkpoint.targetResults.first else {
            return checkpoint
        }
        if try await tagExists(tagName, in: repositoryURL) {
            throw GitFlowFinishError.tagAlreadyExists(tagName)
        }
        try await GitStatusService.shared.createTag(
            name: tagName,
            commit: target.tipAfterMerge,
            annotated: true,
            message: checkpoint.plan.tagMessage(for: tagName),
            in: repositoryURL
        )
        checkpoint.createdTagName = tagName
        try await recoveryStore.save(checkpoint, in: repositoryURL)
        return checkpoint
    }

    private func tagExists(_ tag: String, in repositoryURL: URL) async throws -> Bool {
        do {
            _ = try await GitStatusService.shared.runGit(
                arguments: ["show-ref", "--verify", "--quiet", "refs/tags/\(tag)"],
                in: repositoryURL
            )
            return true
        } catch {
            return false
        }
    }

    private func localBranchExists(_ branch: String, in repositoryURL: URL) async -> Bool {
        do {
            _ = try await GitStatusService.shared.runGit(
                arguments: ["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"],
                in: repositoryURL
            )
            return true
        } catch {
            return false
        }
    }

    private func validateTarget(
        _ branch: String,
        for plan: GitFlowFinishPlan,
        in repositoryURL: URL
    ) async throws {
        let git = GitStatusService.shared
        guard await git.localBranches(in: repositoryURL).contains(branch) else {
            throw GitFlowFinishError.missingTargetBranch(branch)
        }
        if try await git.worktreePath(for: branch, in: repositoryURL) != nil,
           await git.currentBranch(in: repositoryURL) != branch {
            throw GitFlowFinishError.targetCheckedOutInWorktree(branch)
        }
        let sourceTip = try await GitBranchUndoSupport().tip(of: plan.sourceBranch, in: repositoryURL)
        guard !sourceTip.isEmpty else { throw GitFlowFinishError.sourceRefMoved(plan.sourceBranch) }
    }

    func tagValidationError(_ tag: String, in repositoryURL: URL) async -> GitFlowFinishError? {
        let tag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard await GitStatusService.shared.isValidTagName(tag, in: repositoryURL) else {
            return .invalidTagName(tag)
        }
        guard (try? await tagExists(tag, in: repositoryURL)) != true else {
            return .tagAlreadyExists(tag)
        }
        return nil
    }

    private func deleteSourceIfRequested(
        _ checkpoint: GitFlowFinishCheckpoint,
        in repositoryURL: URL
    ) async -> (didDelete: Bool, warning: String?) {
        let plan = checkpoint.plan
        guard plan.deleteSourceBranch && !plan.removeWorktree else { return (false, nil) }
        do {
            let git = GitStatusService.shared
            let integratedTip = checkpoint.rewrittenSourceTip ?? checkpoint.sourceTip
            guard try await GitBranchUndoSupport().tip(of: plan.sourceBranch, in: repositoryURL) == integratedTip else {
                throw GitFlowFinishError.sourceRefMoved(plan.sourceBranch)
            }
            if plan.strategy == .squash {
                // Git does not consider a squashed branch merged, so delete exactly the squashed tip.
                _ = try await git.deleteValidatedMergedBranch(
                    name: plan.sourceBranch, expectedTip: integratedTip, in: repositoryURL
                )
            } else {
                _ = try await git.deleteBranch(name: plan.sourceBranch, force: false, in: repositoryURL)
            }
            return (true, nil)
        } catch {
            return (
                false,
                "The finish completed, but Commit+ could not delete '\(plan.sourceBranch)': \(error.localizedDescription)"
            )
        }
    }
}
