import Testing
@testable import ThinkBookAppCore

@Suite struct VolumeAndInterfaceReaderTests {
    @Test func readsMountedVolumesWithRootFirst() throws {
        let volumes = VolumeAndInterfaceReader.readMountedVolumes()
        let root = try #require(volumes.first)
        #expect(root.id == "/")
        #expect(root.isRoot)
        #expect(root.totalBytes > 0)
        #expect(!root.fileSystemType.isEmpty)
        #expect(volumes.filter(\.isRoot).count == 1)
        #expect(Set(volumes.map(\.id)).count == volumes.count)
        #expect(volumes.allSatisfy { volume in
            !volume.name.isEmpty && volume.usedBytes <= volume.totalBytes
                && volume.availableBytes <= volume.totalBytes - volume.usedBytes
        })
        #expect(volumes.allSatisfy { volume in
            volume.mountPath != "/dev" && !volume.mountPath.hasPrefix("/Volumes/.timemachine")
                && !["devfs", "autofs"].contains(volume.fileSystemType)
        })
    }

    @Test func liveInterfacesExposeCountersForTheNextReading() {
        let baseline = VolumeAndInterfaceReader.readActiveInterfaces(now: 10)
        let next = VolumeAndInterfaceReader.readActiveInterfaces(previous: baseline.nextCounters, now: 12)
        #expect(Set(baseline.interfaces.map(\.id)) == Set(baseline.nextCounters.keys))
        #expect(Set(next.interfaces.map(\.id)) == Set(next.nextCounters.keys))
        #expect(next.interfaces.filter(\.isPrimary).count <= 1)
        #expect(baseline.interfaces.allSatisfy { $0.downloadBytesPerSec == 0 && $0.uploadBytesPerSec == 0 })

        for interface in next.interfaces {
            #expect(interface.isUp)
            #expect(interface.name != "lo0")
            #expect(!interface.displayName.isEmpty)
            #expect(next.nextCounters[interface.name]?.time == 12)
            #expect(next.nextCounters[interface.name]?.rx == interface.rxBytes)
            #expect(next.nextCounters[interface.name]?.tx == interface.txBytes)
            let prior = baseline.nextCounters[interface.name]
            let download = prior.flatMap { interface.rxBytes >= $0.rx ? Double(interface.rxBytes - $0.rx) / 2 : nil }
            let upload = prior.flatMap { interface.txBytes >= $0.tx ? Double(interface.txBytes - $0.tx) / 2 : nil }
            #expect(interface.downloadBytesPerSec == (download ?? 0))
            #expect(interface.uploadBytesPerSec == (upload ?? 0))
        }
    }

    @Test func computesIndependentRatesFromLargeByteCounters() {
        let rates = VolumeAndInterfaceReader.interfaceRates(
            previous: (10, UInt64.max - 1_000, 500), current: (10.5, UInt64.max - 50, 800)
        )
        #expect(rates.download == 1_900)
        #expect(rates.upload == 600)

        let reset = VolumeAndInterfaceReader.interfaceRates(previous: (5, 5_000, 500), current: (7, 10, 800))
        #expect(reset.download == 0)
        #expect(reset.upload == 150)
    }

    @Test(arguments: [0.0, -1.0, Double.infinity, Double.nan, Double.leastNonzeroMagnitude])
    func handlesInvalidIntervals(_ time: Double) {
        let rates = VolumeAndInterfaceReader.interfaceRates(previous: (0, 10, 100), current: (time, 20, 200))
        #expect(rates.download == 0)
        #expect(rates.upload == 0)
    }

    @Test func missingBaselineHasZeroRates() {
        let rates = VolumeAndInterfaceReader.interfaceRates(previous: nil, current: (10, 12_345, 54_321))
        #expect(rates.download == 0)
        #expect(rates.upload == 0)
    }
}
