import Darwin
import Foundation
import ThinkBookShared

enum DaemonConnectionState: Equatable, Sendable {
    case connecting
    case connected
    case legacyPreview
    case disconnected

    var label: String {
        switch self {
        case .connecting: "连接中"
        case .connected: "守护运行中"
        case .legacyPreview: "只读预览"
        case .disconnected: "未连接"
        }
    }
}

struct DaemonEventHandlers: Sendable {
    var onConnectionState: @Sendable (DaemonConnectionState, String?) -> Void
    var onTelemetry: @Sendable (TelemetrySnapshot, [ScenarioProfile]?) -> Void
    var onConfig: (@Sendable (DaemonConfig) -> Void)? = nil
    var onReconnectCountChanged: (@Sendable (Int) -> Void)? = nil
}

final class DaemonClient: @unchecked Sendable {
    private struct FramePeek: Decodable {
        let method: String?
        let id: IPCID?
    }

    private struct PendingRPC {
        let complete: (Result<IPCAcknowledgement, Error>) -> Void
        let timeoutWork: DispatchWorkItem
    }

    private let queue = DispatchQueue(label: "local.thinkbook.daemon-client")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let socketPath: String
    private let legacyPath: String
    private let handlers: DaemonEventHandlers
    private let heartbeatTimeoutSec: TimeInterval = 8.0

    private var socket: IPCSocketDescriptor?
    private var fd: Int32 { socket?.fd ?? -1 }
    private var isConnected = false
    private var stopped = true

    private var readSource: DispatchSourceRead?
    private var writeSource: DispatchSourceWrite?
    private var connectSource: DispatchSourceWrite?
    private var connectTimeout: DispatchWorkItem?
    private var reconnectWork: DispatchWorkItem?
    private var legacyTimer: DispatchSourceTimer?
    private var heartbeatTimer: DispatchSourceTimer?
    private var lastMessageReceivedAt: Date?

    private var inputBuffer = Data()
    private var outputBuffer = Data()
    private var nextID: Int64 = 1
    private var pending: [Int64: PendingRPC] = [:]
    private var backoffSeconds: TimeInterval = 0.5
    private var hasConnectedOnce = false
    private var reconnectCount = 0

    init(
        socketPath: String = IPCWire.socketPath,
        legacyPath: String = DaemonConfig.legacyStatusPath,
        handlers: DaemonEventHandlers
    ) {
        self.socketPath = socketPath
        self.legacyPath = legacyPath
        self.handlers = handlers
        queue.setSpecific(key: queueKey, value: true)
    }

