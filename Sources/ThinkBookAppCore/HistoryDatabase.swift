import Foundation
import SQLite3

private struct HistorySQLError: LocalizedError {
    let errorDescription: String?
}

private final class Statement {
    let handle: OpaquePointer
    private let db: OpaquePointer

    init(_ db: OpaquePointer, _ sql: String) throws {
        self.db = db
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw HistorySQLError(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
        handle = stmt
    }

    deinit { sqlite3_finalize(handle) }

    private func check(_ code: Int32) throws {
        guard code == SQLITE_OK else {
            throw HistorySQLError(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
    }

    func bind(_ index: Int32, _ value: Int64) throws {
        try check(sqlite3_bind_int64(handle, index, value))
    }

    func bind(_ index: Int32, _ value: Int?) throws {
        try check(value.map { sqlite3_bind_int64(handle, index, Int64($0)) } ?? sqlite3_bind_null(handle, index))
    }

    func bind(_ index: Int32, _ value: Double?) throws {
        try check(value.map { sqlite3_bind_double(handle, index, $0) } ?? sqlite3_bind_null(handle, index))
    }

    func bind(_ index: Int32, _ value: String?) throws {
        guard let value else { return try check(sqlite3_bind_null(handle, index)) }
        try check(sqlite3_bind_text64(handle, index, value, UInt64(value.utf8.count),
                                      unsafeBitCast(-1, to: sqlite3_destructor_type.self), UInt8(SQLITE_UTF8)))
    }

    func next() throws -> Bool {
        switch sqlite3_step(handle) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw HistorySQLError(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
    }

    func write() throws {
        _ = try next()
        try check(sqlite3_reset(handle))
    }

    func string(_ col: Int32) -> String? {
        guard let bytes = sqlite3_column_text(handle, col) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(handle, col))), as: UTF8.self)
    }

    func double(_ col: Int32) -> Double? {
        sqlite3_column_type(handle, col) == SQLITE_NULL ? nil : sqlite3_column_double(handle, col)
    }

    func int(_ col: Int32) -> Int? {
        sqlite3_column_type(handle, col) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(handle, col))
    }

    func sample() -> HistorySampleRecord {
        HistorySampleRecord(
            ts: sqlite3_column_int64(handle, 0),
            cpuC: double(1),
            gpuC: double(2),
            gpuMemC: double(3),
            cpuW: double(4),
            gpuW: double(5),
            fan1RPM: int(6),
            fan2RPM: int(7),
            cpuUtilPct: double(8),
            gpuUtilPct: int(9),
            gpuPState: string(10),
            memUsedMB: int(11),
            memPressure: string(12),
            diskRWMbps: double(13),
            netRWMbps: double(14),
            profileID: string(15) ?? "",
            coopRegime: string(16) ?? "",
            powerSource: string(17) ?? ""
        )
    }
}

public final class HistoryDatabase: @unchecked Sendable {
    public static var defaultURL: URL {
        URL.homeDirectory.appending(path: "Library/Application Support/ThinkBookControl/history.db")
    }

    private let db: OpaquePointer
    private let url: URL
    private let lock = NSLock()
    private static let columns = """
        ts, cpu_c, gpu_c, gpu_mem_c, cpu_w, gpu_w, fan1_rpm, fan2_rpm, cpu_util_pct, gpu_util_pct, \
        gpu_pstate, mem_used_mb, mem_pressure, disk_rw_mbps, net_rw_mbps, profile_id, coop_regime, power_source
        """

