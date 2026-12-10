import Foundation
import ThinkBookShared

struct SmuBoostLimit: Sendable {
    struct Journal: Codable, Equatable, Sendable {
        let bootID: String
        let originalMHz: Int?
    }

    private static let journalPath = DaemonConfig.directory + "/fmax-restore.json"
    private static let firmwareRange = 3_000...CpuTuningConfig.boostLimitRange.upperBound
    let load: @Sendable () throws -> Journal?
    let save: @Sendable (Journal) throws -> Void
    let bootID: @Sendable () -> String?

    init(load: @escaping @Sendable () throws -> Journal? = {
        try AtomicJSONFile.load(Journal.self, from: Self.journalPath)
    }, save: @escaping @Sendable (Journal) throws -> Void = {
        try prepareConfigDirectory()
        try AtomicJSONFile.save($0, to: Self.journalPath)
    }, bootID: @escaping @Sendable () -> String? = { currentBootSessionID() }) {
        self.load = load
        self.save = save
        self.bootID = bootID
    }

    func apply(_ requested: Int?, run: ([String]) throws -> HelperOutput) throws -> CpuBoostStatus {
        let saved = try load()
        guard requested != nil || saved?.originalMHz != nil else { return .init() }
        guard let boot = bootID() else { throw IPCError.unavailable("Unable to identify the boot for Fmax recovery") }

        let original = saved?.bootID == boot ? saved?.originalMHz : nil
        if let original, !Self.firmwareRange.contains(original) {
            throw IPCError.unavailable("Invalid original Fmax in the recovery record")
        }

        if let requested {
            guard CpuTuningConfig.boostLimitRange.contains(requested) else {
                throw IPCError.invalidParameters("Fmax must be in 4000...5450 MHz")
            }
            let ceiling = try original ?? confirmedMHz(from: run(["--thinkbook-read-fmax"]))
            guard requested <= ceiling else { throw IPCError.invalidParameters("Fmax exceeds the original \(ceiling) MHz") }
            if original == nil {
                try save(.init(bootID: boot, originalMHz: ceiling))
            }
            try set(requested, run: run)
            return .init(capMHz: requested, originalMHz: ceiling)
        }

        if let original { try set(original, run: run) }
        // Clear the recovery record only after restoration has been confirmed or a new boot was identified.
        try save(.init(bootID: boot, originalMHz: nil))
        return .init(capMHz: original)
    }

    private func set(_ mhz: Int, run: ([String]) throws -> HelperOutput) throws {
        guard try confirmedMHz(from: run(["--thinkbook-set-fmax=\(mhz)"])) == mhz else {
            throw IPCError.unavailable("Fmax readback differs from the requested \(mhz) MHz")
        }
    }

    private func confirmedMHz(from output: HelperOutput) throws -> Int {
        let lines = output.text.split(whereSeparator: \.isNewline)
        guard output.status == 0 else {
            throw IPCError.unavailable(lines.last.map(String.init) ?? "RyzenAdj exited \(output.status)")
        }
        let prefix = "Verified Fmax ", suffix = " MHz"
        guard let line = lines.last, line.hasPrefix(prefix), line.hasSuffix(suffix),
              let mhz = Int(line.dropFirst(prefix.count).dropLast(suffix.count)), Self.firmwareRange.contains(mhz) else {
            throw IPCError.unavailable("RyzenAdj did not return a valid Fmax readback")
        }
        return mhz
    }
}
