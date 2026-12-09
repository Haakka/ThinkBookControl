import Darwin
import Foundation
import ThinkBookShared

public struct ProcessEntry: Identifiable, Equatable, Sendable {
    public var id: Int32 { pid }
    public var pid: Int32
    public var ppid: Int32
    public var uid: UInt32
    public var userName: String
    public var name: String
    public var executablePath: String
    public var cpuPct: Double
    public var memoryBytes: UInt64
    public var diskReadBytesPerSec: Double
    public var diskWriteBytesPerSec: Double
    public var gpuUtilPct: Int
    public var gpuMemUtilPct: Int
    public var gpuEncUtilPct: Int
    public var gpuDecUtilPct: Int
    public var startTime: Date?
    public var architecture: String
    public var isCurrentUserOwned: Bool
    public var childCount: Int

    public var maxGpuUtilPct: Int { max(gpuUtilPct, max(gpuMemUtilPct, max(gpuEncUtilPct, gpuDecUtilPct))) }

    public init(
        pid: Int32, ppid: Int32 = 0, uid: UInt32 = 0, userName: String = "", name: String = "",
        executablePath: String = "", cpuPct: Double = 0, memoryBytes: UInt64 = 0,
        diskReadBytesPerSec: Double = 0, diskWriteBytesPerSec: Double = 0,
        gpuUtilPct: Int = 0, gpuMemUtilPct: Int = 0, gpuEncUtilPct: Int = 0, gpuDecUtilPct: Int = 0,
        startTime: Date? = nil, architecture: String = "Unknown", isCurrentUserOwned: Bool = false, childCount: Int = 0
    ) {
        self.pid = pid
        self.ppid = ppid
        self.uid = uid
        self.userName = userName
        self.name = name
        self.executablePath = executablePath
        self.cpuPct = cpuPct
        self.memoryBytes = memoryBytes
        self.diskReadBytesPerSec = diskReadBytesPerSec
        self.diskWriteBytesPerSec = diskWriteBytesPerSec
        self.gpuUtilPct = gpuUtilPct
        self.gpuMemUtilPct = gpuMemUtilPct
        self.gpuEncUtilPct = gpuEncUtilPct
        self.gpuDecUtilPct = gpuDecUtilPct
        self.startTime = startTime
        self.architecture = architecture
        self.isCurrentUserOwned = isCurrentUserOwned
        self.childCount = childCount
    }
}

public struct ProcessTreeNode: Identifiable, Equatable, Sendable {
    public var id: Int32 { entry.pid }
    public let entry: ProcessEntry
    public let depth: Int
    public let hasChildren: Bool
}

public enum ProcessTerminationError: Error, LocalizedError, Equatable, Sendable {
    case notOwnedByCurrentUser
    case protectedProcess
    case failed(Int32)

    public var errorDescription: String? {
        switch self {
        case .notOwnedByCurrentUser: "The process is owned by a different user."
        case .protectedProcess: "This process is protected from termination."
        case .failed(let code): "Process termination failed (errno \(code))."
        }
    }
}

public final class ProcessScanner {
    private struct Counters {
        let usage: rusage_info_v4
        let time: UInt64
    }

    private static let secondsPerMachTick: Double = {
        var timebase = mach_timebase_info_data_t()
        guard mach_timebase_info(&timebase) == KERN_SUCCESS, timebase.denom > 0 else { return 0 }
        return Double(timebase.numer) / Double(timebase.denom) / 1_000_000_000
    }()

    private var previous: [Int32: Counters] = [:]

    public init() {}

