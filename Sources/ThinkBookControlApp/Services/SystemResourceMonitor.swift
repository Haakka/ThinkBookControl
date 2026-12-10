import Darwin
import Foundation
import IOKit
import SystemConfiguration
import ThinkBookAppCore

enum MemoryPressureLevel: String, Equatable, Sendable {
    case normal
    case warning
    case critical

    var label: String {
        switch self {
        case .normal: "normal"
        case .warning: "warning"
        case .critical: "critical"
        }
    }

    var chineseLabel: String {
        switch self {
        case .normal: "正常"
        case .warning: "偏高"
        case .critical: "严重"
        }
    }
}

struct MemoryResourceSnapshot: Equatable, Sendable {
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var availableBytes: UInt64 = 0
    var appBytes: UInt64 = 0
    var wiredBytes: UInt64 = 0
    var compressedBytes: UInt64 = 0
    var fileCacheBytes: UInt64 = 0
    var activeBytes: UInt64 = 0
    var inactiveBytes: UInt64 = 0
    var freeBytes: UInt64 = 0
    var purgeableBytes: UInt64 = 0
    var speculativeBytes: UInt64 = 0
    var pageSizeBytes: UInt64 = 4096
    var pageIns: UInt64 = 0
    var pageOuts: UInt64 = 0
    var compressions: UInt64 = 0
    var decompressions: UInt64 = 0
    var swapIns: UInt64 = 0
    var swapOuts: UInt64 = 0
    var swapUsedBytes: UInt64 = 0
    var swapTotalBytes: UInt64 = 0
    var pressure: MemoryPressureLevel = .normal

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    var appFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(appBytes) / Double(totalBytes)))
    }

    var wiredFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(wiredBytes) / Double(totalBytes)))
    }

    var compressedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(compressedBytes) / Double(totalBytes)))
    }

    var fileCacheFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(fileCacheBytes) / Double(totalBytes)))
    }

    var swapUsedFraction: Double {
        guard swapTotalBytes > 0 else { return 0 }
        return min(1, max(0, Double(swapUsedBytes) / Double(swapTotalBytes)))
    }

    var wiredCompressedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(max(0, 1 - appFraction), max(0, Double(wiredBytes + compressedBytes) / Double(totalBytes)))
    }

    var usedPercentInt: Int {
        Int((usedFraction * 100).rounded())
    }
}

struct DiskResourceSnapshot: Equatable, Sendable {
    var volumeName: String = "Macintosh HD"
    var totalBytes: UInt64 = 0
    var usedBytes: UInt64 = 0
    var availableBytes: UInt64 = 0
    var readBytesPerSec: Double = 0
    var writeBytesPerSec: Double = 0

    var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    var usedPercentInt: Int {
        Int((usedFraction * 100).rounded())
    }
}

struct NetworkResourceSnapshot: Equatable, Sendable {
    var interfaceName: String = ""
    var uploadBytesPerSec: Double = 0
    var downloadBytesPerSec: Double = 0
    var localIP: String?
    var publicIP: String?
    var countryCode: String?
    var publicIPFetching: Bool = false

    var countryFlag: String {
        SystemResourceFormatter.flagEmoji(for: countryCode)
    }
}

struct TrafficSample: Identifiable, Equatable, Sendable {
    let id: Int
    /// Upward series (Disk write or Network upload) in bytes/sec.
    let up: Double
    /// Downward series (Disk read or Network download) in bytes/sec.
    let down: Double
}

struct SystemResourceSnapshot: Equatable, Sendable {
    var memory: MemoryResourceSnapshot = .init()
    var disk: DiskResourceSnapshot = .init()
    var network: NetworkResourceSnapshot = .init()
    var diskHistory: [TrafficSample] = []
    var networkHistory: [TrafficSample] = []
    var memoryHistory: [Double] = []
    var volumes: [MountedVolumeInfo] = []
    var interfaces: [NetworkInterfaceInfo] = []
}

enum SystemResourceFormatter {
    /// Binary GiB/MiB/KiB formatting for RAM & Swap (matches Activity Monitor & Stats).
    static func memorySize(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 KB" }
        let gib = Double(bytes) / 1_073_741_824.0
        if gib >= 1.0 {
            return String(format: "%.2f GB", gib)
        }
        let mib = Double(bytes) / 1_048_576.0
        if mib >= 1.0 {
            return String(format: "%.1f MB", mib)
        }
        let kib = Double(bytes) / 1_024.0
        return String(format: "%.0f KB", kib)
    }