    public init(url: URL = HistoryDatabase.defaultURL) throws {
        self.url = url
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK, let connection else {
            let message = connection.map { String(cString: sqlite3_errmsg($0)) } ?? "Cannot open history database"
            sqlite3_close_v2(connection)
            throw HistorySQLError(errorDescription: message)
        }
        db = connection
        try execute("""
            PRAGMA busy_timeout=3000;
            PRAGMA auto_vacuum=INCREMENTAL;
            PRAGMA journal_mode=WAL;
            PRAGMA synchronous=NORMAL;
            PRAGMA foreign_keys=ON;
            CREATE TABLE IF NOT EXISTS telemetry_5s (
                ts INTEGER PRIMARY KEY, cpu_c REAL, gpu_c REAL, gpu_mem_c REAL, cpu_w REAL, gpu_w REAL,
                fan1_rpm INTEGER, fan2_rpm INTEGER, cpu_util_pct REAL, gpu_util_pct INTEGER, gpu_pstate TEXT,
                mem_used_mb INTEGER, mem_pressure TEXT, disk_rw_mbps REAL, net_rw_mbps REAL,
                profile_id TEXT, coop_regime TEXT, power_source TEXT
            );
            CREATE TABLE IF NOT EXISTS events (
                id INTEGER PRIMARY KEY AUTOINCREMENT, ts INTEGER NOT NULL, kind TEXT NOT NULL,
                severity TEXT NOT NULL, title TEXT NOT NULL, detail TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_events_ts ON events(ts);
            CREATE TABLE IF NOT EXISTS event_process_snapshots (
                event_id INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE, rank INTEGER NOT NULL,
                pid INTEGER NOT NULL, name TEXT NOT NULL, cpu_pct REAL, mem_mb INTEGER, gpu_util_pct INTEGER,
                PRIMARY KEY (event_id, rank)
            );
            """)
    }

    deinit { sqlite3_close_v2(db) }

