import Testing
import ThinkBookAppCore

@Suite struct PerCoreCpuMonitorTests {
    @Test func weightsAggregateByTicksAndCountsNiceAsUserTime() {
        let load = PerCoreCpuMonitor.computeCoreSamples(
            previous: [(100, 200, 300, 400), (10, 20, 30, 40)],
            current: [(120, 210, 360, 410), (10, 20, 330, 40)]
        )

        #expect(load.cores == [.init(id: 0, userPct: 30, systemPct: 10), .init(id: 1, userPct: 0, systemPct: 0)])
        #expect(load.cores.map(\.totalPct) == [40, 0])
        #expect(load.totalPct == 10)
        #expect(load.userPct == 7.5)
        #expect(load.systemPct == 2.5)
        #expect(load.idlePct == 90)
    }

    @Test func reportsIdleFullAndUnchangedCores() {
        let previous: [(UInt32, UInt32, UInt32, UInt32)] = [(0, 0, 0, 0)]
        let idle = PerCoreCpuMonitor.computeCoreSamples(previous: previous, current: [(0, 0, 100, 0)])
        #expect(idle.totalPct == 0)
        #expect(idle.idlePct == 100)

        let busy = PerCoreCpuMonitor.computeCoreSamples(previous: previous, current: [(17, 66, 0, 17)])
        #expect(busy.totalPct == 100)
        #expect(busy.idlePct == 0)
        #expect(busy.cores.first?.totalPct == 100)

        let unchanged = PerCoreCpuMonitor.computeCoreSamples(previous: previous, current: previous)
        #expect(unchanged.totalPct == 0)
        #expect(unchanged.idlePct == 100)
        #expect(unchanged.cores.first?.totalPct == 0)
        #expect(CoreLoadSample(id: 0, userPct: 95, systemPct: 10).totalPct == 100)
        #expect(CoreLoadSample(id: 0, userPct: -10, systemPct: 5).totalPct == 0)
    }

    @Test func handlesUnsignedWrapAndLargeCombinedDeltas() {
        let load = PerCoreCpuMonitor.computeCoreSamples(
            previous: [(.max - 4, .max - 1, .max - 9, .max - 2)], current: [(3, 2, 4, 1)]
        )
        #expect(abs(load.userPct - (12.0 / 30 * 100)) < 0.000_001)
        #expect(abs(load.systemPct - (4.0 / 30 * 100)) < 0.000_001)
        #expect(abs(load.idlePct - (14.0 / 30 * 100)) < 0.000_001)
        #expect(abs(load.totalPct + load.idlePct - 100) < 0.000_001)

        let large = PerCoreCpuMonitor.computeCoreSamples(previous: [(0, 0, 0, 0)], current: [(.max, .max, .max, .max)])
        #expect(large.totalPct == 75)
        #expect(large.userPct == 50)
        #expect(large.systemPct == 25)
        #expect(large.idlePct == 25)
    }

    @Test func handlesEmptyAndNewCoreBaselines() {
        let empty = PerCoreCpuMonitor.computeCoreSamples(previous: [], current: [])
        #expect(empty.cores.isEmpty)
        #expect(empty.totalPct == 0)
        #expect(empty.idlePct == 100)

        let load = PerCoreCpuMonitor.computeCoreSamples(
            previous: [(0, 0, 0, 0)], current: [(0, 1, 1, 0), (.max, .max, 0, 0)]
        )
        #expect(load.totalPct == 50)
        #expect(load.cores.map(\.id) == [0, 1])
        #expect(load.cores.map(\.totalPct) == [50, 0])
    }

    @Test func liveSamplingCapsHistoryAndResetDropsBaseline() {
        let monitor = PerCoreCpuMonitor()
        let baseline = monitor.sample()
        #expect(!baseline.cores.isEmpty)
        #expect(baseline.history.isEmpty)
        #expect(baseline.processCount > 0)
        #expect(baseline.threadCount > 0)
        #expect(baseline.uptimeSeconds > 0)
        #expect(baseline.loadAverage1m >= 0)
        #expect(baseline.loadAverage5m >= 0)
        #expect(baseline.loadAverage15m >= 0)

        var sampled: [Double] = []
        var latest = baseline
        for _ in 0..<63 {
            latest = monitor.sample()
            sampled.append(latest.totalPct)
        }
        #expect(latest.history == Array(sampled.suffix(60)))
        #expect(latest.history.allSatisfy { (0...100).contains($0) })

        monitor.reset()
        #expect(monitor.sample().history.isEmpty)
        #expect(monitor.sample().history.count == 1)
    }
}
