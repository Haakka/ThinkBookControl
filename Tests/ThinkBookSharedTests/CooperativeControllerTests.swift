import Foundation
import ThinkBookShared
import Testing

@Suite struct CooperativeControllerTests {
    private let origin = Date(timeIntervalSince1970: 100)
    private let zero = FanRPM(0, 0)

    private func input(
        _ seconds: TimeInterval = 0, cpu: Double = 55, gpu: Double = 53, skin: Double = 41,
        pState: Int? = nil, watts: Double? = nil, power: PowerSourceKind = .ac,
        policy: CooperativePolicy = .balanced, profile: ControlProfile = .beast, cross: Int? = nil,
        applied: SmuLimits? = nil
    ) -> CooperativeInput {
        .init(now: origin.addingTimeInterval(seconds), config: .init(enabled: true, policy: policy), profile: profile,
              powerSource: power, ecCpuC: cpu, effectiveGpuC: gpu, ecCpuSkinC: skin, gpuPState: pState,
              cpuPackagePowerW: watts, ecCrossSplW: cross, currentAppliedSmu: applied)
    }

    @Test func disabledAndSuspendedYieldAndRequestRestorationOnce() {
        var off = input(cpu: 82, gpu: 80)
        off.config.enabled = false
        var controller = CooperativeController()
        #expect(controller.step(off).status.regime == .disabled)
        #expect(controller.step(input(cpu: 82, gpu: 80)).status.regime == .combinedLoad)
        let disabled = controller.step(off)
        #expect(disabled.shouldRestoreBaseProfile)
        #expect(disabled.recommendedSmuLimits == nil)
        #expect(disabled.feedforwardRPM == zero)
        #expect(!controller.step(off).shouldRestoreBaseProfile)

        let suspensions: [(inout CooperativeInput) -> Void] = [
            { $0.observeOnly = true }, { $0.profile = .auto }, { $0.autoCoBusy = true },
            { $0.smuTrialActive = true }, { $0.smuInhibited = true },
        ]
        for suspend in suspensions {
            var suspended = input(1, cpu: 82, gpu: 80, power: .battery)
            suspend(&suspended)
            var controller = CooperativeController()
            _ = controller.step(input())
            let decision = controller.step(suspended)
            #expect(decision.status.regime == .suspended)
            #expect(decision.recommendedSmuLimits == nil)
            #expect(decision.feedforwardRPM == zero)
            #expect(decision.shouldRestoreBaseProfile)
            #expect(!controller.step(suspended).shouldRestoreBaseProfile)
            #expect(controller.step(input(2, cpu: 75, gpu: 53)).status.regime == .cpuHeavy)
        }
    }

    @Test func batteryCapsTheEnvelopeAndDisablesFeedforward() throws {
        var controller = CooperativeController()
        let decision = controller.step(input(cpu: 95, gpu: 89, skin: 53, power: .battery))
        #expect(decision.status.regime == .battery)
        #expect(decision.status.targetCpuStapmW == 35)
        let slow = try #require(decision.status.targetCpuSlowW)
        let fast = try #require(decision.status.targetCpuFastW)
        #expect((35...45).contains(slow))
        #expect((slow...(slow + 15)).contains(fast))
        #expect(decision.feedforwardRPM == zero)
        #expect(decision.recommendedSmuLimits?.stapmW == 70)

        let eco = controller.step(input(5, power: .battery, profile: .eco))
        #expect(eco.status.targetCpuStapmW == 25)
    }

