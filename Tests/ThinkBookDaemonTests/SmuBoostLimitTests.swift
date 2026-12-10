import ThinkBookShared
import Testing
@testable import thinkbook_controld

@Suite struct SmuBoostLimitTests {
    @Test func recordsOriginalBeforeWriteAndRestoresAfterRestart() throws {
        let hardware = Fixture(initialMHz: 5450)
        let status = try hardware.controller().apply(5000, run: hardware.run)
        #expect(status == .init(capMHz: 5000, originalMHz: 5450))
        #expect(hardware.commands == ["--thinkbook-read-fmax", "--thinkbook-set-fmax=5000"])
        #expect(hardware.journal == .init(bootID: "boot", originalMHz: 5450))

        let restored = try hardware.controller().apply(nil, run: hardware.run)
        #expect(restored == .init(capMHz: 5450))
        #expect(hardware.mhz == 5450)
        #expect(hardware.commands.last == "--thinkbook-set-fmax=5450")
        #expect(hardware.journal?.originalMHz == nil)
    }

    @Test func refusesLimitAboveOriginalFirmwareValue() {
        let hardware = Fixture(initialMHz: 4800)
        #expect(throws: IPCError.self) { try hardware.controller().apply(5000, run: hardware.run) }
        #expect(hardware.commands == ["--thinkbook-read-fmax"])
        #expect(hardware.journal == nil)
        #expect(hardware.mhz == 4800)
    }

    @Test func leavesRecoveryRecordWhenRestoreReadbackDiffers() throws {
        let hardware = Fixture(initialMHz: 5450)
        _ = try hardware.controller().apply(5000, run: hardware.run)
        hardware.ignoredMHz = 5450

        #expect(throws: IPCError.self) { try hardware.controller().apply(nil, run: hardware.run) }
        #expect(hardware.mhz == 5000)
        #expect(hardware.journal?.originalMHz == 5450)
    }

    @Test func capturesFreshFirmwareBaselineAfterBootChanges() throws {
        let hardware = Fixture(initialMHz: 4800)
        hardware.journal = .init(bootID: "previous", originalMHz: 5450)
        let status = try hardware.controller().apply(4500, run: hardware.run)
        #expect(status == .init(capMHz: 4500, originalMHz: 4800))
        #expect(hardware.journal == .init(bootID: "boot", originalMHz: 4800))
    }

    // Each test calls its controller synchronously on one thread.
    private final class Fixture: @unchecked Sendable {
        var journal: SmuBoostLimit.Journal?
        var commands: [String] = []
        var mhz: Int
        var ignoredMHz: Int?

        init(initialMHz: Int) { mhz = initialMHz }

        func controller() -> SmuBoostLimit {
            .init(load: { self.journal }, save: { self.journal = $0 }, bootID: { "boot" })
        }

        func run(_ args: [String]) throws -> HelperOutput {
            let argument = try #require(args.first)
            commands.append(argument)
            if argument != "--thinkbook-read-fmax" {
                _ = try #require(journal?.originalMHz, "Save the original before writing the SMU")
                let requested = try #require(Int(argument.split(separator: "=").last ?? ""))
                if requested != ignoredMHz { mhz = requested }
            }
            return .init(status: 0, text: "Verified Fmax \(mhz) MHz\n")
        }
    }
}
