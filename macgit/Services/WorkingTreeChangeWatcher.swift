// SPDX-License-Identifier: AGPL-3.0-or-later
import CoreServices
import Foundation

nonisolated struct WorkingTreeChangeBatch: Equatable, Sendable {
    let relativePaths: [String]
    let requiresRescan: Bool
    /// `HEAD` or its reflog changed, for example because a Git command moved the branch.
    var headChanged: Bool = false

    var isEmpty: Bool {
        relativePaths.isEmpty && !requiresRescan && !headChanged
    }
}

nonisolated enum WorkingTreeChangeEvent: Equatable, Sendable {
    case path(String)
    case rescan
    /// The worktree's `HEAD` or `logs/HEAD` changed inside its Git directory.
    case head
}

/// Watches a single repository worktree root using FSEvents and reports changed paths
/// off the main thread, dropping anything under the Git directory.
final class WorkingTreeChangeWatcher {
    private final class Handler {
        let worktreeRootPath: String
        let gitDirectoryPath: String?
        let onChanges: @Sendable (WorkingTreeChangeBatch) -> Void

        init(
            worktreeRootPath: String,
            gitDirectoryPath: String?,
            onChanges: @escaping @Sendable (WorkingTreeChangeBatch) -> Void
        ) {
            self.worktreeRootPath = worktreeRootPath
            self.gitDirectoryPath = gitDirectoryPath
            self.onChanges = onChanges
        }
    }

    private let queue = DispatchQueue(
        label: "dev.thanhtran.macgit.working-tree-change-watcher",
        qos: .utility
    )
    private let onChanges: @Sendable (WorkingTreeChangeBatch) -> Void
    private var stream: FSEventStreamRef?
    private var handler: Unmanaged<Handler>?
    private var watchedRootPath: String?

    init(onChanges: @escaping @Sendable (WorkingTreeChangeBatch) -> Void) {
        self.onChanges = onChanges
    }

    deinit {
        stop()
    }

    func watch(worktreeURL: URL, gitDirectoryURL: URL? = nil) {
        let rootPath = Self.normalizedPath(worktreeURL.path)
        let gitPath = gitDirectoryURL.map { Self.normalizedPath($0.path) }
        guard watchedRootPath != rootPath else { return }
        stop()
        watchedRootPath = rootPath

        let handler = Unmanaged.passRetained(
            Handler(
                worktreeRootPath: rootPath,
                gitDirectoryPath: gitPath,
                onChanges: onChanges
            )
        )
        var context = FSEventStreamContext(
            version: 0,
            info: handler.toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagUseCFTypes
                | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagWatchRoot
        )
        guard let stream = FSEventStreamCreate(
            nil,
            Self.callback,
            &context,
            Self.watchedPaths(rootPath: rootPath, gitDirectoryPath: gitPath) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.5,
            flags
        ) else {
            handler.release()
            watchedRootPath = nil
            return
        }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
        self.handler = handler
    }

    func stop() {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
        watchedRootPath = nil
        // Release after any callback already queued on the serial queue has finished.
        if let handler {
            queue.async { handler.release() }
        }
        handler = nil
    }

    private static let callback: FSEventStreamCallback = { _, info, count, eventPaths, eventFlags, _ in
        guard let info else { return }
        let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
        let paths = unsafeBitCast(eventPaths, to: NSArray.self)
        var pairs: [(String, Int)] = []
        pairs.reserveCapacity(count)
        for index in 0..<count {
            guard let path = paths[index] as? String else { continue }
            pairs.append((path, Int(eventFlags[index])))
        }
        let batch = filterBatch(
            pairs,
            worktreeRootPath: handler.worktreeRootPath,
            gitDirectoryPath: handler.gitDirectoryPath
        )
        guard !batch.isEmpty else { return }
        handler.onChanges(batch)
    }