    private func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            throw HistorySQLError(errorDescription: String(cString: sqlite3_errmsg(db)))
        }
    }

    private func transaction<T>(_ begin: String = "BEGIN IMMEDIATE", _ body: () throws -> T) throws -> T {
        try execute(begin)
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    public func insertSamples(_ samples: [HistorySampleRecord]) throws {
        guard !samples.isEmpty else { return }
        try lock.withLock {
            try transaction {
                let stmt = try Statement(db, """
                    INSERT OR REPLACE INTO telemetry_5s (\(Self.columns))
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """)
                for sample in samples {
                    try stmt.bind(1, sample.ts)
                    try stmt.bind(2, sample.cpuC)
                    try stmt.bind(3, sample.gpuC)
                    try stmt.bind(4, sample.gpuMemC)
                    try stmt.bind(5, sample.cpuW)
                    try stmt.bind(6, sample.gpuW)
                    try stmt.bind(7, sample.fan1RPM)
                    try stmt.bind(8, sample.fan2RPM)
                    try stmt.bind(9, sample.cpuUtilPct)
                    try stmt.bind(10, sample.gpuUtilPct)
                    try stmt.bind(11, sample.gpuPState)
                    try stmt.bind(12, sample.memUsedMB)
                    try stmt.bind(13, sample.memPressure)
                    try stmt.bind(14, sample.diskRWMbps)
                    try stmt.bind(15, sample.netRWMbps)
                    try stmt.bind(16, sample.profileID)
                    try stmt.bind(17, sample.coopRegime)
                    try stmt.bind(18, sample.powerSource)
                    try stmt.write()
                }
            }
        }
    }

    @discardableResult
    public func insertEvent(ts: Int64, kind: HistoryEventKind, severity: HistoryEventSeverity, title: String,
                            detail: String, snapshots: [HistoryProcessSnapshotRecord]) throws -> Int64 {
        try lock.withLock {
            try transaction {
                let event = try Statement(db, "INSERT INTO events (ts, kind, severity, title, detail) VALUES (?, ?, ?, ?, ?)")
                try event.bind(1, ts)
                try event.bind(2, kind.rawValue)
                try event.bind(3, severity.rawValue)
                try event.bind(4, title)
                try event.bind(5, detail)
                try event.write()
                let id = sqlite3_last_insert_rowid(db)
                let stmt = try Statement(db, """
                    INSERT INTO event_process_snapshots (event_id, rank, pid, name, cpu_pct, mem_mb, gpu_util_pct)
                    VALUES (?, ?, ?, ?, ?, ?, ?)
                    """)
                for process in snapshots {
                    try stmt.bind(1, id)
                    try stmt.bind(2, process.rank)
                    try stmt.bind(3, Int64(process.pid))
                    try stmt.bind(4, process.name)
                    try stmt.bind(5, process.cpuPct)
                    try stmt.bind(6, process.memMB)
                    try stmt.bind(7, process.gpuUtilPct)
                    try stmt.write()
                }
                return id
            }
        }
    }

    private func ranged(_ sql: String, _ from: Int64, _ to: Int64) throws -> Statement {
        let stmt = try Statement(db, sql)
        try stmt.bind(1, from)
        try stmt.bind(2, to)
        return stmt
    }

    private func events(from: Int64, to: Int64) throws -> [HistoryEventRecord] {
        let stmt = try ranged("""
            SELECT e.id, e.ts, e.kind, e.severity, e.title, e.detail, p.rank, p.pid, p.name, p.cpu_pct, p.mem_mb, p.gpu_util_pct
            FROM events e LEFT JOIN event_process_snapshots p ON p.event_id = e.id
            WHERE e.ts BETWEEN ? AND ? ORDER BY e.ts DESC, e.id DESC, p.rank ASC
            """, from, to)
        var events: [HistoryEventRecord] = []
        while try stmt.next() {
            let id = sqlite3_column_int64(stmt.handle, 0)
            if events.last?.id != id {
                guard let kind = HistoryEventKind(rawValue: stmt.string(2) ?? ""),
                      let severity = HistoryEventSeverity(rawValue: stmt.string(3) ?? "") else {
                    throw HistorySQLError(errorDescription: "Unrecognized history event \(id)")
                }
                events.append(.init(id: id, ts: sqlite3_column_int64(stmt.handle, 1), kind: kind, severity: severity,
                                    title: stmt.string(4) ?? "", detail: stmt.string(5) ?? ""))
            }
            if let rank = stmt.int(6) {
                events[events.count - 1].snapshots.append(.init(
                    rank: rank, pid: sqlite3_column_int(stmt.handle, 7), name: stmt.string(8) ?? "",
                    cpuPct: stmt.double(9) ?? 0, memMB: stmt.int(10) ?? 0, gpuUtilPct: stmt.int(11) ?? 0
                ))
            }
        }
        return events
    }

    public func query(from: Int64, to: Int64, maxPoints: Int = 360) throws -> HistoryQueryResult {
        try lock.withLock {
            try transaction("BEGIN") {
                let events = try events(from: from, to: to)
                let summary = try ranged("""
                    SELECT COUNT(*), MAX(cpu_c), MAX(gpu_c),
                        AVG(CASE WHEN cpu_w IS NOT NULL OR gpu_w IS NOT NULL
                            THEN COALESCE(cpu_w, 0) + COALESCE(gpu_w, 0) END),
                        ROUND(AVG(CASE WHEN fan1_rpm IS NULL THEN fan2_rpm WHEN fan2_rpm IS NULL THEN fan1_rpm
                            ELSE (fan1_rpm + fan2_rpm) / 2.0 END))
                    FROM telemetry_5s WHERE ts BETWEEN ? AND ?
                    """, from, to)
                _ = try summary.next()
                let count = summary.int(0) ?? 0
                let stats = HistorySummaryStats(sampleCount: count, maxCpuC: summary.double(1), maxGpuC: summary.double(2),
                                                avgTotalPowerW: summary.double(3), avgFanRPM: summary.int(4), eventCount: events.count)
                var samples: [HistorySampleRecord] = []
                if maxPoints > 0 && count > 0 {
                    let stmt = try ranged(count > maxPoints ? Self.bucketQuery : Self.rawQuery, from, to)
                    if count > maxPoints { try stmt.bind(3, maxPoints) }
                    while try stmt.next() { samples.append(stmt.sample()) }
                }
                return HistoryQueryResult(samples: samples, events: events, stats: stats)
            }
        }
    }

    private static let rawQuery = "SELECT \(columns) FROM telemetry_5s WHERE ts BETWEEN ? AND ? ORDER BY ts"

    // Group chronologically adjacent rows. Each text lookup uses the timestamp of
    // the last populated value for that column, independently of the other columns.
    private static let bucketQuery = """
        WITH ranked AS (
            SELECT *, NTILE(?3) OVER (ORDER BY ts) AS bucket FROM telemetry_5s WHERE ts BETWEEN ?1 AND ?2
        ), means AS (
            SELECT MIN(ts) AS ts, AVG(cpu_c) AS cpu_c, AVG(gpu_c) AS gpu_c, AVG(gpu_mem_c) AS gpu_mem_c, AVG(cpu_w) AS cpu_w, AVG(gpu_w) AS gpu_w,
                   ROUND(AVG(fan1_rpm)) AS fan1_rpm, ROUND(AVG(fan2_rpm)) AS fan2_rpm, AVG(cpu_util_pct) AS cpu_util_pct, ROUND(AVG(gpu_util_pct)) AS gpu_util_pct,
                   MAX(ts) FILTER (WHERE gpu_pstate IS NOT NULL) AS ps, ROUND(AVG(mem_used_mb)) AS mem_used_mb,
                   MAX(ts) FILTER (WHERE mem_pressure IS NOT NULL) AS mp, AVG(disk_rw_mbps) AS disk_rw_mbps, AVG(net_rw_mbps) AS net_rw_mbps,
                   MAX(ts) FILTER (WHERE profile_id IS NOT NULL) AS pr,
                   MAX(ts) FILTER (WHERE coop_regime IS NOT NULL) AS cr,
                   MAX(ts) FILTER (WHERE power_source IS NOT NULL) AS pw
            FROM ranked GROUP BY bucket
        )
        SELECT ts, cpu_c, gpu_c, gpu_mem_c, cpu_w, gpu_w,
               fan1_rpm, fan2_rpm, cpu_util_pct, gpu_util_pct,
               (SELECT gpu_pstate FROM telemetry_5s WHERE ts = means.ps), mem_used_mb,
               (SELECT mem_pressure FROM telemetry_5s WHERE ts = means.mp), disk_rw_mbps, net_rw_mbps,
               (SELECT profile_id FROM telemetry_5s WHERE ts = means.pr),
               (SELECT coop_regime FROM telemetry_5s WHERE ts = means.cr),
               (SELECT power_source FROM telemetry_5s WHERE ts = means.pw)
        FROM means ORDER BY ts
        """

    public func prune(olderThanDays: Int, eventRetentionDays: Int = 90, now: Date = Date()) throws {
        try lock.withLock {
            try transaction {
                for (table, days) in [("telemetry_5s", olderThanDays), ("events", eventRetentionDays)] {
                    let cutoff = now.timeIntervalSince1970 - Double(max(0, days)) * 86400
                    let stmt = try Statement(db, "DELETE FROM \(table) WHERE ts < ?")
                    try stmt.bind(1, cutoff)
                    try stmt.write()
                }
            }
            try execute("PRAGMA incremental_vacuum")
        }
    }

    public func clearAll() throws {
        try lock.withLock {
            try transaction {
                try execute("DELETE FROM event_process_snapshots; DELETE FROM events; DELETE FROM telemetry_5s;")
            }
            try execute("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    public func checkpoint() throws {
        try lock.withLock { try execute("PRAGMA wal_checkpoint(PASSIVE)") }
    }

    public func pragmaString(_ name: String) -> String? {
        guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || $0 == 95 }) else { return nil }
        return lock.withLock {
            guard let stmt = try? Statement(db, "PRAGMA \(name)"), (try? stmt.next()) == true else { return nil }
            return stmt.string(0)
        }
    }

    public func databaseSizeBytes() -> UInt64 {
        lock.withLock {
            ["", "-wal", "-shm"].reduce(0) { total, suffix in
                let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix)
                return total + ((attributes?[.size] as? NSNumber)?.uint64Value ?? 0)
            }
        }
    }

    public func exportCSV(from: Int64, to: Int64, to url: URL) throws {
        var csv = Self.columns.replacingOccurrences(of: " ", with: "") + "\r\n"
        try lock.withLock {
            let stmt = try ranged(Self.rawQuery, from, to)
            while try stmt.next() {
                let fields = (0..<sqlite3_column_count(stmt.handle)).map { col in
                    let value = stmt.string(col) ?? ""
                    if value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) {
                        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
                    }
                    return value
                }
                csv += fields.joined(separator: ",") + "\r\n"
            }
        }
        try Data(csv.utf8).write(to: url, options: .atomic)
    }

    public func exportJSON(from: Int64, to: Int64, to url: URL) throws {
        struct Export: Encodable {
            let exportedAt, from, to: Date
            let stats: HistorySummaryStats
            let samples: [HistorySampleRecord]
            let events: [HistoryEventRecord]
        }
        let result = try query(from: from, to: to, maxPoints: .max)
        let export = Export(exportedAt: Date(), from: Date(timeIntervalSince1970: Double(from)),
                            to: Date(timeIntervalSince1970: Double(to)), stats: result.stats,
                            samples: result.samples, events: result.events)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(export).write(to: url, options: .atomic)
    }
}
