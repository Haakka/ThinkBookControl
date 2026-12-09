import Darwin
import Darwin.membership
import Foundation
import ThinkBookShared

// Mutable server and peer state is confined to the socket queue.
final class SocketServer: @unchecked Sendable {
    typealias Handler = @MainActor (IPCRequest) async -> IPCResponse

    private final class Peer: @unchecked Sendable {
        let socket: IPCSocketDescriptor
        var fd: Int32 { socket.fd }
        let reader: DispatchSourceRead
        var writer: DispatchSourceWrite?
        var input = Data()
        var output = Data()
        var readerPaused = false
        var requestPending = false
        var inputClosed = false
        var subscribed = false
        var lastActivity = monotonicNow()

        init(socket: IPCSocketDescriptor, queue: DispatchQueue) {
            self.socket = socket
            reader = DispatchSource.makeReadSource(fileDescriptor: socket.fd, queue: queue)
            socket.keepAlive(untilCancelled: reader)
        }

        func pauseReads(_ pause: Bool) {
            guard readerPaused != pause else { return }
            readerPaused = pause
            if pause { reader.suspend() } else { reader.resume() }
        }
    }

    private let path: String
    private let queue = DispatchQueue(label: "thinkbook.socket")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let membershipQueue = DispatchQueue(label: "thinkbook.socket.membership", qos: .utility)
    private let handler: Handler
    private var listener: DispatchSourceRead?
    private var reapTimer: DispatchSourceTimer?
    private var lockFile: Int32 = -1
    private var identity: (device: dev_t, inode: ino_t)?
    private var peers: [Int32: Peer] = [:]
    private var pendingMembership: [Int32: IPCSocketDescriptor] = [:]

