// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI

/// Owns the one Review Changes window of each worktree. It closes with the window that opened it,
/// because review actions register undo on that window's undo manager.
@MainActor
final class ReviewWindowController: NSWindowController, NSWindowDelegate {
    private static var registry: [String: ReviewWindowController] = [:]

    private var registryKey: String?
    private var controller: ReviewController?
    private weak var openerWindow: NSWindow?
    private var openerObserver: NSObjectProtocol?

    init() {
        super.init(window: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Opens the review of a worktree, or brings the open one forward and switches its scope.
    static func show(
        repositoryURL: URL,
        scope: ReviewScope,
        openerWindow: NSWindow?,
        makeController: () -> ReviewController,
        undoManager: GitUndoManager,
        aiProviderController: AIProviderController,
        performGitUndo: @escaping (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void
    ) {
        let key = WorktreeLabelStore.key(for: repositoryURL)
        if let existing = registry[key], let window = existing.window {
            existing.controller?.setScope(scope)
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            return
        }
        let windowController = ReviewWindowController()
        windowController.registryKey = key
        registry[key] = windowController
        windowController.present(
            controller: makeController(), openerWindow: openerWindow, undoManager: undoManager,
            aiProviderController: aiProviderController, performGitUndo: performGitUndo
        )
    }

    private func present(
        controller: ReviewController,
        openerWindow: NSWindow?,
        undoManager: GitUndoManager,
        aiProviderController: AIProviderController,
        performGitUndo: @escaping (GitUndoMenuAction, @escaping (String, Bool) -> Void) -> Void
    ) {
        self.controller = controller
        self.openerWindow = openerWindow
        let screen = openerWindow?.screen ?? NSScreen.main
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 860)
        let size = NSSize(
            width: min(1240, visibleFrame.width - 40),
            height: min(800, visibleFrame.height - 60)
        )
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "Review Changes — \(controller.repositoryURL.lastPathComponent)"
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.contentMinSize = NSSize(width: min(960, size.width), height: min(560, size.height))
        window.delegate = self

        let textSize = UserDefaults.standard.string(forKey: "textSize").flatMap(AppTextSize.init(rawValue:)) ?? .default
        let hostingView = NSHostingView(rootView: GeometryReader { geometry in
            ReviewView(
                controller: controller, undoManager: undoManager,
                aiProviderController: aiProviderController, performGitUndo: performGitUndo
            )
            .font(textSize.font)
            .environment(\.appTextScale, textSize.scale)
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
