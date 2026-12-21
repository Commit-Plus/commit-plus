// SPDX-License-Identifier: AGPL-3.0-or-later
import Darwin
import Foundation

/// Local Unix domain socket server that receives mutation requests from the bundled `commit mcp` helper.
/// Only connections from processes running as the same effective user ID (`getpeereid`) are accepted.
final class AgentRequestServer: @unchecked Sendable {
    typealias RequestHandler = @Sendable (AgentRequest) async -> AgentResponse

    private struct SocketIdentity: Equatable {
        let dev: dev_t
        let ino: ino_t
    }

    let socketURL: URL
    private let handler: RequestHandler
    private let queue = DispatchQueue(label: "macgit.agent-request-server", qos: .userInitiated)
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var boundIdentity: SocketIdentity?
    private var isStopped = false

    var isListening: Bool {
        lock.withLock { listenFD >= 0 && !isStopped }
    }

    init(
        socketURL: URL,
        handler: @escaping RequestHandler
    ) {
        self.socketURL = socketURL
        self.handler = handler
    }

    deinit {
        stop()
    }

    func start() throws {
        let directoryURL = socketURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        _ = Darwin.chmod(directoryURL.path, 0o700)

        let socketPath = socketURL.path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = socketPath.utf8CString
        let maxPathLen = MemoryLayout.size(ofValue: address.sun_path)
        guard pathBytes.count <= maxPathLen else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(ENAMETOOLONG),
                userInfo: [NSLocalizedDescriptionKey: "Agent socket path exceeds sun_path limit."]
            )
        }
        withUnsafeMutablePointer(to: &address.sun_path) { ptr in
            ptr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { dest in
                for (index, byte) in pathBytes.enumerated() {
                    dest[index] = byte
                }
            }
        }

        // Probe existing socket path before unlinking so a second Commit+ instance never
        // steals or deletes a live instance's socket.
        switch Self.probeExistingSocket(address: address) {
        case .liveListener:
            NSLog("AgentRequestServer: another Commit+ instance already owns %@; skipping listener startup.", socketPath)
            lock.withLock {
                self.listenFD = -1
                self.acceptSource = nil
                self.boundIdentity = nil
                self.isStopped = true
            }
            return
        case .stale:
            _ = Darwin.unlink(socketPath)
        case .absent:
            break
        case .error(let err):
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "Cannot use agent socket path: \(String(cString: strerror(err)))"]
            )
        }

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(errno),
                userInfo: [NSLocalizedDescriptionKey: "Failed to create agent socket."]
            )
        }

        let bindResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0 else {
            let err = errno
            Darwin.close(fd)
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "Failed to bind agent socket: \(String(cString: strerror(err)))"]
            )
        }

        _ = Darwin.chmod(socketPath, 0o600)
        let identity = Self.socketIdentity(at: socketPath)

        guard Darwin.listen(fd, 16) == 0 else {
            let err = errno
            Darwin.close(fd)
            if let identity, Self.socketIdentity(at: socketPath) == identity {
                _ = Darwin.unlink(socketPath)
            }
            throw NSError(
                domain: NSPOSIXErrorDomain,
                code: Int(err),
                userInfo: [NSLocalizedDescriptionKey: "Failed to listen on agent socket: \(String(cString: strerror(err)))"]
            )
        }

        // Set non-blocking for DispatchSource accept loop.
        let flags = Darwin.fcntl(fd, F_GETFL)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            self?.acceptPendingConnections()
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        lock.withLock {
            self.listenFD = fd
            self.acceptSource = source
            self.boundIdentity = identity
            self.isStopped = false
        }
        source.resume()
    }

    func stop() {
        let (sourceToCancel, ownedIdentity): (DispatchSourceRead?, SocketIdentity?) = lock.withLock {
            guard !isStopped else { return (nil, nil) }
            isStopped = true
            let source = acceptSource
            let identity = boundIdentity
            acceptSource = nil
            boundIdentity = nil
            listenFD = -1
            return (source, identity)
        }
        sourceToCancel?.cancel()
        if let ownedIdentity, Self.socketIdentity(at: socketURL.path) == ownedIdentity {
            _ = Darwin.unlink(socketURL.path)
        }
    }

    private enum ExistingSocketProbe {
        case absent
        case stale
        case liveListener
        case error(Int32)
    }

    private static func probeExistingSocket(address: sockaddr_un) -> ExistingSocketProbe {
        let probeFD = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard probeFD >= 0 else { return .error(errno) }
        defer { Darwin.close(probeFD) }

        var addr = address
        let rc = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                Darwin.connect(probeFD, sockPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc == 0 {
            return .liveListener
        }
        switch errno {
        case ENOENT:
            return .absent
        case ECONNREFUSED:
            return .stale
        default:
            return .error(errno)
        }
    }

    private static func socketIdentity(at path: String) -> SocketIdentity? {
        var st = stat()
        guard Darwin.lstat(path, &st) == 0 else { return nil }
        return SocketIdentity(dev: st.st_dev, ino: st.st_ino)
    }

    private func acceptPendingConnections() {
        let serverFD = lock.withLock { listenFD }
        guard serverFD >= 0 else { return }

        while true {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                    Darwin.accept(serverFD, sockPtr, &clientLen)
                }
            }
            if clientFD < 0 {
                if errno == EAGAIN || errno == EWOULDBLOCK {
                    break
                }
                if errno == EINTR {
                    continue
                }
                break
            }

            let handler = self.handler
            DispatchQueue.global(qos: .userInitiated).async {
                Self.handleConnection(clientFD: clientFD, handler: handler)
            }
        }
    }

    private static func handleConnection(clientFD: Int32, handler: @escaping RequestHandler) {
        // Ensure accepted socket is blocking with reasonable timeouts and no SIGPIPE.
        let flags = Darwin.fcntl(clientFD, F_GETFL)
        if flags >= 0 {
            _ = Darwin.fcntl(clientFD, F_SETFL, flags & ~O_NONBLOCK)
        }
        var noSigPipe: Int32 = 1
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = Darwin.setsockopt(clientFD, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        // Authenticate peer UID via getpeereid.
        var peerUID: uid_t = 0
        var peerGID: gid_t = 0
        guard Darwin.getpeereid(clientFD, &peerUID, &peerGID) == 0,
              peerUID == Darwin.geteuid() else {
            Darwin.close(clientFD)
            return
        }

        // Read one newline-terminated JSON request up to the size cap.
        var requestData = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        var exceededLimit = false
        while true {
            let n = Darwin.read(clientFD, &chunk, chunk.count)
            if n > 0 {
                requestData.append(contentsOf: chunk[0..<n])
                if requestData.count > AgentChannelConstants.maxMessageBytes {
                    exceededLimit = true
                    break
                }
                if let newlineIndex = requestData.firstIndex(of: 0x0A) {
                    requestData = Data(requestData[..<newlineIndex])
                    break
                }
            } else if n == 0 {
                break
            } else if errno == EINTR {
                continue
            } else {
                Darwin.close(clientFD)
                return
            }
        }

        if exceededLimit {
            writeResponse(.failure("Request exceeded maximum allowed size."), to: clientFD)
            Darwin.close(clientFD)
            return
        }

        guard !requestData.isEmpty else {
            Darwin.close(clientFD)
            return
        }

        let request: AgentRequest
        do {
            request = try JSONDecoder().decode(AgentRequest.self, from: requestData)
        } catch {
            writeResponse(.failure("Invalid agent request payload."), to: clientFD)
            Darwin.close(clientFD)
            return
        }

        guard request.protocolVersion == AgentChannelConstants.protocolVersion else {
            writeResponse(
                .failure("Unsupported agent protocol version \(request.protocolVersion). Update Commit+ or reinstall the command-line tool."),
                to: clientFD
            )
            Darwin.close(clientFD)
            return
        }

        Task {
            let response = await handler(request)
            Self.writeResponse(response, to: clientFD)
            Darwin.close(clientFD)
        }
    }

    private static func writeResponse(_ response: AgentResponse, to fd: Int32) {
        let encoder = JSONEncoder()
        guard var data = try? encoder.encode(response) else { return }
        data.append(0x0A)
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let n = Darwin.write(fd, base.advanced(by: written), rawBuffer.count - written)
                if n > 0 {
                    written += n
                } else if n < 0 && errno == EINTR {
                    continue
                } else {
                    break
                }
            }
        }
    }
}
