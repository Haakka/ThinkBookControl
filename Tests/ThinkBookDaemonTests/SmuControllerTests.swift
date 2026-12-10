import Foundation
import ThinkBookShared
import Testing
@testable import thinkbook_controld

@MainActor
@Suite struct SmuControllerTests {
    private let profile = CpuTuningConfig(stapmW: 25, slowW: 35, fastW: 45, tctlC: 72, coAll: -15)

    @Test func curveRejectionKeepsPowerLimitsAndDoesNotOpenCooperativeBackoff() async throws {
        let helper = Helper { arguments in
            if arguments.contains(where: { $0.hasPrefix("--set-coall=") }) {
                return .init(status: 255, text: "set_coall is rejected by SMU\n")
            }
            return .init(status: 0, text: "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })

        for _ in 0..<3 {
            await #expect(throws: IPCError.self) { try await smu.applyProfile(profile) }
        }

        #expect(helper.calls.count == 6)
        #expect(helper.calls[0] == ["--stapm-limit=25000", "--slow-limit=35000", "--fast-limit=45000", "--tctl-temp=72"])
        #expect(helper.calls[1] == ["--set-coall=0xFFFF1"])
        #expect(smu.applied == nil)
        #expect(smu.appliedLimits == CpuPowerLimits(profile))
        #expect(smu.lastError?.contains("set_coall is rejected by SMU") == true)
        #expect(smu.failureCount == 3)
        #expect(!smu.cooperativeBackoff(now: monotonicNow()))

        var reduced = profile
        reduced.stapmW = 20
        try await smu.applyProfile(reduced, limitsOnly: true)
        #expect(helper.calls.count == 7)
        #expect(smu.appliedLimits == CpuPowerLimits(reduced))
        #expect(smu.lastError?.contains("set_coall is rejected by SMU") == true)
    }

    @Test func powerFailurePreventsCurveWriteAndOpensBackoff() async {
        let helper = Helper { _ in
            .init(status: 0, text: "set_fast_limit is rejected by SMU\nSuccessfully set tctl_temp to 72\n")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })

        for _ in 0..<3 {
            await #expect(throws: IPCError.self) { try await smu.applyProfile(profile) }
        }

        #expect(helper.calls.count == 3)
        #expect(smu.appliedLimits == nil)
        #expect(smu.lastError?.contains("set_fast_limit is rejected by SMU") == true)
        #expect(smu.cooperativeBackoff(now: monotonicNow()))
    }

    @Test func successfulCurveResetDoesNotResendPowerLimits() async throws {
        let helper = Helper { _ in .init(status: 0, text: "") }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        try await smu.applyProfile(profile)
        try await smu.resetCO()

        #expect(helper.calls.count == 3)
        #expect(helper.calls.last == ["--set-coall=0"])
        #expect(smu.appliedLimits == CpuPowerLimits(profile))
        #expect(smu.applied?.coAll == 0)
        #expect(smu.lastError == nil)
    }

    @Test func biosTakeoverOnlyWritesPowerLimits() async throws {
        let helper = Helper { _ in .init(status: 0, text: "") }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var bios = profile
        bios.biosCoTakeover = true
        try await smu.applyProfile(bios)

        #expect(helper.calls.count == 1)
        #expect(smu.applied == bios)
    }

    @Test func readinessIsRecheckedBetweenPowerAndCurveWrites() async {
        let helper = Helper { _ in .init(status: 0, text: "") }
        let smu = SmuController(prepareWrite: {
            if !helper.calls.isEmpty { throw IPCError.unavailable("CPU tuning paused") }
        }, runHelper: { helper.run($0) })

        await #expect(throws: IPCError.self) { try await smu.applyProfile(profile) }
        #expect(helper.calls.count == 1)
        #expect(smu.appliedLimits == CpuPowerLimits(profile))
        #expect(smu.applied == nil)
    }

    @Test func readbackReturnsIndependentFirmwareStatusesWithoutChangingAppliedTuning() async throws {
        let rows = (0..<16).map { slot in
            "{\"ccd\":\(slot / 8),\"core\":\(slot % 8),\"status\":1,\"raw\":4294967281}"
        }
        let payload = "{\"cores\":[\(rows.joined(separator: ","))],\"boost\":{\"status\":254,\"raw\":0}}"
        let helper = Helper { arguments in
            .init(status: 0, text: arguments == ["--thinkbook-cpu-tuning-status"] ? payload : "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        try await smu.applyProfile(profile)
        let readback = try await smu.readTuning()

        #expect(readback.hasExpectedCoreLayout)
        #expect(readback.cores.last?.ccd == 1)
        #expect(readback.cores.last?.raw == UInt32(bitPattern: -15))
        #expect(readback.boost.status == 254)
        #expect(smu.tuningSupport.perCcd == .readable)
        #expect(smu.tuningSupport.fmax == .unsupported)
        #expect(smu.applied == profile)
        #expect(smu.applyCount == 1)
        #expect(!smu.isBusy)
    }

    @Test func rejectsReadbackWithMissingSelectors() async {
        let helper = Helper { _ in .init(status: 0, text: #"{"cores":[],"boost":{"status":1,"raw":5400}}"#) }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })

        await #expect(throws: IPCError.self) { _ = try await smu.readTuning() }
        #expect(!smu.isBusy)
        #expect(smu.appliedLimits == nil)
        #expect(smu.applyCount == 0)
    }

    @Test func firmwareFmaxReadbackIsPublishedWithNoSavedOverride() async throws {
        let rows = (0..<16).map { slot in
            "{\"ccd\":\(slot / 8),\"core\":\(slot % 8),\"status\":1,\"raw\":0}"
        }
        let payload = "{\"cores\":[\(rows.joined(separator: ","))],\"boost\":{\"status\":1,\"raw\":5450}}"
        let helper = Helper { _ in .init(status: 0, text: payload) }
        let boost = SmuBoostLimit(load: { nil }, save: { _ in }, bootID: { "fixture" })
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) }, boostLimit: boost)

        try await smu.setBoostLimit(nil)
        _ = try await smu.readTuning()

        #expect(smu.boostStatus == .init(capMHz: 5450))
        #expect(smu.tuningSupport.fmax == .readable)
        #expect(helper.calls == [["--thinkbook-cpu-tuning-status"]])
    }

    @Test func trialCancellationVerifiesReturnToAllCore() async throws {
        let helper = Helper { arguments in
            let needsVerification = arguments.first?.hasPrefix("--thinkbook-set-") == true
            return .init(status: 0, text: needsVerification ? "Verified Curve Optimizer offsets\n" : "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var candidate = profile
        candidate.ccdOffsets = .init(ccd0: -14, ccd1: -15)

        try await smu.beginTrial(profileID: "eco", candidate: candidate, previous: profile)
        #expect(smu.trial?.candidate == candidate)
        #expect(smu.applied == candidate)
        #expect(helper.calls.last == ["--thinkbook-set-ccd-co=-14,-15"])

        smu.cancelTrial()
        await withCheckedContinuation { done in smu.afterQueuedWrites { done.resume() } }

        #expect(smu.trial == nil)
        #expect(!smu.trialOwnsSmu)
        #expect(smu.applied == profile)
        #expect(helper.calls.last == ["--thinkbook-set-verified-all-co=-15"])
    }

    @Test func ccdTrialWithoutVerifiedReadbackRollsBack() async {
        let helper = Helper { arguments in
            if arguments == ["--thinkbook-set-verified-all-co=-15"] {
                return .init(status: 0, text: "Verified Curve Optimizer offsets\n")
            }
            return .init(status: 0, text: "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var candidate = profile
        candidate.ccdOffsets = .init(ccd0: -14, ccd1: -15)

        await #expect(throws: IPCError.self) {
            try await smu.beginTrial(profileID: "eco", candidate: candidate, previous: profile)
        }

        #expect(smu.trial == nil)
        #expect(smu.applied == profile)
        #expect(helper.calls.last == ["--thinkbook-set-verified-all-co=-15"])
    }

    @Test func savedProfileUsesConservativeFallbackAndSkipsRepeatedUnsupportedWrites() async throws {
        let helper = Helper { args in
            if args.first?.hasPrefix("--thinkbook-set-ccd-co=") == true {
                return .init(status: 6, text: "Curve Optimizer verification failed. Original offsets restored.\n")
            }
            return .init(status: 0, text: "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var tuning = profile
        tuning.ccdOffsets = .init(ccd0: -18, ccd1: -12)

        try await smu.applyProfile(tuning, allowCurveFallback: true)
        #expect(smu.tuningSupport.perCcd == .unsupported)
        #expect(smu.appliedLimits == CpuPowerLimits(tuning))
        #expect(smu.applied?.coAll == -12)
        #expect(smu.applied?.ccdOffsets == nil)
        #expect(smu.tuningSupport.allCoreFallbackCO == -12)
        #expect(smu.tuningSupport.limitsError == nil)
        #expect(smu.tuningSupport.curveError != nil)
        #expect(helper.calls.last == ["--set-coall=0xFFFF4"])

        try await smu.applyProfile(tuning, allowCurveFallback: true)
        #expect(helper.calls.count { $0.first?.hasPrefix("--thinkbook-set-ccd-co=") == true } == 1)
        #expect(smu.failureCount == 1)
        #expect(!smu.cooperativeBackoff(now: monotonicNow()))

        // A direct request retries the capability and cannot report a fallback as a trial candidate.
        await #expect(throws: IPCError.self) { try await smu.applyProfile(tuning) }
        #expect(helper.calls.count { $0.first?.hasPrefix("--thinkbook-set-ccd-co=") == true } == 2)
    }

    @Test func perCcdFallbackFailureLeavesAcknowledgedBasicLimits() async throws {
        let helper = Helper { args in
            switch args.first {
            case "--thinkbook-set-ccd-co=-18,-12":
                return .init(status: 4, text: "Curve Optimizer verification failed. Original offsets restored.\n")
            case "--set-coall=0xFFFF4":
                return .init(status: 255, text: "set_coall is rejected by SMU\n")
            default:
                return .init(status: 0, text: "")
            }
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var tuning = profile
        tuning.ccdOffsets = .init(ccd0: -18, ccd1: -12)

        await #expect(throws: IPCError.self) {
            try await smu.applyProfile(tuning, allowCurveFallback: true)
        }
        #expect(smu.appliedLimits == CpuPowerLimits(tuning))
        #expect(smu.applied == nil)
        #expect(smu.tuningSupport.allCoreFallbackCO == nil)
        #expect(smu.tuningSupport.perCcd == .unknown)
        #expect(smu.tuningSupport.curveError?.contains("set_coall is rejected by SMU") == true)
    }

    @Test func actualCcdWriteVerifiesCapabilityButANoOpOnlyConfirmsReadback() async throws {
        let helper = Helper { args in
            if args == ["--thinkbook-set-ccd-co=-15,-15"] {
                return .init(status: 0, text: "Verified Curve Optimizer offsets\n")
            }
            if args == ["--thinkbook-set-ccd-co=-14,-15"] {
                return .init(status: 0, text: "Verified per-CCD write\nVerified Curve Optimizer offsets\n")
            }
            return .init(status: 0, text: "")
        }
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) })
        var tuning = profile
        tuning.ccdOffsets = .init(ccd0: -15, ccd1: -15)
        try await smu.applyProfile(tuning)
        #expect(smu.tuningSupport.perCcd == .readable)
        tuning.ccdOffsets?.ccd0 = -14
        try await smu.applyProfile(tuning)
        #expect(smu.tuningSupport.perCcd == .verified)
    }

    @Test func fmaxRefusalIsTrackedIndependentlyOfConfirmedPowerAndCurve() async throws {
        let helper = Helper { args in
            switch args.first {
            case "--thinkbook-read-fmax": .init(status: 0, text: "Verified Fmax 5450 MHz\n")
            case "--thinkbook-set-fmax=5000": .init(status: 6, text: "Fmax verification failed. Original limit restored.\n")
            case "--thinkbook-set-fmax=5100": .init(status: 0, text: "Verified Fmax write\nVerified Fmax 5100 MHz\n")
            default: .init(status: 0, text: "")
            }
        }
        let boost = SmuBoostLimit(load: { nil }, save: { _ in }, bootID: { "fixture" })
        let smu = SmuController(prepareWrite: {}, runHelper: { helper.run($0) }, boostLimit: boost)

        try await smu.applyProfile(profile)
        await #expect(throws: IPCError.self) { try await smu.setBoostLimit(5000) }
        #expect(smu.tuningSupport.fmax == .unsupported)
        #expect(smu.boostStatus?.error != nil)
        #expect(smu.applied == profile)
        #expect(smu.tuningSupport.limitsError == nil)
        #expect(smu.tuningSupport.curveError == nil)

        try await smu.setBoostLimit(5100)
        #expect(smu.tuningSupport.fmax == .verified)
        #expect(smu.boostStatus?.capMHz == 5100)
    }

    private final class Helper: @unchecked Sendable {
        private let lock = NSLock()
        private var arguments: [[String]] = []
        private let respond: @Sendable ([String]) -> HelperOutput

        init(_ respond: @escaping @Sendable ([String]) -> HelperOutput) { self.respond = respond }

        var calls: [[String]] { lock.withLock { arguments } }

        func run(_ args: [String]) -> HelperOutput {
            lock.withLock { arguments.append(args) }
            return respond(args)
        }
    }
}
