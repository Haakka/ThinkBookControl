import Darwin
import Foundation
import SystemConfiguration

public struct MountedVolumeInfo: Identifiable, Equatable, Sendable {
    public var id: String { mountPath }
    public let mountPath: String
    public let name: String
    public let totalBytes: UInt64
    public let usedBytes: UInt64
    public let availableBytes: UInt64
    public let isInternal: Bool
    public let isRoot: Bool
    public let fileSystemType: String
}

public struct NetworkInterfaceInfo: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public let name: String
    public let displayName: String
    public let ipv4: String?
    public let isPrimary: Bool
    public let isUp: Bool
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double
    public let rxBytes: UInt64
    public let txBytes: UInt64
}

public enum VolumeAndInterfaceReader {
    private typealias Counter = (time: TimeInterval, rx: UInt64, tx: UInt64)

    public static func readMountedVolumes() -> [MountedVolumeInfo] {
        var mounts: UnsafeMutablePointer<statfs>?
        let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
        guard let mounts else { return [] }
        defer { free(mounts) }
        guard count > 0 else { return [] }

        let resourceKeys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsInternalKey]
        let pseudoFileSystems: Set<String> = ["autofs", "devfs", "fdesc", "fdescfs", "kernfs", "procfs"]
        var seen: Set<String> = []
        var volumes: [MountedVolumeInfo] = []
        for mount in UnsafeBufferPointer(start: mounts, count: Int(count)) {
            let path = withUnsafeBytes(of: mount.f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let type = withUnsafeBytes(of: mount.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            let isRoot = path == "/"
            if !isRoot {
                let hiddenFlags = UInt32(MNT_DONTBROWSE | MNT_SNAPSHOT)
                guard mount.f_flags & hiddenFlags == 0, !pseudoFileSystems.contains(type),
                      path != "/dev", !path.hasPrefix("/dev/"), !path.hasPrefix("/System/Volumes/"),
                      !path.hasPrefix("/Volumes/.timemachine"),
                      !path.hasPrefix("/Volumes/com.apple.TimeMachine.localsnapshots") else { continue }
            }
            guard seen.insert(path).inserted else { continue }

            let blockSize = UInt64(mount.f_bsize)
            let (total, overflow) = mount.f_blocks.multipliedReportingOverflow(by: blockSize)
            guard !overflow else { continue }
            let freeBlocks = min(mount.f_blocks, mount.f_bfree)
            let availableBlocks = min(freeBlocks, mount.f_bavail)
            let url = URL(fileURLWithPath: path, isDirectory: true)
            let metadata = try? url.resourceValues(forKeys: resourceKeys)
            volumes.append(MountedVolumeInfo(
                mountPath: path, name: metadata?.volumeName ?? (isRoot ? path : url.lastPathComponent),
                totalBytes: total, usedBytes: (mount.f_blocks - freeBlocks) * blockSize,
                availableBytes: availableBlocks * blockSize, isInternal: metadata?.volumeIsInternal ?? isRoot,
                isRoot: isRoot, fileSystemType: type
            ))
        }
        return volumes.sorted { lhs, rhs in
            if lhs.isRoot != rhs.isRoot { return lhs.isRoot }
            return lhs.mountPath < rhs.mountPath
        }
    }

    public static func readActiveInterfaces(
        previous: [String: (time: TimeInterval, rx: UInt64, tx: UInt64)] = [:],
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) -> (interfaces: [NetworkInterfaceInfo], nextCounters: [String: (time: TimeInterval, rx: UInt64, tx: UInt64)]) {
        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let addresses else { return ([], [:]) }
        defer { freeifaddrs(addresses) }

        var ipv4: [String: String] = [:]
        var nextCounters: [String: Counter] = [:]
        var cursor: UnsafeMutablePointer<ifaddrs>? = addresses
        while let address = cursor {
            let interface = address.pointee
            cursor = interface.ifa_next
            let activeFlags = UInt32(IFF_UP | IFF_RUNNING)
            guard interface.ifa_flags & activeFlags == activeFlags,
                  interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let namePointer = interface.ifa_name, let socketAddress = interface.ifa_addr else { continue }
            let name = String(cString: namePointer)
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_LINK:
                let counters = readInterfaceBytes(name: name, fallback: interface.ifa_data)
                nextCounters[name] = (now, counters.rx, counters.tx)
            case AF_INET:
                var host = [UInt8](repeating: 0, count: Int(NI_MAXHOST))
                if ipv4[name] == nil,
                   getnameinfo(socketAddress, socklen_t(socketAddress.pointee.sa_len), &host, socklen_t(host.count),
                               nil, 0, NI_NUMERICHOST) == 0 {
                    ipv4[name] = String(decoding: host.prefix { $0 != 0 }, as: UTF8.self)
                }
            default: break
            }
        }

        let primary = primaryInterfaceName()
        let displayNames = interfaceDisplayNames()
        let interfaces = nextCounters.map { name, current in
            let rates = interfaceRates(previous: previous[name], current: current)
            return NetworkInterfaceInfo(
                name: name, displayName: displayNames[name] ?? name, ipv4: ipv4[name], isPrimary: name == primary,
                isUp: true, downloadBytesPerSec: rates.download, uploadBytesPerSec: rates.upload,
                rxBytes: current.rx, txBytes: current.tx
            )
        }.sorted { lhs, rhs in
            if lhs.isPrimary != rhs.isPrimary { return lhs.isPrimary }
            return lhs.name < rhs.name
        }
        return (interfaces, nextCounters)
    }

