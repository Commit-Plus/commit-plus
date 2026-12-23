// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import SwiftUI
import XCTest
@testable import macgit

/// Renders the review window and related views to PNG files for visual review. Skipped unless
/// `REVIEW_SNAPSHOT_DIR` is set (pass `TEST_RUNNER_REVIEW_SNAPSHOT_DIR` to xcodebuild).
@MainActor
final class ReviewSnapshotTests: XCTestCase {
    private var root: URL!
    private var repo: URL!
    private var outputDirectory: URL!
    private var savedEnvironment: [String: String?] = [:]
    private var defaultsSuite = ""

    override func setUp() async throws {
        try await super.setUp()
        guard let path = ProcessInfo.processInfo.environment["REVIEW_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set REVIEW_SNAPSHOT_DIR to render snapshots.")
        }
        outputDirectory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("macgit-review-shots-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let emptyConfig = root.appendingPathComponent("empty-gitconfig")
        try Data().write(to: emptyConfig)
        for (key, value) in ["GIT_CONFIG_GLOBAL": emptyConfig.path, "GIT_CONFIG_NOSYSTEM": "1"] {
            savedEnvironment[key] = ProcessInfo.processInfo.environment[key]
            setenv(key, value, 1)
        }
        repo = root.appendingPathComponent("Payments", isDirectory: true)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defaultsSuite = "ReviewSnapshotTests.\(UUID().uuidString)"
    }

    override func tearDown() async throws {
        for (key, value) in savedEnvironment {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        UserDefaults(suiteName: defaultsSuite)?.removePersistentDomain(forName: defaultsSuite)
        if let root { try? FileManager.default.removeItem(at: root) }
        try await super.tearDown()
    }

    func testRenderReviewWindow() async throws {
        try makeFixture()
        let (controller, undo, ai) = try await makeController()
        await controller.reload()
        controller.selectFile("Sources/Payments/Checkout.swift")

        for size in [CGSize(width: 1240, height: 800), CGSize(width: 960, height: 560)] {
            for dark in [false, true] {
                let view = ReviewView(controller: controller, undoManager: undo, aiProviderController: ai)
                try await render(view, size: size, dark: dark, name: "review-\(Int(size.width))x\(Int(size.height))-\(dark ? "dark" : "light")")
            }
        }

        await controller.summarizeChanges()
        let view = ReviewView(controller: controller, undoManager: undo, aiProviderController: ai)
        try await render(view, size: CGSize(width: 1240, height: 800), dark: false, name: "review-ai-1240x800-light")
        controller.closeAI()
    }

    func testRenderWholeFileSelections() async throws {
        try makeFixture()
        let (controller, undo, ai) = try await makeController()
        await controller.reload()
        controller.selectFile("Sources/Payments/Receipt.swift")
        let view = ReviewView(controller: controller, undoManager: undo, aiProviderController: ai)
        try await render(view, size: CGSize(width: 1240, height: 800), dark: false, name: "review-newfile-1240x800-light")
        controller.selectFile("Resources/logo.png")
        try await render(view, size: CGSize(width: 960, height: 560), dark: true, name: "review-binary-960x560-dark")
    }

    func testRenderSplitMode() async throws {
        try makeFixture()
        let (controller, undo, ai) = try await makeController()
        await controller.reload()
        controller.mode = .split
        controller.startPlanIfNeeded()
        controller.groupByKind()
        if let first = controller.groups.first {
            controller.setMessage("Update checkout totals\n\nRound before applying the discount.", for: first.id)
        }
        if let id = controller.groups.first?.unitIDs.first { controller.selectUnit(id) }
        for size in [CGSize(width: 1240, height: 800), CGSize(width: 960, height: 560)] {
            for dark in [false, true] {
                let view = ReviewView(controller: controller, undoManager: undo, aiProviderController: ai)
                try await render(view, size: size, dark: dark, name: "split-\(Int(size.width))x\(Int(size.height))-\(dark ? "dark" : "light")")
            }
        }
    }

    func testRenderSheets() async throws {
        try makeFixture()
        let (controller, _, _) = try await makeController()
        await controller.reload()
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            try await render(ReviewRiskRulesSheet(controller: controller), size: CGSize(width: 700, height: 720), dark: dark, name: "sheet-rules-\(scheme)")
            try await render(ReviewExpectedAreaSheet(controller: controller), size: CGSize(width: 520, height: 360), dark: dark, name: "sheet-area-\(scheme)")
        }
    }

    func testRenderProvenanceSurfaces() async throws {
        let directory = outputDirectory.deletingLastPathComponent().appendingPathComponent("provenance-shots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        for dark in [false, true] {
            let scheme = dark ? "dark" : "light"
            let sheet = AIProvenanceRulesSheet(settings: AIProvenanceSettings(defaults: defaults))
            try await render(sheet, size: CGSize(width: 640, height: 560), dark: dark, name: "rules-sheet-\(scheme)", directory: directory)
            try await renderHistoryCells(dark: dark, name: "history-message-cell-\(scheme)", directory: directory)
        }
    }