    @Test func idleCpuAndGpuWorkloadsShapeDifferentLimits() {
        var controller = CooperativeController()
        let idle = controller.step(input())
        #expect(idle.status.regime == .idle)
        #expect(idle.status.targetCpuStapmW == 85)
        #expect(idle.recommendedSmuLimits == nil)
        #expect(idle.feedforwardRPM == zero)

        let cpu = controller.step(input(4, cpu: 76, pState: 8, watts: 35))
        #expect(cpu.status.regime == .cpuHeavy)
        #expect(cpu.status.targetCpuStapmW == 85)
        #expect(cpu.feedforwardRPM.fan1 > 0)
        let warmerChassis = controller.step(input(5, cpu: 76, skin: 48, pState: 8, watts: 35))
        #expect((-10 ... -5).contains(warmerChassis.status.cpuPowerShiftW))

        let gpu = controller.step(input(8, cpu: 55, gpu: 72, pState: 0, watts: 15))
        #expect(gpu.status.regime == .gpuHeavy)
        #expect(gpu.status.targetCpuStapmW == 85)
        #expect(gpu.status.targetCpuSlowW == 95)
        #expect(gpu.status.targetCpuFastW == 105)
        #expect(gpu.feedforwardRPM.fan2 > gpu.feedforwardRPM.fan1)
    }

    @Test func classifiesFromPackagePowerPStateAndTemperatureSlope() {
        var power = CooperativeController()
        let powerDriven = power.step(input(cpu: 55, gpu: 54, pState: 3, watts: 28))
        #expect(powerDriven.status.regime == .combinedLoad)
        var slope = CooperativeController()
        _ = slope.step(input(cpu: 75, gpu: 55, pState: 8))
        let slopeDriven = slope.step(input(4, cpu: 75, gpu: 59, pState: 8))
        #expect(slopeDriven.status.regime == .combinedLoad)
        #expect(slopeDriven.status.gpuTempSlopeCPerSec == 1)
    }

    @Test func combinedLoadUsesEachPolicyGainAndFanEma() throws {
        var shifts: [CooperativePolicy: Int] = [:]
        for policy in CooperativePolicy.allCases {
            var controller = CooperativeController()
            let combined = controller.step(input(cpu: 78, gpu: 78, skin: 43, pState: 1, policy: policy))
            #expect(combined.status.regime == .combinedLoad)
            #expect(combined.sharedHeatsinkDeltaOverrideRPM == 300)
            #expect(combined.status.effectiveSharedDeltaRPM == 300)
            #expect((0...1).contains(combined.status.gpuThermalPressure))
            #expect((0...1).contains(combined.status.skinThermalPressure))
            shifts[policy] = combined.status.cpuPowerShiftW

            let hotter = controller.step(input(1, cpu: 78, gpu: 81, skin: 44, pState: 1, policy: policy))
            #expect(hotter.feedforwardRPM.fan2 > combined.feedforwardRPM.fan2)
            let cooling = controller.step(input(3, cpu: 78, gpu: 63, skin: 41, pState: 1, policy: policy))
            #expect(cooling.feedforwardRPM.fan2 < hotter.feedforwardRPM.fan2)
            #expect(cooling.feedforwardRPM.fan2 >= Int(Double(hotter.feedforwardRPM.fan2) * 0.88))
        }
        let gpu = try #require(shifts[.gpuPriority])
        let quiet = try #require(shifts[.quietSkin])
        let balanced = try #require(shifts[.balanced])
        let cpu = try #require(shifts[.cpuPriority])
        #expect(gpu < quiet && quiet < balanced && balanced < cpu && cpu < 0)
    }

    @Test func normalRegimesRequireDwellAndUseExitHysteresis() {
        var controller = CooperativeController()
        #expect(controller.step(input(cpu: 71, gpu: 66)).status.regime == .combinedLoad)
        #expect(controller.step(input(3, cpu: 60, gpu: 54)).status.regime == .combinedLoad)
        #expect(controller.step(input(4, cpu: 68, gpu: 62)).status.regime == .combinedLoad)
        #expect(controller.step(input(5, cpu: 68, gpu: 61)).status.regime == .cpuHeavy)
        #expect(controller.step(input(9, cpu: 66, gpu: 60)).status.regime == .idle)
    }