    static func interfaceRates(
        previous: (time: TimeInterval, rx: UInt64, tx: UInt64)?, current: (time: TimeInterval, rx: UInt64, tx: UInt64)
    ) -> (download: Double, upload: Double) {
        guard let previous else { return (0, 0) }
        let elapsed = current.time - previous.time
        guard elapsed.isFinite, elapsed > 0 else { return (0, 0) }
        let download = current.rx >= previous.rx ? Double(current.rx - previous.rx) / elapsed : 0
        let upload = current.tx >= previous.tx ? Double(current.tx - previous.tx) / elapsed : 0
        return (download.isFinite ? download : 0, upload.isFinite ? upload : 0)
    }

    private static func readInterfaceBytes(name: String, fallback: UnsafeMutableRawPointer?) -> (rx: UInt64, tx: UInt64) {
        let index = if_nametoindex(name)
        if index > 0 {
            var mib = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, Int32(bitPattern: index), IFDATA_GENERAL]
            var data = ifmibdata()
            var size = MemoryLayout<ifmibdata>.size
            if sysctl(&mib, UInt32(mib.count), &data, &size, nil, 0) == 0, size == MemoryLayout<ifmibdata>.size {
                return (data.ifmd_data.ifi_ibytes, data.ifmd_data.ifi_obytes)
            }
        }
        guard let data = fallback?.assumingMemoryBound(to: if_data.self).pointee else { return (0, 0) }
        return (UInt64(data.ifi_ibytes), UInt64(data.ifi_obytes))
    }

    private static func primaryInterfaceName() -> String? {
        guard let store = SCDynamicStoreCreate(nil, "ThinkBookControl" as CFString, nil, nil) else { return nil }
        for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
            if let state = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
               let name = state[kSCDynamicStorePropNetPrimaryInterface as String] as? String { return name }
        }
        return nil
    }

    private static func interfaceDisplayNames() -> [String: String] {
        var names: [String: String] = [:]
        for interface in SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [] {
            if let name = SCNetworkInterfaceGetBSDName(interface),
               let displayName = SCNetworkInterfaceGetLocalizedDisplayName(interface) {
                names[name as String] = displayName as String
            }
        }
        return names
    }
}
