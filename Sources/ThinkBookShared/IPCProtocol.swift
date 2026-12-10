import Darwin
import Foundation

public enum IPCMethod: String, Codable, CaseIterable, Sendable {
    case getStatus, getGpuProcesses, subscribeTelemetry, setProfile, saveCustomProfile, deleteCustomProfile
    case setManualFan, clearManualFan, triggerTurboBlast, cancelTurboBlast, updateProfileCurve
    case applyCpuTuning, confirmTrialMode, cancelTrialMode, setBiosCoTakeover
    case startAutoCoProbe, cancelAutoCoProbe, applyAutoCoRecommendation, dismissAutoCoResult
    case releaseAutoEC, resetCpuCoZero, exportDiagnostics
    case setCooperativeConfig, clearFaultLatch, getCpuTuningReadback
    case setCpuBoostLimit, testCpuBoostLimit
}

public enum IPCID: Codable, Equatable, Sendable {
    case number(Int64)
    case string(String)

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        if let number = try? value.decode(Int64.self) {
            self = .number(number)
        } else {
            self = .string(try value.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        switch self {
        case .number(let number): try value.encode(number)
        case .string(let string): try value.encode(string)
        }
    }
}

public struct IPCParameters: Codable, Equatable, Sendable {
    public var profileID: String?
    public var profile: ScenarioProfile?
    public var fan1RPM: Int?
    public var fan2RPM: Int?
    public var seconds: TimeInterval?
    public var cpuCurve: [FanCurvePoint]?
    public var gpuCurve: [FanCurvePoint]?
    public var smoothing: FanSmoothingConfig?
    public var cpuTuning: CpuTuningConfig?
    public var enabled: Bool?
    public var boostLimitMHz: Int?
    public var mode: AutoCoProbeMode?
    public var applyAllProfiles: Bool?
    public var cooperative: CooperativeConfig? = nil

    public init(
        profileID: String? = nil, profile: ScenarioProfile? = nil, fan1RPM: Int? = nil, fan2RPM: Int? = nil,
        seconds: TimeInterval? = nil, cpuCurve: [FanCurvePoint]? = nil, gpuCurve: [FanCurvePoint]? = nil,
        smoothing: FanSmoothingConfig? = nil, cpuTuning: CpuTuningConfig? = nil, enabled: Bool? = nil,
        mode: AutoCoProbeMode? = nil, applyAllProfiles: Bool? = nil,
        cooperative: CooperativeConfig? = nil, boostLimitMHz: Int? = nil
    ) {
        self.profileID = profileID
        self.profile = profile
        self.fan1RPM = fan1RPM
        self.fan2RPM = fan2RPM
        self.seconds = seconds
        self.cpuCurve = cpuCurve
        self.gpuCurve = gpuCurve
        self.smoothing = smoothing
        self.cpuTuning = cpuTuning
        self.enabled = enabled
        self.boostLimitMHz = boostLimitMHz
        self.mode = mode
        self.applyAllProfiles = applyAllProfiles
        self.cooperative = cooperative
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        profileID = try values.decodeIfPresent(String.self, forKey: .profileID)
        profile = try values.decodeIfPresent(ScenarioProfile.self, forKey: .profile)
        fan1RPM = try values.decodeIfPresent(Int.self, forKey: .fan1RPM)
        fan2RPM = try values.decodeIfPresent(Int.self, forKey: .fan2RPM)
        seconds = try values.decodeIfPresent(TimeInterval.self, forKey: .seconds)
        cpuCurve = try values.decodeIfPresent([FanCurvePoint].self, forKey: .cpuCurve)
        gpuCurve = try values.decodeIfPresent([FanCurvePoint].self, forKey: .gpuCurve)
        smoothing = try values.decodeIfPresent(FanSmoothingConfig.self, forKey: .smoothing)
        cpuTuning = try values.decodeIfPresent(CpuTuningConfig.self, forKey: .cpuTuning)
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled)
        boostLimitMHz = try values.decodeIfPresent(Int.self, forKey: .boostLimitMHz)
        mode = try values.decodeIfPresent(AutoCoProbeMode.self, forKey: .mode)
        applyAllProfiles = try values.decodeIfPresent(Bool.self, forKey: .applyAllProfiles)
        cooperative = try values.decodeIfPresent(CooperativeConfig.self, forKey: .cooperative)
    }
}

public struct IPCRequest: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: IPCID
    public let method: String
    public let params: IPCParameters?

    public init(id: IPCID, method: IPCMethod, params: IPCParameters? = nil) {
        self.jsonrpc = "2.0"
        self.id = id
        self.method = method.rawValue
        self.params = params
    }
}