    init(path: String = IPCWire.socketPath, handler: @escaping Handler) {
        self.path = path
        self.handler = handler
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit { stop() }

    func start() throws {
        try queue.sync {
            guard listener == nil else { return }
            lockFile = open(path + ".lock", O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_RDWR, 0o600)
            guard lockFile >= 0 else { throw posixError() }
            do {
                var info = stat()
                guard fstat(lockFile, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_uid == geteuid(), info.st_mode & 0o077 == 0, info.st_nlink == 1 else {
                    throw IPCError.unavailable("Invalid control socket lock file")
                }
                guard flock(lockFile, LOCK_EX | LOCK_NB) == 0 else {
                    throw IPCError.unavailable("Another daemon owns the ThinkBook control socket")
                }
                try bindListener()
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + 5, repeating: .seconds(5))
                timer.setEventHandler { [weak self] in self?.reapPeers() }
                reapTimer = timer
                timer.resume()
            } catch {
                removeSocket()
                close(lockFile)
                lockFile = -1
                throw error
            }
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil { stopOnQueue() }
        else { queue.sync { stopOnQueue() } }
    }

    private func stopOnQueue() {
        for peer in Array(peers.values) { disconnect(peer) }
        pendingMembership.removeAll()
        reapTimer?.cancel()
        reapTimer = nil
        listener?.cancel()
        listener = nil
        removeSocket()
        if lockFile >= 0 { close(lockFile) }
        lockFile = -1
    }

    func publish(_ telemetry: TelemetrySnapshot) {
        queue.async { [weak self] in
            guard let self, let event = try? IPCWire.line(IPCEvent(telemetry: telemetry)) else { return }
            for peer in Array(peers.values) where peer.subscribed {
                // A slow subscriber can skip frames. Keep the RPC reply buffer bounded.
                if peer.output.isEmpty && !peer.requestPending { enqueue(event, for: peer) }
            }
        }
    }

    private func bindListener() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw posixError() }
        var started = false
        defer { if !started { close(fd) } }
        try configureSocket(fd)
        let bound = try IPCWire.withSocketAddress(path: path) { bind(fd, $0, $1) }
        if bound != 0 {
            guard errno == EADDRINUSE else { throw posixError() }
            try removeStaleSocket()
            guard try IPCWire.withSocketAddress(path: path, { bind(fd, $0, $1) }) == 0 else { throw posixError() }
        }
        var info = stat()
        guard lstat(path, &info) == 0 else { throw posixError() }
        identity = (info.st_dev, info.st_ino)
        guard chmod(path, 0o666) == 0, listen(fd, 32) == 0 else { throw posixError() }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptPeers(on: fd) }
        source.setCancelHandler { close(fd) }
        listener = source
        source.resume()
        started = true
    }

    private func configureSocket(_ fd: Int32) throws {
        var noSigpipe: Int32 = 1
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw posixError()
        }
    }

    private func removeStaleSocket() throws {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK, info.st_uid == geteuid() else {
            throw IPCError.unavailable("The control socket path is already in use")
        }
        let probe = socket(AF_UNIX, SOCK_STREAM, 0)
        guard probe >= 0 else { throw posixError() }
        defer { close(probe) }
        try configureSocket(probe)
        let result = try IPCWire.withSocketAddress(path: path) { connect(probe, $0, $1) }
        guard result != 0, errno == ECONNREFUSED else {
            throw IPCError.unavailable("The control socket is already accepting connections")
        }
        var current = stat()
        guard lstat(path, &current) == 0, current.st_dev == info.st_dev, current.st_ino == info.st_ino,
              unlink(path) == 0 else { throw posixError() }
    }

    private func removeSocket() {
        guard let identity else { return }
        var info = stat()
        if lstat(path, &info) == 0, info.st_dev == identity.device, info.st_ino == identity.inode {
            unlink(path)
        }
        self.identity = nil
    }

    private func acceptPeers(on listenerFD: Int32) {
        for _ in 0..<32 {
            let fd = accept(listenerFD, nil, nil)
            if fd < 0 && errno == EINTR { continue }
            guard fd >= 0 else { return }
            let socket = IPCSocketDescriptor(fd)
            guard (try? configureSocket(fd)) != nil, peers.count + pendingMembership.count < 32 else { continue }
            authorize(socket)
        }
    }

    private func authorize(_ socket: IPCSocketDescriptor) {
        var credentials = xucred()
        var size = socklen_t(MemoryLayout<xucred>.size)
        let adminGroup: gid_t = 80
        guard getsockopt(socket.fd, SOL_LOCAL, LOCAL_PEERCRED, &credentials, &size) == 0,
              size == MemoryLayout<xucred>.size, credentials.cr_version == XUCRED_VERSION,
              credentials.cr_uid != uid_t.max else { return }
        let uid = credentials.cr_uid
        let groupCount = Int(credentials.cr_ngroups)
        guard (1...MemoryLayout.size(ofValue: credentials.cr_groups) / MemoryLayout<gid_t>.stride)
            .contains(groupCount) else { return }
        let isAdmin = withUnsafeBytes(of: credentials.cr_groups) {
            let groups = $0.bindMemory(to: gid_t.self)
            return groups.prefix(groupCount).contains(adminGroup)
        }
        if uid == 0 || isAdmin {
            addPeer(socket)
            return
        }
        // Darwin exposes a bounded advisory group list in xucred. Ask Directory Services
        // using the effective UID, without blocking reads, replies or socket shutdown.
        guard pendingMembership.count < 8 else { return }
        pendingMembership[socket.fd] = socket
        membershipQueue.async { [weak self, weak socket] in
            guard socket != nil else { return }
            let allowed = Self.isMember(uid, of: adminGroup)
            self?.queue.async { [weak self, weak socket] in
                guard let self, let socket, pendingMembership.removeValue(forKey: socket.fd) === socket else { return }
                if allowed { addPeer(socket) }
            }
        }
    }

    private static func isMember(_ uid: uid_t, of group: gid_t) -> Bool {
        var user = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var admin = user
        var member: Int32 = 0
        return withUnsafeMutableBytes(of: &user) { userBytes in
            withUnsafeMutableBytes(of: &admin) { adminBytes in
                let userID = userBytes.bindMemory(to: UInt8.self).baseAddress!
                let adminID = adminBytes.bindMemory(to: UInt8.self).baseAddress!
                return mbr_uid_to_uuid(uid, userID) == 0
                    && mbr_gid_to_uuid(group, adminID) == 0
                    && mbr_check_membership(userID, adminID, &member) == 0 && member == 1
            }
        }
    }

    private func addPeer(_ socket: IPCSocketDescriptor) {
        let peer = Peer(socket: socket, queue: queue)
        peers[peer.fd] = peer
        peer.reader.setEventHandler { [weak self, weak peer] in
            if let peer { self?.receive(peer) }
        }
        peer.reader.resume()
    }

    private func reapPeers() {
        let now = monotonicNow()
        for peer in Array(peers.values) where (!peer.subscribed || !peer.output.isEmpty)
            && now - peer.lastActivity >= 30 {
            disconnect(peer)
        }
    }

    private func receive(_ peer: Peer) {
        guard peers[peer.fd] === peer, !peer.readerPaused else { return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<8 {
            let capacity = IPCWire.maxFrameBytes - peer.input.count
            let count = buffer.withUnsafeMutableBytes { recv(peer.fd, $0.baseAddress, min($0.count, capacity), 0) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { break }
            if count == 0 {
                peer.inputClosed = true
                peer.pauseReads(true)
                break
            }
            guard count > 0 else {
                disconnect(peer)
                return
            }
            peer.lastActivity = monotonicNow()
            peer.input.append(contentsOf: buffer.prefix(count))
            processFrame(peer)
            if peers[peer.fd] !== peer || peer.readerPaused { return }
        }
        processFrame(peer)
    }

    private func processFrame(_ peer: Peer) {
        guard peers[peer.fd] === peer, !peer.requestPending, peer.output.isEmpty else { return }
        guard let newline = peer.input.firstIndex(of: 0x0A) else {
            if peer.input.count == IPCWire.maxFrameBytes || (peer.inputClosed && !peer.subscribed) {
                disconnect(peer)
            } else {
                peer.pauseReads(peer.inputClosed)
            }
            return
        }
        let frame = Data(peer.input[..<newline])
        peer.input = Data(peer.input[peer.input.index(after: newline)...])
        peer.requestPending = true
        peer.pauseReads(true)

        if let request = try? IPCWire.decoder().decode(IPCRequest.self, from: frame), request.jsonrpc == "2.0" {
            Task { @MainActor [weak self, weak peer] in
                guard let self, let peer else { return }
                let response = await handler(request)
                queue.async { [weak self, weak peer] in
                    guard let self, let peer else { return }
                    finish(response, for: peer)
                }
            }
        } else {
            let code: Int
            let reason: String
            let id: IPCID?
            if let object = (try? JSONSerialization.jsonObject(with: frame, options: .fragmentsAllowed)) {
                if let envelope = try? IPCWire.decoder().decode(RequestEnvelope.self, from: frame),
                   envelope.jsonrpc == "2.0", object is [String: Any] {
                    (code, reason, id) = (-32602, "Invalid params", envelope.id)
                } else {
                    (code, reason, id) = (-32600, "Invalid Request", nil)
                }
            } else {
                (code, reason, id) = (-32700, "Parse error", nil)
            }
            queue.async { [weak self, weak peer] in
                guard let self, let peer else { return }
                finish(.init(id: id, error: .init(code: code, message: reason)), for: peer)
            }
        }
    }

    private struct RequestEnvelope: Decodable {
        let jsonrpc: String
        let id: IPCID
        let method: String
    }

    private func finish(_ response: IPCResponse, for peer: Peer) {
        guard peers[peer.fd] === peer else { return }
        if response.result?.subscribed == true { peer.subscribed = true }
        if let frame = try? IPCWire.line(response) {
            enqueue(frame, for: peer)
        } else { disconnect(peer) }
        peer.requestPending = false
        processFrame(peer)
    }

    private func enqueue(_ data: Data, for peer: Peer) {
        guard peer.output.count + data.count <= IPCWire.maxFrameBytes else {
            disconnect(peer)
            return
        }
        if peer.output.isEmpty { peer.lastActivity = monotonicNow() }
        peer.output.append(data)
        peer.pauseReads(true)
        flush(peer)
    }

    private func flush(_ peer: Peer) {
        guard peers[peer.fd] === peer else { return }
        while !peer.output.isEmpty {
            let count = peer.output.withUnsafeBytes { send(peer.fd, $0.baseAddress, $0.count, 0) }
            if count > 0 {
                peer.output.removeFirst(count)
                peer.lastActivity = monotonicNow()
            } else if count < 0 && errno == EINTR {
                continue
            } else if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if peer.writer == nil {
                    let writer = DispatchSource.makeWriteSource(fileDescriptor: peer.fd, queue: queue)
                    writer.setEventHandler { [weak self, weak peer] in
                        if let peer { self?.flush(peer) }
                    }
                    peer.socket.keepAlive(untilCancelled: writer)
                    peer.writer = writer
                    writer.resume()
                }
                return
            } else {
                disconnect(peer)
                return
            }
        }
        peer.writer?.cancel()
        peer.writer = nil
        processFrame(peer)
    }

    private func disconnect(_ peer: Peer) {
        guard peers[peer.fd] === peer else { return }
        peers.removeValue(forKey: peer.fd)
        peer.writer?.cancel()
        peer.writer = nil
        peer.pauseReads(false)
        peer.reader.cancel()
    }
}
