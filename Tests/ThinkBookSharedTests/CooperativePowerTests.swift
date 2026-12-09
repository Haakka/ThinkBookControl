import Foundation
import ThinkBookShared
import Testing

@Suite struct CooperativePowerTests {
    private let base = ScenarioProfile.smart.cpuTuning!
    private let zero = FanRPM(0, 0)

    private func input(_ seconds: Double, cpuW: Double? = 50, gpuW: Double? = 115, avgW: Double? = nil,
                       applied: SmuLimits? = nil) -> CooperativeInput {
        .init(now: Date(timeIntervalSince1970: 100 + seconds), config: .init(enabled: true), profile: .smart,
              powerSource: .ac, ecCpuC: 55, effectiveGpuC: 53, ecCpuSkinC: 41, gpuPState: 4,
              cpuPackagePowerW: cpuW, currentAppliedSmu: applied, gpuPowerW: gpuW, gpuPowerAvgW: avgW,
              gpuPowerLimitW: 115, gpuPowerFresh: true, gpuPowerSampleAt: seconds)
    }

    @Test func lightP4DesktopAndVideoDriveNeitherCoolingNorCpuTrim() {
        var controller = CooperativeController()
        for second in 0...10 {
            var sample = input(Double(second), cpuW: second < 4 ? 12 : 50, gpuW: 15, avgW: 16)
            sample.gpuUtilPct = 98
            sample.gpuThrottleReasons = 0x104  // Display clock setting and software power cap.
            let decision = controller.step(sample)
            #expect(decision.status.regime == (second < 4 ? .idle : .cpuHeavy))
            #expect(decision.status.gpuControlSource == "power")
            #expect(decision.status.gpuPowerFeedforwardRPM == 0)
            #expect(decision.feedforwardRPM == zero)
            #expect(decision.status.targetCpuStapmW == base.stapmW)
            #expect(decision.recommendedSmuLimits == nil)
            if second == 0 {
                #expect(decision.status.combinedPowerW == 28)
                #expect(decision.status.combinedPowerBudgetW == 152.75)
                #expect(decision.status.combinedPowerHeadroomW == 124.75)
            }
        }
    }

    @Test func instantaneousSpikeBoostsBothFansOnTheFirstTickAndDecays() {
        var controller = CooperativeController()
        let idle = controller.step(input(0, cpuW: 12, gpuW: 15))
        #expect(idle.feedforwardRPM == zero)
        let spike = controller.step(input(1, cpuW: 12, gpuW: 95, avgW: 15))
        #expect(spike.status.regime == .idle)
        #expect(spike.feedforwardRPM == FanRPM(330, 471))
        #expect(spike.status.gpuPowerFeedforwardRPM == 471)
        #expect(spike.status.combinedPowerW == 27)
        #expect(spike.recommendedSmuLimits == nil)
        let decay = controller.step(input(2, cpuW: 12, gpuW: 15))
        #expect(decay.feedforwardRPM.fan2 > 0)
        #expect(decay.feedforwardRPM.fan2 < spike.feedforwardRPM.fan2)
        let later = controller.step(input(3, cpuW: 12, gpuW: 15))
        #expect(later.feedforwardRPM.fan2 < decay.feedforwardRPM.fan2)
        #expect(later.recommendedSmuLimits == nil)
    }

