import ThinkBookShared
import Testing

@Suite struct ThermalControllerHardeningTests {
    private func sample(_ time: Double, cpu: Double = 55, gpu: Double = 55,
                        measured: FanRPM = .init(2300, 2300), feedforward: FanRPM = .init(0, 0),
                        delta: Int? = nil, distinct: Bool = true) -> ThermalSample {
        .init(now: time, ecCpuC: cpu, ecGpuC: gpu, measuredRPM: (measured.fan1, measured.fan2),
              feedforwardRPM: feedforward, sharedHeatsinkDeltaOverrideRPM: delta, countsTowardWarmup: distinct)
    }

    @Test func cachedSweepsCountOnlyAfterThreeDistinctWarmupSamples() {
        var controller = ThermalController()
        #expect(controller.step(sample(1)).action == .observe)
        #expect(controller.step(sample(2, distinct: false)).action == .observe)
        #expect(controller.step(sample(3)).action == .observe)
        #expect(controller.step(sample(4, distinct: false)).action == .observe)
        #expect(controller.step(sample(5)).action == .set)
        #expect(controller.step(sample(6, distinct: false)).action == .set)
    }

    @Test func faultClearingRequiresHealthySensorsAndRestartsWarmup() {
        var controller = ThermalController(smoothing: .init(tachMismatchSec: 2, tachSpinupGraceSec: 0))
        for time in 1...7 {
            _ = controller.step(sample(Double(time), cpu: 78, gpu: 78, measured: .init(1500, 1500)))
        }
        #expect(controller.faultLatched != nil)
        let denied = controller.clearFaultLatch(sensorsHealthy: false)
        #expect(!denied)
        #expect(controller.faultLatched != nil)
        let cleared = controller.clearFaultLatch(sensorsHealthy: true)
        #expect(cleared)
        #expect(controller.faultLatched == nil)
        let alreadyClear = controller.clearFaultLatch(sensorsHealthy: true)
        #expect(alreadyClear)
        #expect(controller.step(sample(8)).action == .observe)
        #expect(controller.step(sample(9)).action == .observe)
        #expect(controller.step(sample(10)).action == .set)
    }

    @Test func feedforwardUsesNormalRampAndHundredRpmSteps() {
        var controller = ThermalController(smoothing: .init(maxRampUpRPMPerSec: 300))
        for time in 1...3 { _ = controller.step(sample(Double(time))) }
        let boost = FanRPM(675, 675)
        #expect(controller.step(sample(4, feedforward: boost)).targets == .init(2600, 2600))
        #expect(controller.step(sample(5, feedforward: boost)).targets == .init(2900, 2900))
        #expect(controller.step(sample(6, feedforward: boost)).targets == .init(3000, 3000))
        #expect(controller.step(sample(7)).targets == .init(2900, 2900))
        #expect(controller.step(sample(8)).targets == .init(2800, 2800))
    }

    @Test func emergencyTurboManualObserveAndFactoryBypassFeedforward() {
        let boost = FanRPM(1200, 1200)
        var controller = ThermalController()
        for time in 1...3 { _ = controller.step(sample(Double(time))) }
        controller.setManualFan(.init(1900, 2000), now: 3)
        #expect(controller.step(sample(4, feedforward: boost)).targets == .init(1900, 2000))
        controller.triggerTurboBlast(now: 4)
        #expect(controller.step(sample(5, feedforward: boost)).targets == FanLimits.reference.maximum)
        controller.cancelTurboBlast()
        let emergency = controller.step(sample(6, cpu: 96, feedforward: boost))
        #expect(emergency.targets == FanLimits.reference.maximum)
        #expect(emergency.reason == "emergency max RPM")
        var observe = ThermalController(observeOnly: true)
        #expect(observe.step(sample(7, feedforward: boost)).action == .observe)
        var factory = ThermalController()
        factory.configure(profile: .auto, limits: .reference)
        #expect(factory.step(sample(8, cpu: 96, feedforward: boost)).action == .observe)
    }

    @Test func feedforwardRoundingStaysBelowTheRampCapAndCanUseSmallerRates() {
        var controller = ThermalController(smoothing: .init(maxRampUpRPMPerSec: 350, maxRampDownRPMPerSec: 50))
        for time in 1...3 { _ = controller.step(sample(Double(time))) }
        let boost = FanRPM(600, 600)
        #expect(controller.step(sample(4, feedforward: boost)).targets == .init(2600, 2600))
        #expect(controller.step(sample(5, feedforward: boost)).targets == .init(2900, 2900))
        #expect(controller.step(sample(6)).targets == .init(2900, 2900))
        #expect(controller.step(sample(7)).targets == .init(2800, 2800))
    }

    @Test func sharedHeatsinkOverrideOnlyNarrowsTheProfileDelta() {
        func settled(_ delta: Int?) -> FanRPM {
            var controller = ThermalController()
            var decision: ThermalDecision?
            for time in 1...9 {
                decision = controller.step(sample(Double(time), gpu: 78, delta: delta))
            }
            return decision?.targets ?? .init(0, 0)
        }
        #expect(settled(nil) == .init(3700, 4300))
        #expect(settled(300) == .init(4000, 4300))
        #expect(settled(900) == settled(nil))
        #expect(settled(-100) == .init(4300, 4300))
    }
}