    nonisolated static func filterBatch(
        _ events: [(path: String, flags: Int)],
        worktreeRootPath: String,
        gitDirectoryPath: String? = nil
    ) -> WorkingTreeChangeBatch {
        let normalizedRoot = normalizedPath(worktreeRootPath)
        let normalizedGitDir = gitDirectoryPath.map(normalizedPath)
        var seenPaths: Set<String> = []
        var relativePaths: [String] = []
        var requiresRescan = false
        var headChanged = false

        for event in events {
            guard let classified = filterEvent(
                path: event.path,
                flags: event.flags,
                worktreeRootPath: normalizedRoot,
                gitDirectoryPath: normalizedGitDir
            ) else {
                continue
            }
            switch classified {
            case .rescan:
                requiresRescan = true
            case .head:
                headChanged = true
            case .path(let relativePath):
                if seenPaths.insert(relativePath).inserted {
                    relativePaths.append(relativePath)
                }
            }
        }
        return WorkingTreeChangeBatch(
            relativePaths: relativePaths,
            requiresRescan: requiresRescan,
            headChanged: headChanged
        )
    }

    /// Classifies a single FSEvents callback entry. Drops anything inside `.git` or `gitDirectoryPath`
    /// and non-content events (such as Finder xattr updates).
    nonisolated static func filterEvent(
        path: String,
        flags: Int,
        worktreeRootPath: String,
        gitDirectoryPath: String? = nil
    ) -> WorkingTreeChangeEvent? {
        let rescanFlags = kFSEventStreamEventFlagMustScanSubDirs
            | kFSEventStreamEventFlagRootChanged
            | kFSEventStreamEventFlagUserDropped
            | kFSEventStreamEventFlagKernelDropped
        if flags & rescanFlags != 0 {
            return .rescan
        }

        let cleanPath = normalizedPath(path)
        let cleanRoot = normalizedPath(worktreeRootPath)

        // Git moves HEAD by renaming HEAD.lock over HEAD and appends to logs/HEAD, so both
        // signal a command such as reset, checkout or rebase run from outside Commit+.
        let headGitDirectory = gitDirectoryPath.map(normalizedPath) ?? cleanRoot + "/.git"
        if cleanPath == headGitDirectory + "/HEAD" || cleanPath == headGitDirectory + "/logs/HEAD" {
            let headFlags = kFSEventStreamEventFlagItemCreated
                | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemModified
            return flags & headFlags != 0 ? .head : nil
        }

        if let gitDirectoryPath {
            let cleanGit = normalizedPath(gitDirectoryPath)
            if cleanPath == cleanGit || cleanPath.hasPrefix(cleanGit + "/") {
                return nil
            }
        }

        if cleanPath == cleanRoot + "/.git"
            || cleanPath.hasPrefix(cleanRoot + "/.git/")
            || cleanPath.contains("/.git/")
            || cleanPath.hasSuffix("/.git") {
            return nil
        }

        let mutationFlags = kFSEventStreamEventFlagItemCreated
            | kFSEventStreamEventFlagItemRemoved
            | kFSEventStreamEventFlagItemRenamed
            | kFSEventStreamEventFlagItemModified
            | kFSEventStreamEventFlagItemInodeMetaMod
            | kFSEventStreamEventFlagItemCloned
        guard flags & mutationFlags != 0 else {
            return nil
        }

        let rootPrefix = cleanRoot.hasSuffix("/") ? cleanRoot : cleanRoot + "/"
        guard cleanPath.hasPrefix(rootPrefix) else {
            return nil
        }

        let relativePath = String(cleanPath.dropFirst(rootPrefix.count))
        guard !relativePath.isEmpty else { return nil }
        return .path(relativePath)
    }

    /// A linked worktree keeps its HEAD in a Git directory outside the worktree, so watch it too.
    nonisolated static func watchedPaths(rootPath: String, gitDirectoryPath: String?) -> [String] {
        guard let gitDirectoryPath,
              gitDirectoryPath != rootPath,
              !gitDirectoryPath.hasPrefix(rootPath + "/") else {
            return [rootPath]
        }
        return [rootPath, gitDirectoryPath]
    }

    nonisolated private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }
}