    // MARK: - Fixture

    @discardableResult
    private func git(_ arguments: [String]) throws -> String {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        task.arguments = arguments
        task.currentDirectoryURL = repo
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_CONFIG_NOSYSTEM"] = "1"
        environment["GIT_CONFIG_GLOBAL"] = root.appendingPathComponent("empty-gitconfig").path
        task.environment = environment
        let out = Pipe()
        task.standardOutput = out
        task.standardError = Pipe()
        try task.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0 else { throw GitError.commandFailed("git \(arguments.joined(separator: " "))") }
        return String(decoding: data, as: UTF8.self)
    }

    private func write(_ text: String, _ path: String) throws {
        let url = repo.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func checkoutSource(discount: String = "0", fee: String = "0.30", extra: Bool = false, secret: Bool = false) -> String {
        var lines = [
            "import Foundation", "", "struct Checkout {", "    var items: [LineItem]", "    var taxRate: Decimal = 0.2", "",
            "    func subtotal() -> Decimal {", "        items.reduce(0) { $0 + $1.price * Decimal($1.quantity) }", "    }", "",
            "    func discount() -> Decimal {", "        \(discount)", "    }", ""
        ]
        lines += (1...14).map { "    // Helper \($0) keeps the totals readable." }
        lines += [
            "", "    func tax() -> Decimal {", "        (subtotal() - discount()) * taxRate", "    }", "",
            "    func processingFee() -> Decimal {", "        Decimal(string: \"\(fee)\") ?? 0", "    }", ""
        ]
        lines += (1...14).map { "    // Rounding rule \($0) follows the bank statement." }
        lines += [
            "", "    func total() -> Decimal {", "        subtotal() - discount() + tax() + processingFee()", "    }"
        ]
        if secret { lines.insert("    let apiKey = \"sk_" + "live_abcdefghijklmnop1234\"", at: 4) }
        if extra { lines += ["", "    func isFree() -> Bool { total() == 0 }"] }
        lines.append("}")
        return lines.joined(separator: "\n") + "\n"
    }

    private func makeFixture() throws {
        try git(["init", "-b", "main"])
        try git(["config", "user.name", "Review Tests"])
        try git(["config", "user.email", "review@example.com"])
        try git(["config", "commit.gpgsign", "false"])
        try write(checkoutSource(), "Sources/Payments/Checkout.swift")
        try write("// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Payments\", dependencies: [\n    .package(url: \"https://example.com/money.git\", from: \"1.0.0\")\n])\n", "Package.swift")
        try write("import XCTest\n\nfinal class CheckoutTests: XCTestCase {\n    func testTotal() {}\n    func testTax() {}\n    func testFee() {}\n}\n", "Tests/PaymentsTests/CheckoutTests.swift")
        try write("# Payments\n\nA tiny checkout library.\n", "README.md")
        try write("old\n", "Docs/legacy.md")
        try Data([0x89, 0x50, 0x4E, 0x47, 0, 1, 2, 3]).write(to: repo.appendingPathComponent("Resources/logo.png").also { try FileManager.default.createDirectory(at: $0.deletingLastPathComponent(), withIntermediateDirectories: true) })
        try git(["add", "."])
        try git(["commit", "-m", "Initial checkout"])

        try write(checkoutSource(discount: "subtotal() * 0.1", fee: "0.35", extra: true, secret: true), "Sources/Payments/Checkout.swift")
        try write("// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: \"Payments\", dependencies: [\n    .package(url: \"https://example.com/money.git\", from: \"2.0.0\"),\n    .package(url: \"https://example.com/logging.git\", from: \"1.2.0\")\n])\n", "Package.swift")
        try write("import XCTest\n\nfinal class CheckoutTests: XCTestCase {\n    func testTotal() {}\n}\n", "Tests/PaymentsTests/CheckoutTests.swift")
        try write("# Payments\n\nA tiny checkout library.\n\n## Usage\n\nCreate a `Checkout` and call `total()`.\n", "README.md")
        try write("import Foundation\n\nstruct Receipt {\n    let number: Int\n    let total: Decimal\n}\n", "Sources/Payments/Receipt.swift")
        try FileManager.default.removeItem(at: repo.appendingPathComponent("Docs/legacy.md"))
        try Data([0x89, 0x50, 0x4E, 0x47, 9, 8, 7, 6, 5]).write(to: repo.appendingPathComponent("Resources/logo.png"))
    }

    private func makeController() async throws -> (ReviewController, GitUndoManager, AIProviderController) {
        let defaults = UserDefaults(suiteName: defaultsSuite)!
        let ai = AIProviderController(
            registry: AIProviderRegistry(providers: [SnapshotStubProvider()]),
            snapshotLoader: SnapshotStubLoader(),
            defaults: defaults
        )
        await ai.refreshAvailability()
        let undo = GitUndoManager()
        let controller = ReviewController(
            repositoryURL: repo, undoManager: undo, aiProviderController: ai,
            ruleStore: ReviewRiskRuleStore(defaults: defaults), reloadDelay: 0.05, startsWatcher: false,
            isPlanAllowed: { true }
        )
        return (controller, undo, ai)
    }

    // MARK: - Rendering

    private func render<V: View>(
        _ view: V, size: CGSize, dark: Bool, name: String, directory: URL? = nil
    ) async throws {
        let root = view
            .frame(width: size.width, height: size.height)
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingView(rootView: AnyView(root))
        host.frame = CGRect(origin: .zero, size: size)
        try await capture(host, size: size, dark: dark, name: name, directory: directory)
    }

    private func renderHistoryCells(dark: Bool, name: String, directory: URL) async throws {
        func commit(_ message: String, refs: [String] = []) -> Commit {
            Commit(hash: UUID().uuidString, parents: [], message: message, author: "A", email: "a@example.com", date: Date(), refs: refs)
        }
        let rows: [(Commit, [String], Bool)] = [
            (commit("Fix rounding in the checkout total"), [], false),
            (commit("Add receipts with an itemized list", refs: ["main", "origin/main"]), ["Claude Code"], false),
            (commit("Replace the discount rule and update the tests accordingly", refs: ["feature/discount"]), ["Copilot", "Codex"], true)
        ]
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        func resolved(_ color: NSColor) -> CGColor {
            var result = color.cgColor
            appearance.performAsCurrentDrawingAppearance { result = color.cgColor }
            return result
        }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 0
        stack.alignment = .leading
        for (commit, rules, selected) in rows {
            let cell = HistoryMessageCellView(frame: NSRect(x: 0, y: 0, width: 760, height: 26))
            cell.configure(commit: commit, colorIndex: 1, worktreeBranches: [], aiRuleNames: rules, textScale: 1)
            if selected { cell.backgroundStyle = .emphasized }
            cell.translatesAutoresizingMaskIntoConstraints = false
            cell.widthAnchor.constraint(equalToConstant: 760).isActive = true
            cell.heightAnchor.constraint(equalToConstant: 26).isActive = true
            let container = NSView()
            container.translatesAutoresizingMaskIntoConstraints = false
            container.wantsLayer = true
            container.layer?.backgroundColor = selected ? resolved(.selectedContentBackgroundColor) : NSColor.clear.cgColor
            container.addSubview(cell)
            NSLayoutConstraint.activate([
                container.widthAnchor.constraint(equalToConstant: 760), container.heightAnchor.constraint(equalToConstant: 26),
                cell.leadingAnchor.constraint(equalTo: container.leadingAnchor), cell.topAnchor.constraint(equalTo: container.topAnchor)
            ])
            stack.addArrangedSubview(container)
        }
        let size = CGSize(width: 760, height: 78)
        let holder = NSView(frame: CGRect(origin: .zero, size: size))
        holder.wantsLayer = true
        holder.layer?.backgroundColor = resolved(.windowBackgroundColor)
        stack.frame = holder.bounds
        holder.addSubview(stack)
        try await capture(holder, size: size, dark: dark, name: name, directory: directory)
    }

    private func capture(_ view: NSView, size: CGSize, dark: Bool, name: String, directory: URL?) async throws {
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(1_500))
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: (directory ?? outputDirectory).appendingPathComponent("\(name).png"))
    }
}