    /// Decimal GB/TB formatting for APFS disk capacity (matches Finder & Stats).
    static func diskSize(_ bytes: UInt64) -> String {
        if bytes == 0 { return "0 GB" }
        let tb = Double(bytes) / 1_000_000_000_000.0
        if tb >= 1.0 {
            return String(format: "%.2f TB", tb)
        }
        let gb = Double(bytes) / 1_000_000_000.0
        if gb >= 1.0 {
            return String(format: "%.1f GB", gb)
        }
        let mb = Double(bytes) / 1_000_000.0
        return String(format: "%.0f MB", mb)
    }

    /// Compact transfer rate (B/s, KB/s, MB/s, GB/s) for menu bar and popover.
    static func rate(_ bytesPerSec: Double, compactZero: Bool = false) -> String {
        let clamped = bytesPerSec.isFinite ? max(0, bytesPerSec) : 0
        if clamped < 1_000 {
            if compactZero && clamped < 50 { return "0 KB/s" }
            return String(format: "%.0f B/s", clamped)
        }
        let kb = clamped / 1_000.0
        if kb < 1_000 {
            return String(format: "%.0f KB/s", kb)
        }
        let mb = kb / 1_000.0
        if mb < 100 {
            return String(format: "%.1f MB/s", mb)
        }
        if mb < 1_000 {
            return String(format: "%.0f MB/s", mb)
        }
        let gb = mb / 1_000.0
        return String(format: "%.2f GB/s", gb)
    }

    static func flagEmoji(for countryCode: String?) -> String {
        guard let code = countryCode?.uppercased(), code.count == 2 else { return "" }
        let base: UInt32 = 127_397
        var scalars = String.UnicodeScalarView()
        for scalar in code.unicodeScalars {
            guard scalar.value >= 65 && scalar.value <= 90,
                  let flagScalar = UnicodeScalar(base + scalar.value) else {
                return ""
            }
            scalars.append(flagScalar)
        }
        return String(scalars)
    }
}

enum ResourceDetail: Sendable {
    case none, volumes, interfaces
}

@MainActor
final class SystemResourceMonitor {
    private let sampler = SystemResourceSampler()
    private var sampleTask: Task<Void, Never>?
    private var capacityRefreshPending = false

    private let onUpdate: (SystemResourceSnapshot) -> Void
    private var snapshot = SystemResourceSnapshot()
    private var timer: Timer?
    private var active = false
    private var allowPublicIPFetch = true

    private var tickCounter = 0
    private var detail: ResourceDetail = .none
    private var lastPublicIPFetchAt: Date?
    private var lastPublicIPLocalIP: String?
    private var publicIPTask: Task<Void, Never>?

    init(onUpdate: @escaping (SystemResourceSnapshot) -> Void) {
        self.onUpdate = onUpdate
    }

