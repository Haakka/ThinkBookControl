import Darwin
import Foundation

public struct CoreLoadSample: Identifiable, Equatable, Sendable {
    public let id: Int
    public let userPct: Double
    public let systemPct: Double
    public var totalPct: Double { min(100, max(0, userPct + systemPct)) }

    public init(id: Int, userPct: Double, systemPct: Double) {
        self.id = id
        self.userPct = userPct
        self.systemPct = systemPct
    }
}

public struct CpuLoadSnapshot: Equatable, Sendable {
    public var totalPct: Double = 0
    public var userPct: Double = 0
    public var systemPct: Double = 0
    public var idlePct: Double = 100
    public var cores: [CoreLoadSample] = []
    public var loadAverage1m: Double = 0
    public var loadAverage5m: Double = 0
    public var loadAverage15m: Double = 0
    public var processCount: Int = 0
    public var threadCount: Int = 0
    public var uptimeSeconds: TimeInterval = 0
    public var history: [Double] = []

    public init() {}
}

public final class PerCoreCpuMonitor {
    private typealias Ticks = (user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)

    private var previous: [Ticks] = []
    private var history: [Double] = []

    public init() {}

    public func sample() -> CpuLoadSnapshot {
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }

        var snapshot = CpuLoadSnapshot()
        if let current = Self.readTicks(host: host) {
            let load = Self.computeCoreSamples(previous: previous, current: current)
            snapshot.totalPct = load.totalPct
            snapshot.userPct = load.userPct
            snapshot.systemPct = load.systemPct
            snapshot.idlePct = load.idlePct
            snapshot.cores = load.cores
            if !previous.isEmpty {
                history.append(load.totalPct)
                if history.count > 60 { history.removeFirst() }
            }
            previous = current
        }
        snapshot.history = history

        var averages = [Double](repeating: 0, count: 3)
        getloadavg(&averages, 3)
        snapshot.loadAverage1m = averages[0]
        snapshot.loadAverage5m = averages[1]
        snapshot.loadAverage15m = averages[2]
        snapshot.uptimeSeconds = ProcessInfo.processInfo.systemUptime
        let pids = ProcessScanner.runningPIDs()
        snapshot.processCount = pids.count
        snapshot.threadCount = Self.threadCount(host: host, pids: pids)
        return snapshot
    }

    public func reset() {
        previous.removeAll()
        history.removeAll()
    }

    public static func computeCoreSamples(
        previous: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)],
        current: [(user: UInt32, system: UInt32, idle: UInt32, nice: UInt32)]
    ) -> (totalPct: Double, userPct: Double, systemPct: Double, idlePct: Double, cores: [CoreLoadSample]) {
        var totalUser: UInt64 = 0
        var totalSystem: UInt64 = 0
        var totalIdle: UInt64 = 0

        let cores = current.enumerated().map { id, ticks in
            guard previous.indices.contains(id) else { return CoreLoadSample(id: id, userPct: 0, systemPct: 0) }
            let baseline = previous[id]
            let user = UInt64(ticks.user &- baseline.user) + UInt64(ticks.nice &- baseline.nice)
            let system = UInt64(ticks.system &- baseline.system)
            let idle = UInt64(ticks.idle &- baseline.idle)
            let total = user + system + idle
            totalUser += user
            totalSystem += system
            totalIdle += idle
            return CoreLoadSample(id: id, userPct: percent(user, of: total), systemPct: percent(system, of: total))
        }

        let busy = totalUser + totalSystem
        let total = busy + totalIdle
        return (
            percent(busy, of: total),
            percent(totalUser, of: total),
            percent(totalSystem, of: total),
            total == 0 ? 100 : percent(totalIdle, of: total),
            cores
        )
    }

    private static func percent(_ ticks: UInt64, of total: UInt64) -> Double {
        guard total > 0 else { return 0 }
        return min(100, Double(ticks) / Double(total) * 100)
    }

    private static func readTicks(host: host_t) -> [Ticks]? {
        var cpuCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var numCpuInfo: mach_msg_type_number_t = 0
        let result = host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &cpuInfo, &numCpuInfo)
        guard let cpuInfo else { return nil }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: cpuInfo)),
                          vm_size_t(numCpuInfo) * vm_size_t(MemoryLayout<integer_t>.stride))
        }

        let states = Int(CPU_STATE_MAX)
        guard result == KERN_SUCCESS, cpuCount > 0, Int(cpuCount) * states <= Int(numCpuInfo) else { return nil }
        return (0..<Int(cpuCount)).map { core in
            let index = core * states
            return (
                UInt32(bitPattern: cpuInfo[index + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: cpuInfo[index + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: cpuInfo[index + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: cpuInfo[index + Int(CPU_STATE_NICE)])
            )
        }
    }

    private static func threadCount(host: host_t, pids: [Int32]) -> Int {
        var processorSet: processor_set_name_t = 0
        if processor_set_default(host, &processorSet) == KERN_SUCCESS {
            defer { mach_port_deallocate(mach_task_self_, processorSet) }
            var info = processor_set_load_info()
            let capacity = MemoryLayout<processor_set_load_info>.size / MemoryLayout<integer_t>.stride
            var count = mach_msg_type_number_t(capacity)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                    processor_set_statistics(processorSet, PROCESSOR_SET_LOAD_INFO, $0, &count)
                }
            }
            if result == KERN_SUCCESS, info.thread_count > 0 { return Int(info.thread_count) }
        }

        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        return pids.reduce(into: 0) { count, pid in
            var task = proc_taskinfo()
            if proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, size) == size {
                count += Int(max(0, task.pti_threadnum))
            }
        }
    }
}