private extension URL {
    func also(_ action: (URL) throws -> Void) rethrows -> URL {
        try action(self)
        return self
    }
}

private struct SnapshotStubProvider: CommitMessageAIProvider {
    let descriptor = AIProviderDescriptor(
        id: .appleIntelligence, displayName: "Stub AI", systemImage: "sparkles", detail: "Test",
        dataProcessing: .onDevice, billing: .none, requiresProToConfigureAPIKey: false,
        defaultModel: nil, inputCharacterBudget: 20_000, isImplemented: true
    )

    func availability() async -> AIProviderAvailability { .available }

    func generateCommitMessage(request: CommitMessageGenerationRequest) async throws -> GeneratedCommitMessage {
        GeneratedCommitMessage(subject: "Update checkout", body: "Apply the discount before tax.")
    }

    func generateRepositoryResponse(request: RepositoryAIRequest) async throws -> RepositoryAIAnswer {
        RepositoryAIAnswer(text: """
        The change adds a 10% discount to the checkout and raises the processing fee, and it also bumps the `money` dependency to 2.0.

        **Double-check**
        - Unit 1 hard-codes what looks like a live API key; move it out of the source.
        - Unit 4 removes two tests while the total calculation changes.
        - The dependency upgrade in `Package.swift` is a major version.
        """)
    }
}

private actor SnapshotStubLoader: CommitChangeSnapshotLoading {
    func commitChangeSnapshot(in repositoryURL: URL, source: CommitChangeSource, characterBudget: Int) async throws -> CommitChangeSnapshot {
        CommitChangeSnapshot(fingerprint: "x", context: "", isTruncated: false)
    }

    func changesFingerprint(in repositoryURL: URL, source: CommitChangeSource) async throws -> String { "x" }
}
