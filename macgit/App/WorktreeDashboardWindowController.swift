// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI

/// Owns the one Worktree Dashboard window of each repository. A process-wide registry keyed by
/// the Git common directory makes every worktree window of a repository reach the same dashboard.
@MainActor
final class WorktreeDashboardWindowController: NSWindowController, NSWindowDelegate {
    private static var registry: [String: WorktreeDashboardWindowController] = [:]

    private var registryKey: String?
    private var controller: WorktreeDashboardController?
    private weak var openerWindow: NSWindow?
    private var openerObserver: NSObjectProtocol?

    init() {
        super.init(window: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Opens the dashboard for the repository, or brings the existing one forward.
    static func show(
        commonDirectory: URL,
        openerWindow: NSWindow?,
        makeController: () -> WorktreeDashboardController,
        undoManager: GitUndoManager,
        performGitUndo: @escaping (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void,
        openWorktreeWindow: @escaping (URL) -> Void,
        openReview: @escaping (URL, String?) -> Void = { _, _ in }
    ) {
        let key = WorktreeLabelStore.key(for: commonDirectory)
        if let existing = registry[key], let window = existing.window {
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            Task { await existing.controller?.reload() }
            return
        }
        let windowController = WorktreeDashboardWindowController()
        windowController.registryKey = key
        registry[key] = windowController
        windowController.present(
            controller: makeController(),
            openerWindow: openerWindow,
            undoManager: undoManager,
            performGitUndo: performGitUndo,
            openWorktreeWindow: openWorktreeWindow,
            openReview: openReview
        )
    }

    private func present(
        controller: WorktreeDashboardController,
        openerWindow: NSWindow?,
        undoManager: GitUndoManager,
        performGitUndo: @escaping (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void,
        openWorktreeWindow: @escaping (URL) -> Void,
        openReview: @escaping (URL, String?) -> Void
    ) {
        self.controller = controller
        self.openerWindow = openerWindow
        let screen = openerWindow?.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let size = NSSize(
            width: min(1180, visibleFrame.width - 40),
            height: min(760, visibleFrame.height - 80)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Worktree Dashboard — \(controller.repositoryURL.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: min(900, size.width), height: min(520, size.height))
        window.delegate = self

        let hostingView = NSHostingView(rootView: GeometryReader { geometry in
            WorktreeDashboardView(
                controller: controller,
                undoManager: undoManager,
                performGitUndo: performGitUndo,
                openWorktreeWindow: openWorktreeWindow,
                openReview: openReview
            )
            .frame(width: geometry.size.width, height: geometry.size.height)
        })
        hostingView.sizingOptions = []
        window.contentView = hostingView
        window.setContentSize(size)
        window.setFrameOrigin(NSPoint(
            x: visibleFrame.midX - window.frame.width / 2,
            y: visibleFrame.midY - window.frame.height / 2
        ))
        self.window = window

        if let openerWindow {
            // The dashboard registers undo on the opener's undo manager, so it closes with that window.
            openerObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification, object: openerWindow, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            }
        }
        controller.start()
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        controller?.stop()
        controller = nil
        if let openerObserver { NotificationCenter.default.removeObserver(openerObserver) }
        openerObserver = nil
        if let registryKey, Self.registry[registryKey] === self { Self.registry[registryKey] = nil }
        window?.contentView = nil
        window = nil
    }
}