    func start(fetchPublicIP: Bool) {
        setFetchPublicIP(fetchPublicIP)
        guard !active else { return }
        active = true
        tickCounter = 0
        sampleOnce(includeDiskCapacity: true)
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.tick()
            }
        }
        timer?.tolerance = 0.12
    }

    func stop() {
        active = false
        sampleTask?.cancel()
        sampleTask = nil
        capacityRefreshPending = false
        snapshot.network.publicIPFetching = false
        timer?.invalidate()
        timer = nil
        if publicIPTask != nil { lastPublicIPFetchAt = nil }
        publicIPTask?.cancel()
        publicIPTask = nil
    }

    func setDetail(_ next: ResourceDetail) {
        guard detail != next else { return }
        detail = next
        if active && next != .none { sampleOnce(includeDiskCapacity: next == .volumes) }
    }

    private func setFetchPublicIP(_ enabled: Bool) {
        guard allowPublicIPFetch != enabled else { return }
        allowPublicIPFetch = enabled
        if enabled && active {
            refreshPublicIPIfNeeded(force: snapshot.network.publicIP == nil)
        } else if !enabled {
            publicIPTask?.cancel()
            publicIPTask = nil
            snapshot.network.publicIP = nil
            snapshot.network.countryCode = nil
            snapshot.network.publicIPFetching = false
            onUpdate(snapshot)
        }
    }

    func refreshPublicIPNow() {
        guard allowPublicIPFetch else { return }
        refreshPublicIPIfNeeded(force: true)
    }

    private func tick() {
        guard active else { return }
        tickCounter += 1
        // Refresh disk capacity every 10s; memory, disk I/O, and network every 1s.
        sampleOnce(includeDiskCapacity: tickCounter % 10 == 0)
    }

    private func sampleOnce(includeDiskCapacity: Bool) {
        capacityRefreshPending = capacityRefreshPending || includeDiskCapacity
        guard sampleTask == nil else { return }
        let includeCapacity = capacityRefreshPending
        capacityRefreshPending = false
        let requestedDetail = detail
        sampleTask = Task { [weak self, sampler] in
            let measured = await sampler.sample(includeDiskCapacity: includeCapacity, detail: requestedDetail)
            guard let self, !Task.isCancelled else { return }
            sampleTask = nil
            // The public-IP request can finish while the local resource reads are in progress.
            var next = measured
            next.network.publicIP = snapshot.network.publicIP
            next.network.countryCode = snapshot.network.countryCode
            next.network.publicIPFetching = snapshot.network.publicIPFetching
            if detail != .volumes { next.volumes.removeAll() }
            if detail != .interfaces { next.interfaces.removeAll() }
            snapshot = next
            onUpdate(next)
            if allowPublicIPFetch { refreshPublicIPIfNeeded(force: false) }
            if capacityRefreshPending { sampleOnce(includeDiskCapacity: true) }
        }
    }

    // MARK: - Public IP + Country Flag (Cached, Low-Frequency)

    private func refreshPublicIPIfNeeded(force: Bool) {
        let currentLocal = snapshot.network.localIP
        guard currentLocal != nil else {
            if snapshot.network.publicIP != nil {
                snapshot.network.publicIP = nil
                snapshot.network.countryCode = nil
                onUpdate(snapshot)
            }
            return
        }

        let now = Date()
        let localChanged = (currentLocal != lastPublicIPLocalIP)
        let expired = lastPublicIPFetchAt.map { now.timeIntervalSince($0) > 900 } ?? true
        guard force || localChanged || expired else { return }
        guard publicIPTask == nil else { return }

        lastPublicIPLocalIP = currentLocal
        lastPublicIPFetchAt = now
        snapshot.network.publicIPFetching = true
        onUpdate(snapshot)

        publicIPTask = Task { @MainActor [weak self] in
            let fetched = await Self.fetchPublicIPGeo()
            guard let self, !Task.isCancelled else { return }
            self.publicIPTask = nil
            self.snapshot.network.publicIPFetching = false
            if let fetched {
                self.snapshot.network.publicIP = fetched.ip
                self.snapshot.network.countryCode = fetched.countryCode
            }
            self.onUpdate(self.snapshot)
        }
    }

    private nonisolated static func fetchPublicIPGeo() async -> (ip: String, countryCode: String?)? {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 4
        cfg.timeoutIntervalForResource = 5
        cfg.waitsForConnectivity = false
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }

        let endpoints: [(url: String, ipKey: String, ccKey: String)] = [
            ("https://api.ip.sb/geoip", "ip", "country_code"),
            ("https://ipinfo.io/json", "ip", "country"),
        ]

        for endpoint in endpoints {
            guard let url = URL(string: endpoint.url) else { continue }
            var req = URLRequest(url: url)
            req.setValue("ThinkBookControl/1.0", forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: req),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ip = json[endpoint.ipKey] as? String,
                  !ip.isEmpty else {
                continue
            }
            let cc = json[endpoint.ccKey] as? String
            return (ip, cc)
        }
        return nil
    }
}

