import Foundation
import ThinkBookShared
import Testing

@Suite struct ThermalControllerTests {
    private func sample(
        _ time: TimeInterval, _ cpu: Double = 50, _ gpu: Double = 78,
        nvrm: Double? = nil, rpm: FanRPM = .init(2600, 2600), fullSpeed: Bool = false, flags: UInt32 = 0
    ) -> ThermalSample {
        .init(now: time, ecCpuC: cpu, ecGpuC: gpu, nvrmGpuC: nvrm,
              measuredRPM: (rpm.fan1, rpm.fan2), fullSpeed: fullSpeed, driverFlags: flags)
    }

    private func warmedDefault() -> ThermalController {
        var controller = ThermalController()
        for time in 1...8 {
            _ = controller.step(sample(Double(time), nvrm: 78, rpm: .init(3200, 3200)))
        }
        return controller
    }

    @Test func testWarmupRequiresThreeFreshSamplesAndCapsInitialRamp() {
        var controller = ThermalController()
        #expect(controller.step(sample(1)).action == .observe)
        #expect(controller.step(sample(2)).action == .observe)
        let initial = controller.step(sample(3))
        #expect(initial.action == .set)
        #expect(initial.targets == .init(3200, 3200))

        let invalid = ThermalSample(now: 4, ecCpuC: nil, ecGpuC: 78)
        #expect(controller.step(invalid).action == .releaseAuto)
        #expect(controller.step(sample(5)).action == .observe)
        #expect(controller.step(sample(6)).action == .observe)
        #expect(controller.step(sample(7)).action == .set)
    }

    @Test func testRampUpAndSharedHeatsinkFloor() {
        var controller = ThermalController()
        _ = controller.step(sample(1))
        _ = controller.step(sample(2))
        var output = controller.step(sample(3))
        for time in 4...8 {
            let next = controller.step(sample(Double(time), rpm: .init(3200, 3200)))
            #expect(next.targets.fan1 - output.targets.fan1 <= 600)
            #expect(next.targets.fan2 - output.targets.fan2 <= 600)
            output = next
        }
        #expect(output.targets == .init(3700, 4300))
    }

    @Test func testHysteresisHoldsThroughSmallTemperatureDrop() {
        var controller = warmedDefault()
        for time in 9...28 {
            let output = controller.step(sample(Double(time), 50, 76, rpm: .init(3700, 4300)))
            #expect(output.targets == .init(3700, 4300))
        }
    }

    @Test func testFallDelayThenRampsDownToCurveWithoutStalling() {
        var controller = warmedDefault()
        for time in 9...23 {
            let held = controller.step(sample(Double(time), 50, 60, rpm: .init(3700, 4300)))
            #expect(held.targets == .init(3700, 4300))
        }

        var output = controller.step(sample(24, 50, 60, rpm: .init(3700, 4300)))
        #expect(output.targets == .init(3600, 4200))
        for time in 25...49 {
            let next = controller.step(sample(Double(time), 50, 60, rpm: output.targets))
            #expect((0...100).contains(output.targets.fan1 - next.targets.fan1))
            #expect((0...100).contains(output.targets.fan2 - next.targets.fan2))
            output = next
        }
        #expect(output.targets == .init(2200, 2700))
    }

    @Test func testEmergencyBypassesRampCap() {
        var controller = warmedDefault()
        let output = controller.step(sample(9, 91, 60, rpm: .init(3000, 3000)))
        #expect(output.action == .set)
        #expect(output.targets == .init(5500, 5500))
    }

    @Test func testFirmwareFullSpeedYieldsAndRestartsWarmup() {
        var controller = warmedDefault()
        #expect(controller.step(sample(9, 70, 70, rpm: .init(5500, 5500), fullSpeed: true)).action == .releaseAuto)
        #expect(controller.step(sample(10)).action == .observe)
        #expect(controller.step(sample(11)).action == .observe)
        #expect(controller.step(sample(12)).action == .set)
    }

    @Test func testTachFaultLatchesPastSpinupGrace() {
        var controller = ThermalController()
        for time in 1...4 { _ = controller.step(sample(Double(time), 78, 78, nvrm: 78)) }
        var output: ThermalDecision?
        for time in 12...19 {
            output = controller.step(sample(Double(time), 78, 78, nvrm: 78, rpm: .init(2000, 3200)))
            if controller.faultLatched != nil { break }
        }
        #expect(controller.faultLatched != nil)
        #expect(output?.action == .releaseAuto)
        controller.resetControlState()
        #expect(controller.step(sample(20)).action == .observe)
        #expect(controller.faultLatched != nil)
    }

