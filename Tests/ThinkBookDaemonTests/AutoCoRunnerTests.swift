import Foundation
import ThinkBookShared
import Testing
@testable import thinkbook_controld

@MainActor
@Suite struct AutoCoRunnerTests {
    private let stable = CpuTuningConfig(stapmW: 40, slowW: 50, fastW: 60, tctlC: 78, coAll: -14,
                                        ccdOffsets: .init(ccd0: -14, ccd1: -16))

    @Test func journalsEachCandidateRetestsRegressionsAndRestoresBeforePublishingResult() async throws {
        let fixture = Fixture(scores: [1000, 1040, 910, 940, 1000, 910, 1010, 1030, 1040, 1050, 1060])
        let smu = SmuController(prepareWrite: {}, runHelper: { fixture.write($0) })
        let runner = fixture.runner(smu: smu)

        try await runner.start(.quick, tuning: stable)
        try await untilIdle(runner)

        let writes = fixture.writes
        #expect(writes.map(\.option) == [
            "--thinkbook-set-ccd-co=0,0", "--thinkbook-set-ccd-co=-10,0", "--thinkbook-set-ccd-co=-15,0",
            "--thinkbook-set-ccd-co=0,0", "--thinkbook-set-ccd-co=0,-10", "--thinkbook-set-ccd-co=0,-15",
            "--thinkbook-set-ccd-co=0,-18", "--thinkbook-set-ccd-co=0,-20", "--thinkbook-set-ccd-co=0,-22",
            "--thinkbook-set-ccd-co=-14,-16",
        ])
        #expect(writes.map { $0.state.candidateCO } == [nil, -10, -15, nil, -10, -15, -18, -20, -22, -22])
        #expect(writes.prefix(3).allSatisfy { $0.state.ccd == .ccd0 })
        #expect(writes.dropFirst(3).allSatisfy { $0.state.ccd == .ccd1 && $0.state.status == .running })
        #expect(fixture.remainingScores == 0)
        #expect(runner.state.completedCcd0?.failedCO == -15)
        #expect(runner.state.recommendedCcdOffsets == .init(ccd0: -8, ccd1: -20))
        #expect(runner.state.status == .completed)
        #expect(fixture.state == runner.state)
        #expect(smu.applied == stable)
    }

    @Test func fullTuningSuiteRunsCombinedVerifyFmaxSweepAndRestoresOriginalTuningAndBoost() async throws {
        // CCD0 baseline + 5 steps (rising), CCD1 baseline + 5 steps (flattens at -22),
        // then combinedVerify, then 1 profile (smart) x 5 Fmax points (with 4750 skipped by firmware error).
        let scores: [Double] = [
            1000, 1010, 1020, 1030, 1040, 1050, // CCD0 -> recommends -20
            1000, 1010, 1015, 1020, 1025, 1025.5, // CCD1 flattens -> recommends -18
            1045, // combinedVerify
            910, 964, 967, 966, // fmaxAllCore for 4500, 5000, 5250, 5450 (4750 skipped)
        ]
        let fixture = Fixture(scores: scores, rejectBoostMHz: [4750])
        var active = ScenarioProfile.smart
        active.cpuTuning?.ccdOffsets = .init(ccd0: -14, ccd1: -16)
        active.cpuTuning?.boostLimitMHz = 5000
        let smu = SmuController(
            prepareWrite: {},
            runHelper: { fixture.write($0) },
            boostLimit: .init(load: { nil }, save: { _ in }, bootID: { "boot" })
        )
        let runner = fixture.runner(smu: smu)

        try await runner.start(.quick, tuning: active.cpuTuning!, profiles: [active],
                               includeFmax: true, includeCombinedVerify: true)
        try await untilIdle(runner)

        #expect(runner.state.status == .completed)
        #expect(runner.state.recommendedCcdOffsets == .init(ccd0: -20, ccd1: -18))
        #expect(runner.state.combinedResult != nil)
        #expect(runner.state.profileRecommendations.count == 1)
        let rec = try #require(runner.state.profileRecommendations.first)
        #expect(rec.profileID == "smart")
        #expect(rec.fmaxPoints.map(\.mhz) == [4500, 5000, 5250, 5450])
        #expect(fixture.lastBoostWritten == 5000)
        #expect(smu.boostStatus?.capMHz == 5000)
        #expect(smu.applied?.ccdOffsets == active.cpuTuning?.ccdOffsets)
        #expect(smu.appliedLimits == CpuPowerLimits(active.cpuTuning!))
    }

    @Test func shutdownCancelDuringFmaxSweepDoesNotOverwriteRestoredFirmwareBoost() async throws {
        let gate = DispatchSemaphore(value: 0)
        let fixture = Fixture(scores: [1000, 1010, 1020, 1030, 1040, 1050])
        let boostLimit = SmuBoostLimit(load: { fixture.loadBoostJournal() },
                                       save: { fixture.saveBoostJournal($0) }, bootID: { "boot" })
        var active = ScenarioProfile.smart
        active.cpuTuning?.boostLimitMHz = 5000
        let smu = SmuController(prepareWrite: {}, runHelper: { fixture.write($0) }, boostLimit: boostLimit)
        let runner = fixture.runner(smu: smu, runBenchmark: { benchmark, cancellation in
            switch benchmark {
            case .pulse:
                return 1000
            case .allCore:
                return 1020
            case .combinedVerify:
                return 1020
            case .fmaxSingleCore:
                _ = gate.wait(timeout: .now() + 2)
                return cancellation.cancelled ? nil : 1000
            case .fmaxAllCore:
                return 1000
            }
        })
        defer { gate.signal() }

        try await runner.start(.quick, tuning: active.cpuTuning!, profiles: [active],
                               includeFmax: true, includeCombinedVerify: false)
        let deadline = monotonicNow() + 2
        while runner.state.phase != .fmaxSweep || fixture.boostWrites.isEmpty {
            guard monotonicNow() < deadline else { throw IPCError.unavailable("Did not enter fmaxSweep") }
            try await Task.sleep(for: .milliseconds(1))
        }

        // Mimic ControlDaemon.shutdown(): cancel without profile boost restore, then restore firmware boost.
        runner.cancel(reason: "The daemon stopped during the probe.", immediateRestore: true, restoreBoost: false)
        smu.restoreBoostOnShutdown()
        gate.signal()
        try await untilIdle(runner)
        await withCheckedContinuation { done in smu.afterQueuedWrites { done.resume() } }

        #expect(runner.state.status == .aborted)
        #expect(fixture.lastBoostWritten == 5450)
        #expect(fixture.boostWrites.last == 5450)
    }

    @Test func lostFanLeaseCancelsTheProbeAndRestoresTheProfile() async throws {
        let fixture = Fixture(scores: [])
        let gate = DispatchSemaphore(value: 0)
        let smu = SmuController(prepareWrite: {}, runHelper: { fixture.write($0) })
        let runner = fixture.runner(smu: smu, runBenchmark: { _, cancellation in
            _ = gate.wait(timeout: .now() + 2)
            return cancellation.cancelled ? nil : 1000
        })
        defer { gate.signal() }

        try await runner.start(.quick, tuning: stable)
        let sample = TelemetrySnapshot(profileID: "office", observeOnly: false)
        runner.update(telemetry: sample, ownsFanLease: false, now: monotonicNow())
        try await untilIdle(runner)

        #expect(runner.state.status == .aborted)
        #expect(runner.state.recommendedCcdOffsets == nil)
        #expect(smu.applied == stable)
        #expect(fixture.writes.map(\.option) == ["--thinkbook-set-ccd-co=0,0", "--thinkbook-set-ccd-co=-14,-16"])
    }

    @Test func sameBootRestartRestoresBothCcdsToZeroBeforePublishingAbort() async throws {
        var interrupted = AutoCoStateMachine()
        _ = interrupted.start(.quick, bootID: "boot", perCcd: true)
        interrupted.passBaseline(.init(co: 0, allCoreScore: 1000))
        let fixture = Fixture(scores: [], state: interrupted.state)
        let smu = SmuController(prepareWrite: {}, runHelper: { fixture.write($0) })
        let runner = fixture.runner(smu: smu)

        runner.reconcileAtStartup(stable: stable)
        try await untilIdle(runner)

        #expect(fixture.writes.map(\.option) == ["--thinkbook-set-verified-all-co=0"])
        #expect(fixture.writes.first?.state.status == .running)
        #expect(fixture.state.status == .aborted)
        #expect(fixture.state.holdCOAtZero)
        #expect(smu.applied?.coAll == 0)
        #expect(smu.applied?.ccdOffsets == nil)
    }

    private func untilIdle(_ runner: AutoCoRunner) async throws {
        let deadline = monotonicNow() + 3
        while runner.isBusy {
            guard monotonicNow() < deadline else { throw IPCError.unavailable("Auto-CO test did not finish") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    private final class Fixture: @unchecked Sendable {
        struct Write {
            let option: String
            let state: AutoCoProbeState
        }

        private let lock = NSLock()
        private var journal: AutoCoProbeState
        private var commands: [Write] = []
        private var scores: [Double]
        private let rejectBoostMHz: Set<Int>
        private var boostMHz: Int = 5450
        private var boostHistory: [Int] = []
        private var boostJournal: SmuBoostLimit.Journal?

        init(scores: [Double], state: AutoCoProbeState = .init(), rejectBoostMHz: Set<Int> = []) {
            self.scores = scores
            journal = state
            self.rejectBoostMHz = rejectBoostMHz
        }

        func loadBoostJournal() -> SmuBoostLimit.Journal? { lock.withLock { boostJournal } }
        func saveBoostJournal(_ entry: SmuBoostLimit.Journal) { lock.withLock { boostJournal = entry } }

        var state: AutoCoProbeState { lock.withLock { journal } }
        var writes: [Write] { lock.withLock { commands } }
        var remainingScores: Int { lock.withLock { scores.count } }
        var lastBoostWritten: Int { lock.withLock { boostMHz } }
        var boostWrites: [Int] { lock.withLock { boostHistory } }

        @MainActor
        func runner(smu: SmuController, runBenchmark: (@Sendable (CoBenchmark, BenchmarkCancellation) -> Double?)? = nil)
            -> AutoCoRunner {
            AutoCoRunner(smu: smu, bootID: "boot", recovered: (state, nil), persistState: { state in
                self.lock.withLock { self.journal = state }
            }, runBenchmark: runBenchmark ?? { benchmark, _ in self.score(benchmark) })
        }

        func write(_ args: [String]) -> HelperOutput {
            guard let option = args.first else { return .init(status: 0, text: "") }
            if option == "--thinkbook-read-fmax" {
                return .init(status: 0, text: "Verified Fmax 5450 MHz\n")
            }
            if option.hasPrefix("--thinkbook-set-fmax="),
               let mhz = Int(option.dropFirst("--thinkbook-set-fmax=".count)) {
                if rejectBoostMHz.contains(mhz) {
                    return .init(status: 1, text: "Fmax readback mismatch\n")
                }
                lock.withLock {
                    boostMHz = mhz
                    boostHistory.append(mhz)
                }
                return .init(status: 0, text: "Verified Fmax write\nVerified Fmax \(mhz) MHz\n")
            }
            guard option.hasPrefix("--thinkbook-set-") else { return .init(status: 0, text: "") }
            lock.withLock { commands.append(.init(option: option, state: journal)) }
            return .init(status: 0, text: "Verified Curve Optimizer offsets\n")
        }

        private func score(_ benchmark: CoBenchmark) -> Double? {
            switch benchmark {
            case .pulse, .fmaxSingleCore:
                return 1000
            case .allCore, .combinedVerify, .fmaxAllCore:
                return lock.withLock { scores.isEmpty ? nil : scores.removeFirst() }
            }
        }
    }
}