public struct IPCError: Error, LocalizedError, Codable, Equatable, Sendable {
    public let code: Int
    public let message: String
    public let data: TelemetrySnapshot?
    public var errorDescription: String? { message }

    public init(code: Int, message: String, data: TelemetrySnapshot? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            code: try values.decode(Int.self, forKey: .code),
            message: try values.decode(String.self, forKey: .message),
            data: try values.decodeIfPresent(TelemetrySnapshot.self, forKey: .data)
        )
    }

    public static func invalidParameters(_ message: String) -> Self {
        .init(code: -32602, message: message)
    }

    public static func unavailable(_ message: String) -> Self {
        .init(code: -32000, message: message)
    }
}

public struct IPCAcknowledgement: Codable, Equatable, Sendable {
    public var status: TelemetrySnapshot
    public var profiles: [ScenarioProfile]?
    public var config: DaemonConfig?
    public var gpuProcesses: [GpuProcessUsage]? = nil
    public var cpuTuningReadback: CpuTuningReadback?
    public var subscribed: Bool?

    public init(status: TelemetrySnapshot, profiles: [ScenarioProfile]? = nil, config: DaemonConfig? = nil,
                subscribed: Bool? = nil, gpuProcesses: [GpuProcessUsage]? = nil,
                cpuTuningReadback: CpuTuningReadback? = nil) {
        self.status = status
        self.profiles = profiles
        self.config = config
        self.gpuProcesses = gpuProcesses
        self.cpuTuningReadback = cpuTuningReadback
        self.subscribed = subscribed
    }
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let id: IPCID?
    public let result: IPCAcknowledgement?
    public let error: IPCError?

    public init(id: IPCID, result: IPCAcknowledgement) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: IPCID?, error: IPCError) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }

    private enum CodingKeys: String, CodingKey { case jsonrpc, id, result, error }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(jsonrpc, forKey: .jsonrpc)
        try values.encode(id, forKey: .id)
        try values.encodeIfPresent(result, forKey: .result)
        try values.encodeIfPresent(error, forKey: .error)
    }
}

public struct IPCEvent: Codable, Equatable, Sendable {
    public let jsonrpc: String
    public let method: String
    public let params: TelemetrySnapshot

    public init(telemetry: TelemetrySnapshot) {
        jsonrpc = "2.0"
        method = "telemetry"
        params = telemetry
    }
}

public enum IPCWire {
    public static let socketPath = "/var/run/thinkbook-control.sock"
    public static let maxFrameBytes = 512 * 1024

    public static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return encoder
    }

    public static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return decoder
    }

    public static func line(_ value: some Encodable) throws -> Data {
        var frame = try encoder().encode(value)
        guard frame.count < maxFrameBytes else { throw IPCError.invalidParameters("IPC frame exceeds the size limit") }
        frame.append(0x0A)
        return frame
    }

    public static func verifyDaemonPeer(_ fd: Int32) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        guard getpeereid(fd, &uid, &gid) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard uid == 0 else { throw IPCError.unavailable("The control socket peer is not root") }
    }

    public static func readDaemonFile(at path: String) throws -> Data? {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == 0, info.st_mode & 0o022 == 0 else {
            throw IPCError.unavailable("Expected a root-owned state file writable only by root at \(path)")
        }
        let data = try file.read(upToCount: maxFrameBytes + 1) ?? Data()
        guard data.count <= maxFrameBytes else { throw IPCError.unavailable("State file exceeds the size limit at \(path)") }
        return data
    }

    public static func withSocketAddress<T>(
        path: String = socketPath, _ body: (UnsafePointer<sockaddr>, socklen_t) -> T
    ) throws -> T {
        let bytes = Array(path.utf8CString)
        var address = sockaddr_un()
        guard !path.isEmpty, !path.utf8.contains(0), bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else {
            throw IPCError.invalidParameters("Invalid Unix socket path")
        }
        address.sun_family = sa_family_t(AF_UNIX)
        let length = MemoryLayout<sockaddr_un>.offset(of: \.sun_path)! + bytes.count
        address.sun_len = UInt8(length)
        withUnsafeMutableBytes(of: &address.sun_path) { destination in
            bytes.withUnsafeBytes { destination.copyBytes(from: $0) }
        }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(length)) }
        }
    }
}

// Keep the descriptor alive until every dispatch source using it has finished
// cancelling. Closing it sooner can affect a new connection reusing its number.
public final class IPCSocketDescriptor: Sendable {
    public let fd: Int32

    public init(_ fd: Int32) { self.fd = fd }

    deinit { close(fd) }

    public func keepAlive(untilCancelled source: any DispatchSourceProtocol) {
        source.setCancelHandler { [self] in withExtendedLifetime(self) {} }
    }
}