    @Test func sustainedCpuLoadWithPassivelyWarmedP8GpuIsCpuHeavy() {
        var controller = CooperativeController()
        #expect(controller.step(input(gpu: 57, pState: 8)).status.regime == .idle)
        let decision = controller.step(input(5, cpu: 76, gpu: 60, pState: 8, watts: 40))
        #expect(decision.status.regime == .cpuHeavy)
        #expect(decision.status.targetCpuStapmW == 85)
    }

    @Test func thermalSaturationIsImmediateAndNeedsSixCoolSecondsWithHysteresis() {
        var controller = CooperativeController()
        _ = controller.step(input())
        let saturated = controller.step(input(1, cpu: 70, gpu: 84))
        #expect(saturated.status.regime == .thermalSaturated)
        #expect(saturated.status.targetCpuTctlC == 90)
        #expect(saturated.feedforwardRPM == .init(600, 600))
        #expect(saturated.sharedHeatsinkDeltaOverrideRPM == 300)
        #expect(controller.step(input(7, gpu: 81)).status.regime == .thermalSaturated)
        #expect(controller.step(input(8, gpu: 77)).status.regime == .thermalSaturated)
        #expect(controller.step(input(13, gpu: 50)).status.regime == .thermalSaturated)
        #expect(controller.step(input(14, gpu: 50)).status.regime == .idle)
    }

    @Test func thermalSaturationAlsoTriggersOnCombinedDieOrSkinHeat() {
        var controller = CooperativeController()
        #expect(controller.step(input(cpu: 90, gpu: 78)).status.regime == .thermalSaturated)
        var eco = CooperativeController()
        let hotSkin = eco.step(input(cpu: 70, gpu: 65, skin: 50, policy: .quietSkin, profile: .eco))
        #expect(hotSkin.status.regime == .thermalSaturated)
        #expect(hotSkin.status.targetCpuTctlC == 72)
    }

    @Test func clampsCrossLoadFloorToConfiguredMinimumAndBaseCeiling() throws {
        var controller = CooperativeController()
        var hot = input(cpu: 89, gpu: 85, cross: 20)
        hot.config.minCpuStapmW = 42
        #expect(controller.step(hot).status.targetCpuStapmW == 42)
        hot.ecCrossSplW = 60
        #expect(controller.step(hot).status.targetCpuStapmW == 60)
        hot.profile = .smart
        hot.ecCrossSplW = 65
        #expect(controller.step(hot).status.targetCpuStapmW == 55)
        hot.profile = .eco
        hot.ecCrossSplW = 20
        #expect(controller.step(hot).status.targetCpuStapmW == 25)

        var combined = CooperativeController()
        let decision = combined.step(input(cpu: 75, gpu: 80, skin: 49, policy: .gpuPriority, cross: 52))
        let stapm = try #require(decision.status.targetCpuStapmW)
        let slow = try #require(decision.status.targetCpuSlowW)
        let fast = try #require(decision.status.targetCpuFastW)
        #expect(stapm == 52 && stapm <= slow && slow <= fast && fast <= 120)
    }

    @Test func outOfRangeCrossSplUsesThe35WDefaultFloor() {
        var saturated = CooperativeController()
        let hot = saturated.step(input(cpu: 89, gpu: 85, cross: 255))
        #expect(hot.status.regime == .thermalSaturated)
        #expect(hot.status.targetCpuStapmW == 35)

        var combined = CooperativeController()
        let load = combined.step(input(cpu: 75, gpu: 80, skin: 49, policy: .gpuPriority, cross: 255))
        #expect(load.status.regime == .combinedLoad)
        #expect(load.status.targetCpuStapmW == 35)
    }