    @Test func sustainedDualLoadTrimsWithDwellAndReleasesWithoutFeedbackCycling() throws {
        var controller = CooperativeController()
        var applied = base
        for second in 0...3 {
            let decision = controller.step(input(Double(second), applied: applied))
            #expect(decision.status.regime == .combinedLoad)
            #expect(decision.status.combinedPowerW == 165)
            #expect(decision.status.combinedPowerHeadroomW == -12.25)
            #expect(decision.status.targetCpuStapmW == 55)
            #expect(decision.recommendedSmuLimits == nil)
        }
        let trim = controller.step(input(4, applied: applied))
        #expect(trim.status.targetCpuStapmW == 37)
        applied = try #require(trim.recommendedSmuLimits)
        #expect(applied.stapmW == 40)
        for second in 5...9 {
            let decision = controller.step(input(Double(second), cpuW: 28, applied: applied))
            #expect(decision.status.targetCpuStapmW == 37)
            if second < 9 { #expect(decision.recommendedSmuLimits == nil) }
            if let next = decision.recommendedSmuLimits { applied = next }
            if second == 9 { #expect((decision.status.combinedPowerHeadroomW ?? 0) > 0) }
        }
        #expect(applied.stapmW == 37)

        for second in 10...16 {
            let decision = controller.step(input(Double(second), cpuW: 28, gpuW: 15, applied: applied))
            #expect(decision.status.targetCpuStapmW == 37)
            #expect(decision.recommendedSmuLimits == nil)
        }
        for second in 17...36 {
            let decision = controller.step(input(Double(second), cpuW: 50, gpuW: 15, applied: applied))
            #expect(decision.status.targetCpuStapmW == base.stapmW)
            if let next = decision.recommendedSmuLimits {
                #expect((0...8).contains(next.stapmW - applied.stapmW))
                applied = next
            }
        }
        #expect(applied == base)
    }

    @Test func budgetTrimHonorsCrossSplAndConfiguredMinimum() {
        for (cross, minimum, expected) in [(55, 45, 55), (42, 60, 60)] {
            var controller = CooperativeController()
            for second in 0...4 {
                var sample = input(Double(second), cpuW: 65, gpuW: 150)
                sample.profile = .beast
                sample.ecCrossSplW = cross
                sample.config.minCpuStapmW = minimum
                let decision = controller.step(sample)
                #expect(decision.status.combinedPowerBudgetW == 175)
                if second == 4 { #expect(decision.status.targetCpuStapmW == expected) }
            }
        }
    }

    @Test func missingRaplKeepsGpuFeedforwardAndClearsBudgetTrim() throws {
        var controller = CooperativeController()
        for second in 0...3 { _ = controller.step(input(Double(second))) }
        let trim = controller.step(input(4))
        let applied = try #require(trim.recommendedSmuLimits)
        let missing = controller.step(input(5, cpuW: nil, applied: applied))
        #expect(missing.feedforwardRPM == FanRPM(420, 600))
        #expect(missing.status.combinedPowerW == nil)
        #expect(missing.status.combinedPowerHeadroomW == nil)
        #expect(missing.status.targetCpuStapmW == base.stapmW)
        #expect(missing.recommendedSmuLimits == nil)
        let stillMissing = controller.step(input(9, cpuW: nil, applied: applied))
        #expect(stillMissing.recommendedSmuLimits?.stapmW == 48)
    }

    @Test func duplicateProducerTicksDoNotSatisfyBudgetDwell() {
        var controller = CooperativeController()
        for second in 0...8 {
            var cached = input(Double(second))
            cached.gpuPowerSampleAt = 0
            let decision = controller.step(cached)
            #expect(decision.status.targetCpuStapmW == base.stapmW)
            #expect(decision.recommendedSmuLimits == nil)
        }
        let resumed = controller.step(input(9))
        #expect(resumed.status.targetCpuStapmW == base.stapmW)
    }

    @Test func nilOrStalePowerReturnsToV1ClassificationAndFanControl() {
        var controller = CooperativeController()
        _ = controller.step(input(0, cpuW: 12, gpuW: 95))
        var fallback = input(1, cpuW: 30, gpuW: nil, avgW: 105)
        fallback.gpuPState = 2
        let result = controller.step(fallback)
        #expect(result.status.regime == .combinedLoad)
        #expect(result.status.gpuControlSource == "thermal")
        #expect(result.status.gpuPowerFeedforwardRPM == 0)
        #expect(result.status.combinedPowerW == nil)
        var v1 = CooperativeController()
        let expected = v1.step(fallback, allowSmuWrite: false)
        #expect(result.status.targetCpuStapmW == expected.status.targetCpuStapmW)
        fallback.gpuPowerW = 115
        fallback.gpuPowerFresh = false
        fallback.now.addTimeInterval(1)
        let stale = controller.step(fallback)
        #expect(stale.status.gpuControlSource == "thermal")
        #expect(stale.status.combinedPowerW == nil)
        #expect(stale.status.gpuPowerFeedforwardRPM == 0)
    }

    @Test func powerControlYieldsToBatteryThermalSaturationAndFanOverrides() {
        var battery = input(0)
        battery.powerSource = .battery
        var controller = CooperativeController()
        let capped = controller.step(battery)
        #expect(capped.status.regime == .battery)
        #expect(capped.status.targetCpuStapmW == 35)
        #expect(capped.status.combinedPowerBudgetW == nil)
        #expect(capped.feedforwardRPM == zero)

        var hot = input(1, gpuW: 15)
        hot.effectiveGpuC = 84
        let saturated = controller.step(hot)
        #expect(saturated.status.regime == .thermalSaturated)
        #expect(saturated.status.targetCpuStapmW == 35)
        #expect(saturated.feedforwardRPM == FanRPM(600, 600))
        #expect(saturated.status.gpuPowerFeedforwardRPM == 0)

        var manual = input(2)
        manual.isManualFan = true
        let override = controller.step(manual)
        #expect(override.feedforwardRPM == zero)
        #expect(override.status.gpuPowerFeedforwardRPM == 0)
    }
}
