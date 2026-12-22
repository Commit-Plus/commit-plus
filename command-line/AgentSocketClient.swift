// SPDX-License-Identifier: AGPL-3.0-or-later
import AppKit
import Darwin
import Foundation

nonisolated final class AgentSocketClient: AgentAppChannel, @unchecked Sendable {
    private let socketURL: URL
    private let launchApp: @Sendable (URL) async throws -> Void
    private let retryTimeout: TimeInterval
    private let retryInterval: TimeInterval
    private let ioTimeoutSeconds: Int

    init(
        socketURL: URL,
        applicationURL: URL? = nil,
        retryTimeout: TimeInterval = 20.0,
        retryInterval: TimeInterval = 0.25,
        ioTimeoutSeconds: Int = 300,
        launchApp: (@Sendable (URL) async throws -> Void)? = nil
    ) {
        self.socketURL = socketURL
        self.retryTimeout = retryTimeout
        self.retryInterval = retryInterval
        self.ioTimeoutSeconds = ioTimeoutSeconds
        if let launchApp {
            self.launchApp = launchApp
        } else {
            self.launchApp = { repositoryURL in
                guard let applicationURL else {
                    throw RepositoryOpenError.message("Commit+ is required for this tool, but Commit+.app could not be located.")
                }
                let openURL = RepositoryOpenRequest.url(for: repositoryURL, background: true)
                try await Self.openInBackground(openURL, withApplicationAt: applicationURL)
            }
        }
    }

    @MainActor
    private static func openInBackground(_ url: URL, withApplicationAt applicationURL: URL) async throws {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.addsToRecentItems = false
        _ = try await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: config)
    }

    func sendMutation(_ request: AgentRequest) async throws -> AgentResponse {
        do {
            return try await sendOnce(request)
        } catch let error as SocketConnectError where error.isAppNotRunning {
            let repoURL = URL(fileURLWithPath: request.repositoryPath, isDirectory: true)
            do {
                try await launchApp(repoURL)
            } catch {
                throw RepositoryOpenError.message(
                    "Commit+ is required for this tool, and Commit+ could not be launched: \(error.localizedDescription)"
                )
            }
            let deadline = Date().addingTimeInterval(retryTimeout)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: UInt64(retryInterval * 1_000_000_000))
                do {
                    return try await sendOnce(request)
                } catch let retryError as SocketConnectError where retryError.isAppNotRunning {
                    continue
                }
            }
            throw RepositoryOpenError.message(
                "Commit+ is required for this tool, but Commit+ did not respond within \(Int(retryTimeout)) seconds."
            )
        }
    }

    func notifyCheckpointsChanged(_ request: AgentRequest) async {
        guard FileManager.default.fileExists(atPath: socketURL.path) else { return }
        _ = try? await sendOnce(request, timeoutSeconds: 5)
    }

    private func sendOnce(_ request: AgentRequest, timeoutSeconds: Int? = nil) async throws -> AgentResponse {
        let timeout = timeoutSeconds ?? ioTimeoutSeconds
        let socketPath = socketURL.path
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let response = try Self.performSyncExchange(
                        request: request,
                        socketPath: socketPath,
                        timeoutSeconds: timeout
                    )
                    continuation.resume(returning: response)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private struct SocketConnectError: LocalizedError {
        let code: Int32
        var isAppNotRunning: Bool {
            code == ENOENT || code == ECONNREFUSED
        }
        var errorDescription: String? {
            "Commit+ is required for this tool (socket error \(code): \(String(cString: strerror(code))))."
        }
    }

    private static func performSyncExchange(
        request: AgentRequest,
        socketPath: String,
        timeoutSeconds: Int
    ) throws -> AgentResponse {
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw RepositoryOpenError.message("Commit+ is required for this tool (could not open socket).")
        }
        defer { Darwin.close(fd) }

        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        var tv = timeval(tv_sec: timeoutSeconds, tv_usec: 0)
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxPathLen = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= maxPathLen else {
            throw RepositoryOpenError.message("Commit+ agent socket path is too long.")
        }
        withUnsafeMutablePointer(to: &address.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dest in
                for (index, byte) in pathBytes.enumerated() {
                    dest[index] = byte
                }
            }
        }

        let connectResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connectResult == 0 else {
            throw SocketConnectError(code: errno)
        }

        let encoder = JSONEncoder()
        var payload = try encoder.encode(request)
        payload.append(0x0A)
        guard payload.count <= AgentChannelConstants.maxMessageBytes else {
            throw RepositoryOpenError.message("Request exceeds the maximum message size.")
        }

        try payload.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    throw RepositoryOpenError.message("Commit+ closed the connection before receiving the request.")
                }
            }
        }

        var responseData = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.read(fd, &chunk, chunk.count)
            if n > 0 {
                responseData.append(contentsOf: chunk[0..<n])
                if let newlineIndex = responseData.firstIndex(of: 0x0A) {
                    responseData = Data(responseData[..<newlineIndex])
                    break
                }
                if responseData.count > AgentChannelConstants.maxMessageBytes {
                    throw RepositoryOpenError.message("Response from Commit+ exceeded maximum size.")
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                throw RepositoryOpenError.message("Commit+ did not reply in time. The operation may still complete in the app. Check the repository state (for example list_checkpoints or git log) before retrying.")
            }
        }

        guard !responseData.isEmpty else {
            throw RepositoryOpenError.message("Commit+ closed the connection without replying.")
        }
        return try JSONDecoder().decode(AgentResponse.self, from: responseData)
    }
}