    public func scan(gpuProcesses: [GpuProcessUsage] = []) -> [ProcessEntry] {
        let currentUID = getuid()
        var next: [Int32: Counters] = [:]
        var userNames: [UInt32: String] = [:]
        var children: [Int32: Int] = [:]
        var entries: [ProcessEntry] = []

        for pid in Self.runningPIDs() {
            guard let info = Self.processInfo(pid: pid) else { continue }
            let ppid = Int32(bitPattern: info.pbi_ppid)
            let uid = info.pbi_uid
            let userName = userNames[uid] ?? Self.userName(uid: uid)
            userNames[uid] = userName
            let path = Self.executablePath(pid: pid)
            let name = withUnsafeBytes(of: info.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let command = withUnsafeBytes(of: info.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let startTime = info.pbi_start_tvsec > 0
                ? Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
                : nil

            var entry = ProcessEntry(
                pid: pid, ppid: ppid, uid: uid, userName: userName,
                name: name.isEmpty ? command : name, executablePath: path, startTime: startTime,
                architecture: Self.architecture(pid: pid), isCurrentUserOwned: uid == currentUID
            )
            if let current = Self.readCounters(pid: pid) {
                entry.memoryBytes = current.usage.ri_phys_footprint
                next[pid] = current
                if let baseline = previous[pid] { Self.updateRates(&entry, previous: baseline, current: current) }
            }
            if ppid != pid { children[ppid, default: 0] += 1 }
            entries.append(entry)
        }

        previous = next
        for index in entries.indices { entries[index].childCount = children[entries[index].pid, default: 0] }
        return Self.mergeGpuUsage(into: entries, gpuProcesses: gpuProcesses)
    }

    public func reset() {
        previous.removeAll()
    }

    /// Measures one short CPU interval synchronously and ranks by the larger of CPU and GPU utilization, then memory.
    public static func captureTopSnapshot(limit: Int = 5, gpuProcesses: [GpuProcessUsage] = []) -> [ProcessEntry] {
        guard limit > 0 else { return [] }
        let scanner = ProcessScanner()
        for pid in runningPIDs() { scanner.previous[pid] = readCounters(pid: pid) }
        if !scanner.previous.isEmpty { Thread.sleep(forTimeInterval: 0.1) }
        let ranked = scanner.scan(gpuProcesses: gpuProcesses).sorted { lhs, rhs in
            let lhsUtilization = max(lhs.cpuPct, Double(lhs.maxGpuUtilPct))
            let rhsUtilization = max(rhs.cpuPct, Double(rhs.maxGpuUtilPct))
            if lhsUtilization != rhsUtilization { return lhsUtilization > rhsUtilization }
            if lhs.memoryBytes != rhs.memoryBytes { return lhs.memoryBytes > rhs.memoryBytes }
            return lhs.pid < rhs.pid
        }
        return Array(ranked.prefix(limit))
    }

    public static func mergeGpuUsage(into entries: [ProcessEntry], gpuProcesses: [GpuProcessUsage]) -> [ProcessEntry] {
        let usageByPID = Dictionary(gpuProcesses.map { ($0.pid, $0) }, uniquingKeysWith: { lhs, rhs in
            GpuProcessUsage(
                pid: lhs.pid, gpuUtilPct: max(lhs.gpuUtilPct, rhs.gpuUtilPct),
                memUtilPct: max(lhs.memUtilPct, rhs.memUtilPct), encUtilPct: max(lhs.encUtilPct, rhs.encUtilPct),
                decUtilPct: max(lhs.decUtilPct, rhs.decUtilPct)
            )
        })
        return entries.map { entry in
            guard let usage = usageByPID[entry.pid] else { return entry }
            var updated = entry
            updated.gpuUtilPct = usage.gpuUtilPct
            updated.gpuMemUtilPct = usage.memUtilPct
            updated.gpuEncUtilPct = usage.encUtilPct
            updated.gpuDecUtilPct = usage.decUtilPct
            return updated
        }
    }

    public static func buildTree(from entries: [ProcessEntry], collapsedPIDs: Set<Int32> = []) -> [ProcessTreeNode] {
        var seen: Set<Int32> = []
        let uniqueEntries = entries.filter { seen.insert($0.pid).inserted }
        var parentByPID: [Int32: Int32] = [:]
        for entry in uniqueEntries where entry.ppid > 0 && entry.ppid != entry.pid && seen.contains(entry.ppid) {
            parentByPID[entry.pid] = entry.ppid
        }

        // Cut one parent link per cycle before traversing, so collapsed nodes keep their descendants hidden.
        var resolved: Set<Int32> = []
        for entry in uniqueEntries where !resolved.contains(entry.pid) {
            var path: Set<Int32> = []
            var cursor: Int32? = entry.pid
            while let pid = cursor, !resolved.contains(pid) {
                guard path.insert(pid).inserted else {
                    parentByPID.removeValue(forKey: pid)
                    break
                }
                cursor = parentByPID[pid]
            }
            resolved.formUnion(path)
        }

        var roots: [ProcessEntry] = []
        var children: [Int32: [ProcessEntry]] = [:]
        for entry in uniqueEntries {
            if let parent = parentByPID[entry.pid] {
                children[parent, default: []].append(entry)
            } else {
                roots.append(entry)
            }
        }

        var tree: [ProcessTreeNode] = []
        var pending = roots.reversed().map { (entry: $0, depth: 0) }
        while let node = pending.popLast() {
            let descendants = children[node.entry.pid, default: []]
            tree.append(ProcessTreeNode(entry: node.entry, depth: node.depth, hasChildren: !descendants.isEmpty))
            if !collapsedPIDs.contains(node.entry.pid) {
                pending.append(contentsOf: descendants.reversed().map { (entry: $0, depth: node.depth + 1) })
            }
        }
        return tree
    }

    public static func terminate(pid: Int32, force: Bool, ownerUID: UInt32? = nil) throws {
        guard pid > 1, pid != getpid() else { throw ProcessTerminationError.protectedProcess }
        let currentUID = getuid()
        // The test hook can simulate a mismatch. Authorization still requires the live owner.
        if let ownerUID, ownerUID != currentUID { throw ProcessTerminationError.notOwnedByCurrentUser }
        guard let info = processInfo(pid: pid) else {
            let code = errno
            throw ProcessTerminationError.failed(code == 0 ? ESRCH : code)
        }
        guard info.pbi_uid == currentUID else { throw ProcessTerminationError.notOwnedByCurrentUser }
        guard Darwin.kill(pid, force ? SIGKILL : SIGTERM) == 0 else {
            throw ProcessTerminationError.failed(errno)
        }
    }

    static func runningPIDs() -> [Int32] {
        let estimate = Int(proc_listallpids(nil, 0))
        guard estimate > 0 else { return [] }
        let pidSize = MemoryLayout<Int32>.stride
        var capacity = estimate + 64
        while capacity <= Int(Int32.max) / pidSize {
            var pids = [Int32](repeating: 0, count: capacity)
            let count = pids.withUnsafeMutableBytes { Int(proc_listallpids($0.baseAddress, Int32($0.count))) }
            guard count > 0 else { return [] }
            if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
            capacity *= 2
        }
        return []
    }

    private static func processInfo(pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    private static func executablePath(pid: Int32) -> String {
        // PROC_PIDPATHINFO_MAXSIZE is defined as 4 * MAXPATHLEN in the SDK.
        var bytes = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 else { return "" }
        return String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    private static func userName(uid: UInt32) -> String {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: max(4096, sysconf(_SC_GETPW_R_SIZE_MAX)))
        return buffer.withUnsafeMutableBufferPointer { buffer in
            guard getpwuid_r(uid, &record, buffer.baseAddress, buffer.count, &result) == 0,
                  result != nil, let name = record.pw_name else { return String(uid) }
            return String(cString: name)
        }
    }

    private static func architecture(pid: Int32) -> String {
        var info = proc_archinfo()
        let size = Int32(MemoryLayout<proc_archinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDARCHINFO, 0, &info, size) == size else { return "Unknown" }
        switch info.p_cputype {
        case CPU_TYPE_ARM64: return "arm64"
        case CPU_TYPE_ARM64_32: return "arm64_32"
        case CPU_TYPE_ARM: return "arm"
        case CPU_TYPE_X86_64: return "x86_64"
        case CPU_TYPE_X86: return "i386"
        default: return "Unknown"
        }
    }

    private static func readCounters(pid: Int32) -> Counters? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0 else { return nil }
        return Counters(usage: usage, time: mach_absolute_time())
    }

    private static func updateRates(_ entry: inout ProcessEntry, previous: Counters, current: Counters) {
        let old = previous.usage
        let new = current.usage
        guard new.ri_proc_start_abstime == old.ri_proc_start_abstime, current.time > previous.time else { return }
        let interval = Double(current.time - previous.time) * secondsPerMachTick
        guard interval > 0 else { return }

        func delta(_ current: UInt64, _ previous: UInt64) -> Double {
            current >= previous ? Double(current - previous) : 0
        }
        let cpuTicks = delta(new.ri_user_time, old.ri_user_time) + delta(new.ri_system_time, old.ri_system_time)
        entry.cpuPct = cpuTicks * secondsPerMachTick / interval * 100
        entry.diskReadBytesPerSec = delta(new.ri_diskio_bytesread, old.ri_diskio_bytesread) / interval
        entry.diskWriteBytesPerSec = delta(new.ri_diskio_byteswritten, old.ri_diskio_byteswritten) / interval
    }
}