    @Test func smuChecksDeadbandCooldownAndSlewInBothDirections() throws {
        var controller = CooperativeController()
        var profile = ControlProfile.beast
        profile.cpuTuning?.coAll = -22
        profile.cpuTuning?.biosCoTakeover = true
        let first = controller.step(input(cpu: 76, gpu: 79, skin: 49, profile: profile))
        let reduced = try #require(first.recommendedSmuLimits)
        #expect(reduced.stapmW == 70 && reduced.slowW == 90 && reduced.fastW == 105)
        #expect(reduced.coAll == -22 && reduced.biosCoTakeover)
        #expect(controller.step(input(2, cpu: 76, gpu: 84, profile: profile, applied: reduced)).recommendedSmuLimits == nil)

        let saturated = controller.step(input(3, cpu: 76, gpu: 84, profile: profile, applied: reduced))
        let next = try #require(saturated.recommendedSmuLimits)
        #expect(next.stapmW == 55 && next.slowW == 75 && next.fastW == 90)
        #expect(controller.step(input(7, cpu: 76, gpu: 84, profile: profile, applied: next)).recommendedSmuLimits == nil)
        #expect(controller.step(input(8, cpu: 76, gpu: 84, profile: profile, applied: next)).recommendedSmuLimits != nil)

        var recovery = CooperativeController()
        let restored = try #require(recovery.step(input(applied: next)).recommendedSmuLimits)
        #expect(restored.stapmW == next.stapmW + 8)
        #expect(restored.slowW == next.slowW + 8)
        #expect(restored.fastW == next.fastW + 8)

        let near = SmuLimits(stapmW: 83, slowW: 102, fastW: 116, tctlC: 91)
        var deadband = CooperativeController()
        #expect(deadband.step(input(applied: near)).recommendedSmuLimits == nil)
        var boundary = near
        boundary.fastW -= 1
        #expect(deadband.step(input(1, applied: boundary)).recommendedSmuLimits != nil)
    }

    @Test func fanBoostYieldsToEmergencyTurboAndManualAndHonorsConfiguredCap() {
        let overrides: [(inout CooperativeInput) -> Void] = [
            { $0.isEmergency = true }, { $0.isTurboBlast = true }, { $0.isManualFan = true },
        ]
        for override in overrides {
            var controller = CooperativeController()
            var hot = input(gpu: 84)
            hot.config.maxFanFeedforwardRPM = 350
            #expect(controller.step(hot).feedforwardRPM == .init(350, 350))
            override(&hot)
            let result = controller.step(hot)
            #expect(result.feedforwardRPM == zero)
            #expect(result.sharedHeatsinkDeltaOverrideRPM == nil)
        }
    }

    @Test func onlySuccessfulWriteAcknowledgmentsCountAndResetClearsDwell() {
        var controller = CooperativeController()
        #expect(controller.step(input(gpu: 85), allowSmuWrite: false).recommendedSmuLimits == nil)
        #expect(controller.step(input(gpu: 85)).recommendedSmuLimits != nil)
        #expect(controller.step(input(1, gpu: 85)).status.smuAdjustmentCount == 0)
        controller.recordSmuApply(at: origin.addingTimeInterval(1))
        controller.reset()
        let resumed = controller.step(input(30))
        #expect(resumed.status.regime == .idle)
        #expect(resumed.status.smuAdjustmentCount == 1)
        #expect(resumed.status.lastSmuApplyAt == origin.addingTimeInterval(1))
    }

    @Test func explicitBaseRestorationUsesCooldownAndSlewAndReachesTheExactProfile() throws {
        var controller = CooperativeController()
        let base = try #require(ControlProfile.smart.cpuTuning)
        let reduced = SmuLimits(stapmW: 45, slowW: 55, fastW: 65, tctlC: 80)
        let step = controller.restoreBaseProfile(base, from: reduced, now: origin)
        let applied = try #require(step)
        #expect(applied.stapmW == 53 && applied.slowW == 63 && applied.fastW == 73)
        let early = controller.restoreBaseProfile(base, from: applied, now: origin.addingTimeInterval(4))
        #expect(early == nil)
        let final = controller.restoreBaseProfile(base, from: applied, now: origin.addingTimeInterval(5))
        #expect(final == base)
    }
}
