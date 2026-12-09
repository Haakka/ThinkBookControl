import Foundation
import SQLite3
import Testing
import ThinkBookAppCore
import ThinkBookShared

private final class HistoryFixture {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    var url: URL { dir.appending(path: "history.db") }
    deinit { try? FileManager.default.removeItem(at: dir) }

    func open() throws -> HistoryDatabase { try HistoryDatabase(url: url) }
}

private func date(_ seconds: Int) -> Date { Date(timeIntervalSince1970: Double(seconds)) }

private func input(_ time: Int, pressure: String? = nil,
                   _ configure: (inout TelemetrySnapshot) -> Void = { _ in }) -> HistoryIngestInput {
    var s = TelemetrySnapshot(timestamp: date(time), profileID: "smart", observeOnly: true)
    configure(&s)
    return .init(timestamp: s.timestamp, snapshot: s, cpuUtilPct: 30, memUsedMB: 512, memPressure: pressure,
                 diskRWMbps: 4, netRWMbps: 8)
}

private func process(_ rank: Int) -> HistoryProcessSnapshotRecord {
    .init(rank: rank, pid: Int32(rank + 100), name: "进程 \(rank)", cpuPct: 10.5, memMB: 200, gpuUtilPct: 12)
}

private actor CaptureCounter {
    var calls = 0
    func capture() -> [HistoryProcessSnapshotRecord] {
        calls += 1
        return (1...7).reversed().map(process)
    }
}