    @Test func testManualThermalFuseAt92CpuAnd88EffectiveGpuAndEmergencyMax() {
        let limits = FanLimits(minimum: .init(1500, 1600), maximum: .init(5500, 5800))
        var controller = ThermalController(limits: limits)
        controller.configure(profile: .smart, limits: limits)
        controller.setManualFan(.init(1500, 1600), now: 0)
        _ = controller.step(sample(1, 70, 65))
        _ = controller.step(sample(2, 70, 65))
        let manual = controller.step(sample(3, 91.9, 87.9))
        #expect(manual.targets == .init(1500, 1600))
        #expect(!(manual.thermalFuseActive))

        let cpuFuse = controller.step(sample(4, 92, 65))
        #expect(cpuFuse.thermalFuseActive)
        #expect(cpuFuse.targets.fan1 >= 4900)
        #expect(cpuFuse.targets.fan2 >= 5200)
        let gpuFuse = controller.step(sample(5, 70, 80, nvrm: 88))
        #expect(gpuFuse.thermalFuseActive)
        #expect(gpuFuse.effectiveGpuC == 88)

        let gpuEmergency = controller.step(sample(6, 70, 80, nvrm: 94))
        #expect(gpuEmergency.targets == limits.maximum)
        #expect(gpuEmergency.thermalFuseActive)
        let cpuEmergency = controller.step(sample(7, 96, 70))
        #expect(cpuEmergency.targets == limits.maximum)
        #expect(cpuEmergency.thermalFuseActive)
    }

    @Test func testEmergencyBypassesWarmupAtExactLiveLimitsAndKeepsTachProtection() {
        let limits = FanLimits(minimum: .init(1500, 1600), maximum: .init(5532, 5839))
        var controller = ThermalController(limits: limits)
        controller.configure(profile: .smart, limits: limits)
        let nearLimit = controller.step(sample(0, 95.9, 93.9))
        #expect(nearLimit.action == .observe)
        let firstHotSample = controller.step(sample(1, 96, 80))
        #expect(firstHotSample.action == .set)
        #expect(firstHotSample.targets == limits.maximum)
        for time in 2...11 {
            #expect(controller.step(sample(Double(time), 96, 80)).targets == limits.maximum)
        }
        #expect(controller.step(sample(12, 96, 80)).action == .releaseAuto)
        #expect(controller.faultLatched != nil)
    }

    @Test func testTimedManualExpiresAndReturnsToCurve() {
        var controller = warmedDefault()
        controller.setManualFan(.init(1800, 2400), seconds: 5, now: 8)
        #expect(controller.step(sample(9, 50, 60)).targets == .init(1800, 2400))
        #expect(controller.step(sample(12.9, 50, 60)).targets == .init(1800, 2400))
        let reverted = controller.step(sample(13, 50, 60, rpm: .init(2200, 2700)))
        #expect(controller.manualFan == nil)
        #expect(reverted.targets == .init(1900, 2500))
        let settled = controller.step(sample(14, 50, 60, rpm: reverted.targets))
        #expect(settled.targets == .init(2200, 2700))
    }

    @Test func testTurboBlastRevertsAfter60SecondsAndResumesManual() {
        var controller = warmedDefault()
        controller.setManualFan(.init(2000, 2100), seconds: 100, now: 8)
        controller.triggerTurboBlast(now: 10)
        #expect(controller.step(sample(10, 50, 60)).targets == .init(5500, 5500))
        for time in 11...69 {
            let output = controller.step(sample(Double(time), 50, 60, rpm: .init(5500, 5500)))
            #expect(output.targets == .init(5500, 5500))
        }
        let output = controller.step(sample(70, 50, 60, rpm: .init(5500, 5500)))
        #expect(controller.turboBlast == nil)
        #expect(output.targets == .init(2000, 2100))

        controller.clearManualFan()
        let normal = controller.step(sample(71, 50, 60, rpm: output.targets))
        #expect(normal.targets == .init(2200, 2700))
    }

    @Test func testTurboBlastRevertsToTheCurveWithTheNormalDownRamp() {
        var controller = warmedDefault()
        controller.triggerTurboBlast(now: 10)
        #expect(controller.step(sample(10, 50, 60)).targets == .init(5500, 5500))
        var output = controller.step(sample(69, 50, 60, rpm: .init(5500, 5500)))
        #expect(output.targets == .init(5500, 5500))
        output = controller.step(sample(70, 50, 60, rpm: output.targets))
        #expect(controller.turboBlast == nil)
        #expect(output.targets == .init(5400, 5400))
        for time in 71...105 {
            output = controller.step(sample(Double(time), 50, 60, rpm: output.targets))
        }
        #expect(output.targets == .init(2200, 2700))
    }

    @Test func testProfileChangeRampsToLowerCurveAtSteadyTemperature() {
        var controller = ThermalController()
        controller.configure(profile: .beast, limits: .reference)
        _ = controller.step(sample(1, 60, 60, rpm: .init(3200, 3600)))
        _ = controller.step(sample(2, 60, 60, rpm: .init(3200, 3600)))
        let before = controller.step(sample(3, 60, 60, rpm: .init(3200, 3600)))
        #expect(before.targets == .init(3300, 3600))

        controller.configure(profile: .eco, limits: .reference)
        let first = controller.step(sample(4, 60, 60, rpm: before.targets))
        #expect(first.action == .set)
        #expect(first.targets == .init(3200, 3500))
        var output = first
        for time in 5...25 {
            output = controller.step(sample(Double(time), 60, 60, rpm: output.targets))
        }
        #expect(output.targets == .init(1800, 1900))
    }

    @Test func testFirmwareFullSpeedYieldsEvenDuringManualFuseOrBlast() {
        var controller = warmedDefault()
        controller.setManualFan(.init(1500, 1500), now: 8)
        controller.triggerTurboBlast(now: 8)
        let output = controller.step(sample(9, 96, 88, rpm: .init(5500, 5500), fullSpeed: true))
        #expect(output.action == .releaseAuto)
        #expect(output.targets == .init(0, 0))
    }
}