    deinit {
        stop()
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.stopped else { return }
            self.stopped = false
            // Connect first; legacy polling starts only if connection fails/disconnects,
            // avoiding a startup race where legacy polling overwrites the initial handshake state.
            self.connectNow()
        }
    }

    func stop() {
        if DispatchQueue.getSpecific(key: queueKey) != nil { stopOnQueue() }
        else { queue.sync { stopOnQueue() } }
    }

    private func stopOnQueue() {
        stopped = true
        reconnectWork?.cancel()
        reconnectWork = nil
        stopLegacyPolling()
        stopHeartbeatWatchdog()
        teardownSocket(reason: "客户端已停止", notifyState: false)
    }

    func reconnectImmediately() {
        queue.async { [weak self] in
            guard let self, !self.stopped else { return }
            self.backoffSeconds = 0.5
            self.reconnectWork?.cancel()
            self.reconnectWork = nil
            self.stopLegacyPolling()
            self.teardownSocket(reason: nil, notifyState: false)
            self.connectNow()
        }
    }

    func call(_ method: IPCMethod, params: IPCParameters? = nil, timeout: TimeInterval = 6.0) async throws -> IPCAcknowledgement {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: IPCError.unavailable("IPC 客户端已释放"))
                    return
                }
                guard self.isConnected, self.fd >= 0 else {
                    continuation.resume(throwing: IPCError.unavailable("守护进程 thinkbook-controld 未连接"))
                    return
                }

                self.sendRequest(method, params: params, timeout: timeout) {
                    continuation.resume(with: $0)
                }
            }
        }
    }

    func setCooperativeConfig(_ config: CooperativeConfig) async throws -> IPCAcknowledgement {
        try await call(.setCooperativeConfig, params: .init(cooperative: config.clamped))
    }

    func clearFaultLatch() async throws -> IPCAcknowledgement {
        try await call(.clearFaultLatch)
    }

    func getGpuProcesses() async throws -> [GpuProcessUsage] {
        try await call(.getGpuProcesses, timeout: 3.0).gpuProcesses ?? []
    }

    private func sendRequest(
        _ method: IPCMethod, params: IPCParameters? = nil, timeout: TimeInterval = 6,
        completion: @escaping (Result<IPCAcknowledgement, Error>) -> Void
    ) {
        let reqID = nextID
        nextID &+= 1
        let frame: Data
        do {
            frame = try IPCWire.line(IPCRequest(id: .number(reqID), method: method, params: params))
        } catch {
            completion(.failure(error))
            return
        }
        guard pending.count < 32, frame.count <= IPCWire.maxFrameBytes - outputBuffer.count else {
            completion(.failure(IPCError.unavailable("IPC 请求队列已满")))
            return
        }

        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self, let entry = pending.removeValue(forKey: reqID) else { return }
            let reason = "IPC 请求超时 (\(method.rawValue))"
            handleDisconnect(reason: reason)
            entry.complete(.failure(IPCError.unavailable(reason)))
        }
        pending[reqID] = PendingRPC(complete: completion, timeoutWork: timeoutWork)
        queue.asyncAfter(deadline: .now() + timeout, execute: timeoutWork)
        outputBuffer.append(frame)
        flushOutput()
    }

    // MARK: - Socket Connection Lifecycle

    private func connectNow() {
        guard !stopped, socket == nil else { return }
        stopLegacyPolling()
        handlers.onConnectionState(.connecting, "正在连接 thinkbook-controld...")

        let sock = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else {
            handleDisconnect(reason: "创建 Unix Socket 失败")
            return
        }
        let connection = IPCSocketDescriptor(sock)
        socket = connection

        var noSigpipe: Int32 = 1
        guard fcntl(sock, F_SETFL, O_NONBLOCK) == 0,
              fcntl(sock, F_SETFD, FD_CLOEXEC) == 0,
              setsockopt(sock, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            handleDisconnect(reason: "配置 Socket 失败")
            return
        }

        let result: Int32
        do {
            result = try IPCWire.withSocketAddress(path: socketPath) { Darwin.connect(sock, $0, $1) }
        } catch {
            handleDisconnect(reason: error.localizedDescription)
            return
        }

        if result == 0 {
            finishConnect(connection)
            return
        }

        let err = errno
        guard err == EINPROGRESS else {
            let msg = err == ENOENT || err == ECONNREFUSED
                ? "守护进程 thinkbook-controld 尚未启动"
                : "连接失败 (\(String(cString: strerror(err))))"
            handleDisconnect(reason: msg)
            return
        }

        let source = DispatchSource.makeWriteSource(fileDescriptor: sock, queue: queue)
        source.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, socket === connection else { return }
            connectSource?.cancel()
            connectSource = nil
            connectTimeout?.cancel()
            connectTimeout = nil
            var sockErr: Int32 = 0
            var len = socklen_t(MemoryLayout<Int32>.size)
            if getsockopt(sock, SOL_SOCKET, SO_ERROR, &sockErr, &len) != 0 { sockErr = errno }
            if sockErr == 0 { finishConnect(connection) }
            else { handleDisconnect(reason: "无法连接守护进程 (\(String(cString: strerror(sockErr))))") }
        }
        connection.keepAlive(untilCancelled: source)
        connectSource = source
        source.resume()

        let timeout = DispatchWorkItem { [weak self, weak connection] in
            guard let self, let connection, socket === connection, connectSource != nil else { return }
            handleDisconnect(reason: "连接守护进程超时")
        }
        connectTimeout = timeout
        queue.asyncAfter(deadline: .now() + 6, execute: timeout)
    }

    private func finishConnect(_ connection: IPCSocketDescriptor) {
        do { try IPCWire.verifyDaemonPeer(connection.fd) }
        catch {
            handleDisconnect(reason: error.localizedDescription)
            return
        }

        stopLegacyPolling()
        installReadSource(for: connection)
        sendRequest(.getStatus) { [weak self, weak connection] status in
            guard let self, let connection, socket === connection else { return }
            do {
                let statusAck = try status.get()
                sendRequest(.subscribeTelemetry) { [weak self, weak connection] subscription in
                    guard let self, let connection, socket === connection else { return }
                    do {
                        let ack = try subscription.get()
                        guard ack.subscribed == true else {
                            throw IPCError.unavailable("守护进程未确认遥测订阅")
                        }
                        if hasConnectedOnce {
                            reconnectCount += 1
                            handlers.onReconnectCountChanged?(reconnectCount)
                        }
                        hasConnectedOnce = true
                        isConnected = true
                        backoffSeconds = 0.5
                        lastMessageReceivedAt = Date()
                        startHeartbeatWatchdog()
                        handlers.onConnectionState(.connected, "已连接 thinkbook-controld")
                        if let config = ack.config ?? statusAck.config {
                            handlers.onConfig?(config)
                        }
                        handlers.onTelemetry(ack.status, ack.profiles ?? statusAck.profiles)
                    } catch {
                        handleDisconnect(reason: error.localizedDescription)
                    }
                }
            } catch {
                handleDisconnect(reason: error.localizedDescription)
            }
        }
    }

    private func installReadSource(for connection: IPCSocketDescriptor) {
        let source = DispatchSource.makeReadSource(fileDescriptor: connection.fd, queue: queue)
        source.setEventHandler { [weak self, weak connection] in
            guard let self, let connection, socket === connection else { return }
            readAvailableBytes(from: connection)
        }
        connection.keepAlive(untilCancelled: source)
        readSource = source
        source.resume()
    }

    private func readAvailableBytes(from connection: IPCSocketDescriptor) {
        var buffer = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<16 {
            guard socket === connection else { return }
            let count = buffer.withUnsafeMutableBytes { recv(connection.fd, $0.baseAddress, $0.count, 0) }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) { return }
            guard count > 0 else {
                handleDisconnect(reason: count == 0 ? "守护进程已断开连接" : "读取 IPC 数据失败")
                return
            }
            inputBuffer.append(contentsOf: buffer.prefix(count))
            while let newline = inputBuffer.firstIndex(of: 0x0A) {
                guard inputBuffer.distance(from: inputBuffer.startIndex, to: newline) < IPCWire.maxFrameBytes else { break }
                let line = Data(inputBuffer[..<newline])
                inputBuffer.removeSubrange(...newline)
                if !line.isEmpty { processLine(line) }
                guard socket === connection else { return }
            }
            if inputBuffer.count >= IPCWire.maxFrameBytes {
                handleDisconnect(reason: "IPC 帧超出最大限制")
                return
            }
        }
    }

    private func processLine(_ line: Data) {
        let decoder = IPCWire.decoder()
        guard let peek = try? decoder.decode(FramePeek.self, from: line) else {
            return
        }

        lastMessageReceivedAt = Date()

        if peek.method == "telemetry" {
            if isConnected, let event = try? decoder.decode(IPCEvent.self, from: line), event.jsonrpc == "2.0" {
                handlers.onTelemetry(event.params, nil)
            }
            return
        }

        guard let response = try? decoder.decode(IPCResponse.self, from: line), response.jsonrpc == "2.0",
              (response.result == nil) != (response.error == nil) else {
            return
        }

        if case .number(let numericID) = response.id, let entry = pending.removeValue(forKey: numericID) {
            entry.timeoutWork.cancel()
            if let error = response.error {
                entry.complete(.failure(error))
            } else if let result = response.result {
                entry.complete(.success(result))
            }
        }
    }

    private func flushOutput() {
        guard let connection = socket else { return }
        while !outputBuffer.isEmpty {
            let sent = outputBuffer.withUnsafeBytes { ptr in
                send(fd, ptr.baseAddress, ptr.count, 0)
            }
            if sent > 0 {
                outputBuffer.removeFirst(sent)
            } else if sent < 0 && errno == EINTR {
                continue
            } else if sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
                if writeSource == nil {
                    let source = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
                    source.setEventHandler { [weak self, weak connection] in
                        guard let self, let connection, socket === connection else { return }
                        flushOutput()
                    }
                    connection.keepAlive(untilCancelled: source)
                    writeSource = source
                    source.resume()
                }
                return
            } else {
                handleDisconnect(reason: "写入 IPC 通道失败")
                return
            }
        }
        writeSource?.cancel()
        writeSource = nil
    }

    // MARK: - Heartbeat Watchdog

    private func startHeartbeatWatchdog() {
        stopHeartbeatWatchdog()
        guard !stopped else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 2.0, repeating: .seconds(2), leeway: .milliseconds(250))
        timer.setEventHandler { [weak self] in
            self?.checkHeartbeat()
        }
        heartbeatTimer = timer
        timer.resume()
    }

    private func stopHeartbeatWatchdog() {
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        lastMessageReceivedAt = nil
    }

    private func checkHeartbeat() {
        guard isConnected, !stopped, let last = lastMessageReceivedAt else { return }
        if Date().timeIntervalSince(last) > heartbeatTimeoutSec {
            handleDisconnect(reason: "遥测心跳超时 (>8s)，正在重连...")
        }
    }

    // MARK: - Disconnect & Reconnect

    private func handleDisconnect(reason: String) {
        teardownSocket(reason: reason, notifyState: true)
        guard !stopped else { return }
        startLegacyPolling()
        scheduleReconnect()
    }

    private func teardownSocket(reason: String?, notifyState: Bool) {
        stopHeartbeatWatchdog()
        socket = nil
        isConnected = false
        connectTimeout?.cancel()
        connectTimeout = nil
        connectSource?.cancel()
        connectSource = nil
        writeSource?.cancel()
        writeSource = nil
        readSource?.cancel()
        readSource = nil
        inputBuffer.removeAll(keepingCapacity: false)
        outputBuffer.removeAll(keepingCapacity: false)

        let stale = pending
        pending.removeAll()
        let errorMessage = reason ?? "连接已断开"
        for (_, entry) in stale {
            entry.timeoutWork.cancel()
            entry.complete(.failure(IPCError.unavailable(errorMessage)))
        }

        if notifyState {
            pollLegacyOnce(fallbackReason: reason)
        }
    }

    private func scheduleReconnect() {
        guard !stopped else { return }
        reconnectWork?.cancel()
        let delay = backoffSeconds
        backoffSeconds = min(15.0, backoffSeconds * 2.0)
        let work = DispatchWorkItem { [weak self] in
            self?.connectNow()
        }
        reconnectWork = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: - Legacy Read-Only Fallback Polling

    private func startLegacyPolling() {
        guard !stopped, socket == nil, legacyTimer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 1.0, repeating: .seconds(1), leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.pollLegacyOnce(fallbackReason: nil)
        }
        legacyTimer = timer
        timer.resume()
    }

    private func stopLegacyPolling() {
        legacyTimer?.cancel()
        legacyTimer = nil
    }

    private func pollLegacyOnce(fallbackReason: String?) {
        guard !isConnected, socket == nil, !stopped else { return }
        if let snapshot = try? LegacyStatusParser.parse(from: legacyPath) {
            handlers.onConnectionState(.legacyPreview, "只读预览模式 · 读取 \(legacyPath)")
            handlers.onTelemetry(snapshot, nil)
        } else {
            handlers.onConnectionState(.disconnected, fallbackReason ?? "未检测到守护进程或状态文件")
        }
    }
}