struct HistoryDatabaseTests {
    @Test func databasePragmas() throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        #expect(db.pragmaString("journal_mode") == "wal")
        #expect(db.pragmaString("foreign_keys") == "1")
        #expect(db.pragmaString("auto_vacuum") == "2")
        #expect(db.pragmaString("synchronous") == "1")
        #expect(db.pragmaString("busy_timeout") == "3000")
    }

    @Test func aggregatesAndFlushesAfterThirtySeconds() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let recorder = HistoryRecorder(database: db)
        for t in 0..<30 {
            await recorder.ingest(input(t) {
                $0.ecCpuC = t % 5 == 0 ? nil : Double(t)
                $0.gpuPState = t == 2 ? "P2" : nil
                $0.nvrmGpuC = 60
                $0.effectiveGpuC = 62
                $0.gpuMemoryC = 55
                $0.cpuPackagePowerW = 25
                $0.gpuPowerW = 30
                $0.gpuUtilPct = t
                $0.fan1RPM = 2000 + t
            })
        }
        #expect(try db.query(from: 0, to: 30) == .empty)
        await recorder.ingest(input(30))
        let result = try db.query(from: 0, to: 30)
        #expect(result.samples.map(\.ts) == [0, 5, 10, 15, 20, 25])
        #expect(result.samples.first == HistorySampleRecord(
            ts: 0, cpuC: 2.5, gpuC: 62, gpuMemC: 55, cpuW: 25, gpuW: 30, fan1RPM: 2002,
            cpuUtilPct: 30, gpuUtilPct: 2, gpuPState: "P2", memUsedMB: 512, diskRWMbps: 4, netRWMbps: 8,
            profileID: "smart", coopRegime: TelemetrySnapshot(profileID: "smart", observeOnly: true).cooperative.regime.rawValue,
            powerSource: "unknown"
        ))
        // Time also triggers a batch when fewer than six buckets have arrived.
        await recorder.ingest(input(61))
        #expect(try db.query(from: 30, to: 61).samples.map(\.ts) == [30])
    }

    @Test func anomalyFlushesAndCapturesTopFive() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let counter = CaptureCounter()
        let recorder = HistoryRecorder(database: db, snapshotProvider: { await counter.capture() })
        await recorder.ingest(input(0) { $0.ecCpuC = 40 })
        await recorder.ingest(input(1) { $0.ecCpuC = 60; $0.thermalFuseActive = true })
        let immediate = try db.query(from: 0, to: 1)
        #expect(immediate.samples.first?.cpuC == 50)
        let event = try #require(immediate.events.first)
        #expect(event.ts == 1 && event.kind == .thermalFuse && event.severity == .critical)
        #expect(event.snapshots == (1...5).map(process))
        await recorder.ingest(input(2) { $0.ecCpuC = 80 })
        await recorder.ingest(input(3) { $0.thermalFuseActive = true })
        let later = try await recorder.query(from: date(0), to: date(3))
        #expect(later.samples.first?.cpuC == 60)
        #expect(later.events.count == 1)
        await recorder.ingest(input(120))
        await recorder.ingest(input(121) { $0.thermalFuseActive = true })
        #expect(try db.query(from: 0, to: 121).events.map(\.ts) == [121, 1])
        #expect(await counter.calls == 2)
    }

    @Test func throttleTemperatureFanFaultAndMemoryTriggers() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let counter = CaptureCounter()
        let recorder = HistoryRecorder(database: db, preferences: .init(captureProcessSnapshots: false),
                                       snapshotProvider: { await counter.capture() })
        await recorder.ingest(input(0) { $0.ecCpuC = 91; $0.gpuThrottleReasons = 0x10 })
        await recorder.ingest(input(1) { $0.effectiveGpuC = 70; $0.ecGpuC = 90 })
        for t in 2...4 {
            await recorder.ingest(input(t, pressure: t == 4 ? "  WARN " : nil) {
                $0.ecGpuC = 84
                $0.gpuThrottleReasons = 0x80
                $0.faultLatched = "sensor A"
                $0.fan2RPM = 4800
            })
        }
        var events = try db.query(from: 0, to: 4).events
        #expect(events.map(\.kind) == [.memPressure, .highTempSpike, .fanSpike, .gpuThrottle, .faultLatch])
        #expect(events.map(\.ts) == [4, 4, 2, 2, 2])
        await recorder.ingest(input(122, pressure: "warning") {
            $0.faultLatched = "sensor B"
            $0.gpuThrottleReasons = 0x04
        })
        await recorder.ingest(input(184, pressure: "CRITICAL") { $0.fan1RPM = 5000 })
        events = try db.query(from: 122, to: 184).events
        #expect(events.map(\.kind) == [.memPressure, .fanSpike, .gpuThrottle, .faultLatch])
        #expect(events.first?.severity == .critical)
        #expect(events.last?.detail == "sensor B")
        #expect(events.allSatisfy { $0.snapshots.isEmpty })
        #expect(await counter.calls == 0)
    }

    @Test func infoTransitionsUseEstablishedBaselines() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let counter = CaptureCounter()
        let recorder = HistoryRecorder(database: db, snapshotProvider: { await counter.capture() })
        await recorder.ingest(input(0) { $0.powerSource = .ac; $0.cooperative.regime = .idle })
        await recorder.ingest(input(1) { $0.powerSource = .unknown; $0.cooperative.regime = .idle })
        for t in 2...3 {
            await recorder.ingest(input(t) {
                $0.profileID = "beast"
                $0.cooperative.regime = .gpuHeavy
                $0.powerSource = .battery
            })
        }
        let result = try db.query(from: 0, to: 3)
        #expect(result.samples.isEmpty)
        #expect(result.events.map(\.kind) == [.powerSwitch, .coopShift, .profileSwitch])
        #expect(result.events.allSatisfy { $0.ts == 2 && $0.severity == .info && $0.snapshots.isEmpty })
        #expect(await counter.calls == 0)
    }

    @Test func downsamplingKeepsExactRawSummaryAndLastAvailableStrings() throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        try db.insertSamples([
            .init(ts: 9, cpuC: 110),
            .init(ts: 10, cpuC: 90, cpuW: 20, gpuW: 40, fan1RPM: 1000, fan2RPM: 3000, gpuPState: "P1"),
            .init(ts: 15, cpuC: 50, gpuC: 84, gpuW: 10, fan2RPM: 4000, memPressure: "warn", profileID: "eco"),
            .init(ts: 20), .init(ts: 25, gpuC: 64, cpuW: 20)
        ])
        try db.insertEvent(ts: 25, kind: .fanSpike, severity: .warning, title: "告警", detail: "", snapshots: [])
        let result = try db.query(from: 10, to: 25, maxPoints: 2)
        #expect(result.stats == .init(sampleCount: 4, maxCpuC: 90, maxGpuC: 84, avgTotalPowerW: 30,
                                      avgFanRPM: 3000, eventCount: 1))
        #expect(result.samples.map(\.ts) == [10, 20])
        #expect(result.samples[0].cpuC == 70 && result.samples[0].gpuPState == "P1")
        #expect(result.samples[0].memPressure == "warn" && result.samples[0].profileID == "eco")
        #expect(result.samples[1].cpuC == nil)
        let zero = try db.query(from: 10, to: 25, maxPoints: 0)
        #expect(zero.samples.isEmpty && zero.stats == result.stats)
    }

    @Test func retentionPrunesSnapshotsAndReclaimsPages() throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let day: Int64 = 86400
        try db.insertSamples((0..<800).map { .init(ts: Int64($0), profileID: String(repeating: "a", count: 1024)) })
        try db.insertSamples([.init(ts: 93 * day)])
        for t in [10 * day - 1, 10 * day] {
            try db.insertEvent(ts: t, kind: .fanSpike, severity: .warning, title: "", detail: "", snapshots: [process(1)])
        }
        let pagesBefore = try #require(db.pragmaString("page_count").flatMap(Int.init))
        try db.prune(olderThanDays: 7, now: date(100 * 86400))
        let result = try db.query(from: 0, to: 100 * day)
        #expect(result.samples.map(\.ts) == [93 * day])
        #expect(result.events.map(\.ts) == [10 * day])
        #expect(result.events.first?.snapshots == [process(1)])
        let pagesAfter = try #require(db.pragmaString("page_count").flatMap(Int.init))
        #expect(pagesAfter < pagesBefore)
        #expect(db.pragmaString("foreign_key_check") == nil)
    }

    @Test func reopenAndAtomicEventInsertion() throws {
        let fixture = HistoryFixture()
        let sample = HistorySampleRecord(ts: 42, cpuC: 80, gpuPState: "P0", profileID: "保存")
        do {
            let db = try fixture.open()
            try db.insertSamples([.init(ts: 42), sample])
            #expect(throws: (any Error).self) {
                try db.insertEvent(ts: 42, kind: .fanSpike, severity: .warning, title: "", detail: "",
                                   snapshots: [process(1), process(1)])
            }
            try db.insertEvent(ts: 42, kind: .fanSpike, severity: .warning, title: "", detail: "",
                               snapshots: [process(2), process(1)])
        }
        let result = try fixture.open().query(from: 42, to: 42)
        #expect(result.samples == [sample])
        #expect(result.events.count == 1)
        #expect(result.events.first?.snapshots == [process(1), process(2)])
    }

    @Test func exportsAndClearIncludeOpenBucket() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let recorder = HistoryRecorder(database: db)
        await recorder.ingest(input(0) { $0.profileID = "a,\"b\"\r\n模式"; $0.ecCpuC = 45 })
        let csv = fixture.dir.appending(path: "out.csv")
        try await recorder.exportCSV(from: date(0), to: date(10), to: csv)
        let text = try String(contentsOf: csv, encoding: .utf8)
        #expect(text.hasPrefix("ts,cpu_c,gpu_c,gpu_mem_c,"))
        #expect(text.contains("\"a,\"\"b\"\"\r\n模式\""))
        #expect(text.hasSuffix("\r\n"))
        await recorder.ingest(input(5))
        let json = fixture.dir.appending(path: "out.json")
        try await recorder.exportJSON(from: date(0), to: date(5), to: json)
        let data = try Data(contentsOf: json)
        let result = try JSONDecoder().decode(HistoryQueryResult.self, from: data)
        #expect(result.samples.map(\.ts) == [0, 5])
        #expect(result.events.map(\.kind) == [.profileSwitch])
        #expect(result.stats == (try db.query(from: 0, to: 5)).stats)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let exported = try #require(object["exportedAt"] as? String)
        #expect(ISO8601DateFormatter().date(from: exported) != nil)
        #expect(object["from"] as? String == "1970-01-01T00:00:00Z")
        #expect(object["to"] as? String == "1970-01-01T00:00:05Z")
        let size = try ["", "-shm", "-wal"].reduce(UInt64(0)) { sum, suffix in
            let attrs = try FileManager.default.attributesOfItem(atPath: fixture.url.path + suffix)
            return sum + ((attrs[.size] as? NSNumber)?.uint64Value ?? 0)
        }
        #expect(await recorder.databaseSizeBytes() == size)
        await recorder.ingest(input(10))
        try await recorder.clearAll()
        #expect(try await recorder.query(from: date(0), to: date(10)) == .empty)
    }

    @Test func disablingFlushesAndSuspendsRecording() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let recorder = HistoryRecorder(database: db)
        await recorder.ingest(input(0))
        await recorder.ingest(input(5))
        await recorder.updatePreferences(.init(enabled: false))
        await recorder.ingest(input(10) { $0.thermalFuseActive = true })
        let result = try db.query(from: 0, to: 10)
        #expect(result.samples.map(\.ts) == [0, 5])
        #expect(result.events.isEmpty)
    }

    @Test func batchSizeAndHourlyPruneOperateIndependentlyOfFlushTimer() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let recorder = HistoryRecorder(database: db, flushIntervalSeconds: 10_000)
        let start = 100 * 86400
        await recorder.ingest(input(start))
        let stale = Int64(start - 7 * 86400 - 1)
        try db.insertSamples([.init(ts: stale)])
        for t in 1...6 { await recorder.ingest(input(start + 5 * t)) }
        #expect(try db.query(from: Int64(start), to: .max).samples.count == 6)
        await recorder.ingest(input(start + 3599))
        #expect(try db.query(from: stale, to: stale).samples.count == 1)
        await recorder.ingest(input(start + 3600))
        #expect(try db.query(from: stale, to: stale) == .empty)
    }

    @Test func failedWritesRollbackAndRecorderRetries() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        var connection: OpaquePointer?
        try #require(sqlite3_open(fixture.url.path, &connection) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        let block = """
            CREATE TRIGGER sample_failure BEFORE INSERT ON telemetry_5s WHEN NEW.ts = 5
            BEGIN SELECT RAISE(ABORT, 'sample failure'); END;
            CREATE TRIGGER event_failure BEFORE INSERT ON events
            BEGIN SELECT RAISE(ABORT, 'event failure'); END;
            """
        try #require(sqlite3_exec(connection, block, nil, nil, nil) == SQLITE_OK)
        #expect(throws: (any Error).self) {
            try db.insertSamples([.init(ts: 0), .init(ts: 5)])
        }
        #expect(try db.query(from: 0, to: 5) == .empty)
        let recorder = HistoryRecorder(database: db, snapshotProvider: { [process(1)] })
        await recorder.ingest(input(0))
        await recorder.ingest(input(5) { $0.thermalFuseActive = true })
        #expect(try db.query(from: 0, to: 5) == .empty)
        try #require(sqlite3_exec(connection, "DROP TRIGGER sample_failure; DROP TRIGGER event_failure",
                                  nil, nil, nil) == SQLITE_OK)
        let result = try await recorder.query(from: date(0), to: date(5))
        #expect(result.samples.map(\.ts) == [0, 5])
        #expect(result.events.map(\.kind) == [.thermalFuse])
        #expect(result.events.first?.snapshots == [process(1)])
    }

    @Test func clearingDuringProcessCaptureDiscardsInFlightEvent() async throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let recorder = HistoryRecorder(database: db) {
            started.continuation.finish()
            for await _ in resume.stream {}
            return [process(1)]
        }
        async let ingest: Void = recorder.ingest(input(0) { $0.thermalFuseActive = true })
        for await _ in started.stream {}
        try await recorder.clearAll()
        resume.continuation.finish()
        await ingest
        #expect(try await recorder.query(from: date(0), to: date(5)) == .empty)
    }

    @Test func bulkInsertOneThousandRows() throws {
        let fixture = HistoryFixture()
        let db = try fixture.open()
        let rows = (0..<1000).map { HistorySampleRecord(ts: Int64($0 * 5), cpuC: Double($0 % 80), fan1RPM: 2000) }
        let elapsed = try ContinuousClock().measure { try db.insertSamples(rows) }
        print("History bulk insert (1000 samples): \(elapsed)")
        #expect(try db.query(from: 0, to: 4995, maxPoints: 1000).samples == rows)
    }
}