private actor SystemResourceSampler {
    private static let historyCapacity = 60
    private var snapshot = SystemResourceSnapshot()
    private var sampleSeq = 0

    private var prevDiskSample: (time: TimeInterval, read: UInt64, write: UInt64)?
    private var prevNetSample: (time: TimeInterval, iface: String, rx: UInt64, tx: UInt64)?
    private var prevInterfaceCounters: [String: (time: TimeInterval, rx: UInt64, tx: UInt64)] = [:]

    func sample(includeDiskCapacity: Bool, detail: ResourceDetail) -> SystemResourceSnapshot {
        let now = ProcessInfo.processInfo.systemUptime
        snapshot.memory = Self.readMemory()

        if includeDiskCapacity || snapshot.disk.totalBytes == 0 {
            let cap = Self.readRootVolumeCapacity()
            snapshot.disk.volumeName = cap.name
            snapshot.disk.totalBytes = cap.total
            snapshot.disk.availableBytes = cap.available
            snapshot.disk.usedBytes = cap.total >= cap.available ? (cap.total - cap.available) : 0
        }

        if let totals = Self.readDiskIOBytes() {
            if let prev = prevDiskSample, now > prev.time, (now - prev.time) < 15 {
                let dt = now - prev.time
                let dRead = totals.read >= prev.read ? (totals.read - prev.read) : 0
                let dWrite = totals.write >= prev.write ? (totals.write - prev.write) : 0
                snapshot.disk.readBytesPerSec = Double(dRead) / dt
                snapshot.disk.writeBytesPerSec = Double(dWrite) / dt
            }
            prevDiskSample = (now, totals.read, totals.write)
        }

        let net = Self.readNetworkCounters()
        snapshot.network.interfaceName = net.interfaceName
        snapshot.network.localIP = net.localIP
        if let prev = prevNetSample, prev.iface == net.interfaceName, now > prev.time, (now - prev.time) < 15 {
            let dt = now - prev.time
            let dRx = net.rx >= prev.rx ? (net.rx - prev.rx) : 0
            let dTx = net.tx >= prev.tx ? (net.tx - prev.tx) : 0
            snapshot.network.downloadBytesPerSec = Double(dRx) / dt
            snapshot.network.uploadBytesPerSec = Double(dTx) / dt
        } else {
            snapshot.network.downloadBytesPerSec = 0
            snapshot.network.uploadBytesPerSec = 0
        }
        prevNetSample = (now, net.interfaceName, net.rx, net.tx)

        sampleSeq &+= 1
        appendHistory(
            &snapshot.diskHistory,
            sample: TrafficSample(id: sampleSeq, up: snapshot.disk.writeBytesPerSec, down: snapshot.disk.readBytesPerSec)
        )
        appendHistory(
            &snapshot.networkHistory,
            sample: TrafficSample(id: sampleSeq, up: snapshot.network.uploadBytesPerSec, down: snapshot.network.downloadBytesPerSec)
        )
        snapshot.memoryHistory.append(snapshot.memory.usedFraction * 100.0)
        if snapshot.memoryHistory.count > Self.historyCapacity {
            snapshot.memoryHistory.removeFirst(snapshot.memoryHistory.count - Self.historyCapacity)
        }

        if detail == .volumes {
            if includeDiskCapacity || snapshot.volumes.isEmpty {
                snapshot.volumes = VolumeAndInterfaceReader.readMountedVolumes()
            }
        } else {
            snapshot.volumes.removeAll()
        }
        if detail == .interfaces {
            let nicResult = VolumeAndInterfaceReader.readActiveInterfaces(
                previous: prevInterfaceCounters,
                now: now
            )
            snapshot.interfaces = nicResult.interfaces
            prevInterfaceCounters = nicResult.nextCounters
        } else {
            prevInterfaceCounters.removeAll()
            snapshot.interfaces.removeAll()
        }

        return snapshot
    }

    private func appendHistory(_ array: inout [TrafficSample], sample: TrafficSample) {
        array.append(sample)
        if array.count > Self.historyCapacity {
            array.removeFirst(array.count - Self.historyCapacity)
        }
    }

    // MARK: - Memory (Mach VM + sysctl)

    private static func readMemory() -> MemoryResourceSnapshot {
        var result = MemoryResourceSnapshot()
        let total = ProcessInfo.processInfo.physicalMemory
        result.totalBytes = total

        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        var vmStats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let kr = withUnsafeMutablePointer(to: &vmStats) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(host, HOST_VM_INFO64, intPtr, &count)
            }
        }
        if kr == KERN_SUCCESS {
            let pageSize = UInt64(vm_kernel_page_size)
            let internalPages = UInt64(vmStats.internal_page_count)
            let purgeablePages = UInt64(vmStats.purgeable_count)
            let appPages = internalPages >= purgeablePages ? (internalPages - purgeablePages) : 0
            let wired = UInt64(vmStats.wire_count) * pageSize
            let compressed = UInt64(vmStats.compressor_page_count) * pageSize
            let app = appPages * pageSize
            let used = min(total, app + wired + compressed)

            result.pageSizeBytes = pageSize
            result.appBytes = app
            result.wiredBytes = wired
            result.compressedBytes = compressed
            result.fileCacheBytes = UInt64(vmStats.external_page_count) * pageSize
            result.activeBytes = UInt64(vmStats.active_count) * pageSize
            result.inactiveBytes = UInt64(vmStats.inactive_count) * pageSize
            result.freeBytes = UInt64(vmStats.free_count) * pageSize
            result.purgeableBytes = purgeablePages * pageSize
            result.speculativeBytes = UInt64(vmStats.speculative_count) * pageSize
            result.pageIns = vmStats.pageins
            result.pageOuts = vmStats.pageouts
            result.compressions = vmStats.compressions
            result.decompressions = vmStats.decompressions
            result.swapIns = vmStats.swapins
            result.swapOuts = vmStats.swapouts
            result.usedBytes = used
            result.availableBytes = total >= used ? (total - used) : 0
        }

        var swap = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &swapSize, nil, 0) == 0 {
            result.swapUsedBytes = swap.xsu_used
            result.swapTotalBytes = swap.xsu_total
        }

        var pressureRaw: Int32 = 1
        var pressureSize = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &pressureRaw, &pressureSize, nil, 0) == 0 {
            switch pressureRaw {
            case 4: result.pressure = .critical
            case 2: result.pressure = .warning
            default: result.pressure = .normal
            }
        }
        return result
    }

    // MARK: - Disk (APFS Volume Capacity + IOBlockStorageDriver)

    private static func readRootVolumeCapacity() -> (name: String, total: UInt64, available: UInt64) {
        let rootURL = URL(fileURLWithPath: "/")
        let keys: Set<URLResourceKey> = [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
        ]
        if let vals = try? rootURL.resourceValues(forKeys: keys) {
            let name = vals.volumeName ?? FileManager.default.displayName(atPath: "/")
            let total = UInt64(max(0, vals.volumeTotalCapacity ?? 0))
            let availImportant = vals.volumeAvailableCapacityForImportantUsage.map { UInt64(max(0, $0)) }
            let availStandard = vals.volumeAvailableCapacity.map { UInt64(max(0, $0)) }
            let available = availImportant ?? availStandard ?? 0
            return (name, total, min(total, available))
        }
        return (FileManager.default.displayName(atPath: "/"), 0, 0)
    }

    private static func readDiskIOBytes() -> (read: UInt64, write: UInt64)? {
        var iterator: io_iterator_t = 0
        let kr = IOServiceGetMatchingServices(
            kIOMainPortDefault,
            IOServiceMatching("IOBlockStorageDriver"),
            &iterator
        )
        guard kr == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0
        var found = false

        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            defer {
                IOObjectRelease(entry)
                entry = IOIteratorNext(iterator)
            }
            guard let statsRef = IORegistryEntryCreateCFProperty(
                entry,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue() as? [String: Any] else {
                continue
            }
            if let r = (statsRef["Bytes (Read)"] as? NSNumber)?.uint64Value {
                totalRead &+= r
                found = true
            }
            if let w = (statsRef["Bytes (Write)"] as? NSNumber)?.uint64Value {
                totalWrite &+= w
                found = true
            }
        }
        return found ? (totalRead, totalWrite) : nil
    }

    // MARK: - Network (SCDynamicStore PrimaryInterface + getifaddrs)

    private static func readPrimaryInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "ThinkBookControlNet" as CFString, nil, nil),
              let dict = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
              let iface = dict["PrimaryInterface"] as? String,
              !iface.isEmpty else {
            return nil
        }
        return iface
    }

    private static func readNetworkCounters() -> (interfaceName: String, localIP: String?, rx: UInt64, tx: UInt64) {
        let primary = readPrimaryInterfaceName()
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return (primary ?? "", nil, 0, 0)
        }
        defer { freeifaddrs(ifaddrPtr) }

        var ipv4ByIface: [String: String] = [:]
        var bytesByIface: [String: (rx: UInt64, tx: UInt64)] = [:]
        var activeEnIfaces: [String] = []

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let addr = cursor {
            defer { cursor = addr.pointee.ifa_next }
            let flags = Int32(addr.pointee.ifa_flags)
            guard (flags & IFF_UP) != 0, (flags & IFF_RUNNING) != 0, (flags & IFF_LOOPBACK) == 0 else { continue }
            guard let nameC = addr.pointee.ifa_name, let sa = addr.pointee.ifa_addr else { continue }
            let name = String(cString: nameC)
            let family = Int32(sa.pointee.sa_family)

            if family == AF_INET {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("169.254.") {
                        ipv4ByIface[name] = ip
                    }
                }
            } else if family == AF_LINK, let dataPtr = addr.pointee.ifa_data {
                let ifData = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                let rx = UInt64(ifData.ifi_ibytes)
                let tx = UInt64(ifData.ifi_obytes)
                bytesByIface[name] = (rx, tx)
                if name.hasPrefix("en") && !activeEnIfaces.contains(name) {
                    activeEnIfaces.append(name)
                }
            }
        }

        if let primary, let counters = bytesByIface[primary] {
            return (primary, ipv4ByIface[primary], counters.rx, counters.tx)
        }

        // Fallback: prefer first active en* interface that has a valid IPv4 address.
        if let bestEn = activeEnIfaces.first(where: { ipv4ByIface[$0] != nil }) ?? activeEnIfaces.first,
           let counters = bytesByIface[bestEn] {
            return (bestEn, ipv4ByIface[bestEn], counters.rx, counters.tx)
        }

        return (primary ?? "", primary.flatMap { ipv4ByIface[$0] }, 0, 0)
    }
}
