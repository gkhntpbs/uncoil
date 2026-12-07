import Foundation
import SQLite3

/// The Economics store: one SQLite file, `<data>/economics.sqlite`, through the
/// system `libsqlite3` (no package dependency).
///
/// Every history table is append-only, enforced by triggers rather than by
/// convention: a correction is a new record (a manual span, a newer rate, a
/// void), never a rewrite. The one mutable table, `open_spans`, is scratch —
/// spans still running, checkpointed so a crash loses at most a minute.
///
/// Each row keeps the whole record as JSON in `payload`; the other columns are
/// copies for indexing. Reading decodes the payload, so a field added later
/// needs no migration, and a row this build cannot decode is skipped rather
/// than fatal. WAL mode makes every write atomic and crash-safe.
final class EconomicsDatabase {
    static let fileName = "economics.sqlite"
    /// What a backup restore drops next to the database; merged in on open.
    static let restoreFileName = "economics-restore.ndjson"
    static let schemaVersion: Int32 = 1

    enum DatabaseError: Error, Equatable {
        case open(String)
        case statement(String)
    }

    private var db: OpaquePointer?
    let url: URL
    private let deviceID: String
    private let appVersion: String

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .millisecondsSince1970
        e.outputFormatting = [.sortedKeys]
        return e
    }()
    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .millisecondsSince1970
        return d
    }()
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Opens (creating if needed) the database at `url`. Use `":memory:"`-like
    /// temporary files in tests.
    init(url: URL, deviceID: String, appVersion: String) throws {
        self.url = url
        self.deviceID = deviceID
        self.appVersion = appVersion
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        guard sqlite3_open_v2(
            url.path, &db,
            SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil
        ) == SQLITE_OK else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            sqlite3_close(db)
            db = nil
            throw DatabaseError.open(message)
        }
        try exec("PRAGMA journal_mode=WAL;")
        try exec("PRAGMA synchronous=NORMAL;")
        try migrate()
        importPendingRestore()
    }

    convenience init(dataDirectory: URL, deviceID: String, appVersion: String) throws {
        try self.init(
            url: dataDirectory.appendingPathComponent(Self.fileName),
            deviceID: deviceID, appVersion: appVersion
        )
    }

    deinit { sqlite3_close(db) }

    // MARK: - Schema

    private static let historyTables = ["spans", "human_signals", "voids", "rates", "expenses"]

    private func migrate() throws {
        let version = try userVersion()
        if version < 1 {
            try transaction {
                try exec("""
                CREATE TABLE IF NOT EXISTS spans(
                    id TEXT PRIMARY KEY, actor TEXT NOT NULL, source TEXT NOT NULL,
                    project_id TEXT NOT NULL, session_id TEXT,
                    start_ms INTEGER NOT NULL, end_ms INTEGER NOT NULL,
                    device_id TEXT NOT NULL, app_version TEXT NOT NULL,
                    schema_version INTEGER NOT NULL, created_ms INTEGER NOT NULL,
                    payload TEXT NOT NULL) STRICT;
                CREATE INDEX IF NOT EXISTS spans_project_start ON spans(project_id, start_ms);
                CREATE INDEX IF NOT EXISTS spans_actor_start ON spans(actor, start_ms);
                CREATE TABLE IF NOT EXISTS human_signals(
                    id TEXT PRIMARY KEY, at_ms INTEGER NOT NULL, kind TEXT NOT NULL,
                    project_id TEXT, device_id TEXT NOT NULL, app_version TEXT NOT NULL,
                    schema_version INTEGER NOT NULL, payload TEXT NOT NULL) STRICT;
                CREATE INDEX IF NOT EXISTS human_signals_at ON human_signals(at_ms);
                CREATE TABLE IF NOT EXISTS voids(
                    id TEXT PRIMARY KEY, target_id TEXT NOT NULL,
                    created_ms INTEGER NOT NULL, payload TEXT NOT NULL) STRICT;
                CREATE INDEX IF NOT EXISTS voids_target ON voids(target_id);
                CREATE TABLE IF NOT EXISTS rates(
                    id TEXT PRIMARY KEY, effective_ms INTEGER NOT NULL,
                    created_ms INTEGER NOT NULL, payload TEXT NOT NULL) STRICT;
                CREATE TABLE IF NOT EXISTS expenses(
                    id TEXT PRIMARY KEY, project_id TEXT, date_ms INTEGER NOT NULL,
                    created_ms INTEGER NOT NULL, payload TEXT NOT NULL) STRICT;
                CREATE INDEX IF NOT EXISTS expenses_date ON expenses(date_ms);
                CREATE TABLE IF NOT EXISTS open_spans(
                    span_id TEXT PRIMARY KEY, last_seen_ms INTEGER NOT NULL,
                    payload TEXT NOT NULL) STRICT;
                """)
                for table in Self.historyTables {
                    for verb in ["UPDATE", "DELETE"] {
                        try exec("""
                        CREATE TRIGGER IF NOT EXISTS \(table)_no_\(verb.lowercased())
                        BEFORE \(verb) ON \(table)
                        BEGIN SELECT RAISE(ABORT, '\(table) is append-only'); END;
                        """)
                    }
                }
                try exec("PRAGMA user_version = 1;")
            }
        }
    }

    private func userVersion() throws -> Int32 {
        var result: Int32 = 0
        try query("PRAGMA user_version;") { stmt in result = sqlite3_column_int(stmt, 0) }
        return result
    }

    // MARK: - Writing history

    func insert(_ span: ActivitySpan) throws {
        try run("""
        INSERT OR IGNORE INTO spans(id, actor, source, project_id, session_id, start_ms, end_ms,
            device_id, app_version, schema_version, created_ms, payload)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?);
        """, [
            .text(span.id.uuidString), .text(span.actor.rawValue), .text(span.source.rawValue),
            .text(span.projectID.uuidString), span.sessionID.map { .text($0.uuidString) } ?? .null,
            .int(Self.ms(span.start)), .int(Self.ms(span.end)),
            .text(deviceID), .text(appVersion), .int(Int64(Self.schemaVersion)),
            .int(Self.ms(.now)), .text(try Self.json(span)),
        ])
    }

    func insert(_ signal: HumanSignal) throws {
        try run("""
        INSERT OR IGNORE INTO human_signals(id, at_ms, kind, project_id, device_id, app_version,
            schema_version, payload) VALUES(?,?,?,?,?,?,?,?);
        """, [
            .text(signal.id.uuidString), .int(Self.ms(signal.at)), .text(signal.kind.rawValue),
            signal.projectID.map { .text($0.uuidString) } ?? .null,
            .text(deviceID), .text(appVersion), .int(Int64(Self.schemaVersion)),
            .text(try Self.json(signal)),
        ])
    }

    /// Cancels a span, signal, rate or expense without deleting it.
    func insert(_ void: VoidRecord) throws {
        try run("INSERT OR IGNORE INTO voids(id, target_id, created_ms, payload) VALUES(?,?,?,?);", [
            .text(void.id.uuidString), .text(void.targetID.uuidString),
            .int(Self.ms(void.createdAt)), .text(try Self.json(void)),
        ])
    }

    func insert(_ rate: RateRecord) throws {
        try run("INSERT OR IGNORE INTO rates(id, effective_ms, created_ms, payload) VALUES(?,?,?,?);", [
            .text(rate.id.uuidString), .int(Self.ms(rate.effectiveFrom)),
            .int(Self.ms(rate.createdAt)), .text(try Self.json(rate)),
        ])
    }

    func insert(_ expense: ExpenseRecord) throws {
        try run("""
        INSERT OR IGNORE INTO expenses(id, project_id, date_ms, created_ms, payload) VALUES(?,?,?,?,?);
        """, [
            .text(expense.id.uuidString), expense.projectID.map { .text($0.uuidString) } ?? .null,
            .int(Self.ms(expense.date)), .int(Self.ms(expense.createdAt)), .text(try Self.json(expense)),
        ])
    }

    // MARK: - Open spans (mutable scratch)

    func checkpoint(_ open: OpenSpan, lastSeen: Date) throws {
        try run("""
        INSERT INTO open_spans(span_id, last_seen_ms, payload) VALUES(?,?,?)
        ON CONFLICT(span_id) DO UPDATE SET last_seen_ms = excluded.last_seen_ms;
        """, [.text(open.span.id.uuidString), .int(Self.ms(lastSeen)), .text(try Self.json(open))])
    }

    /// Writes the finished span and forgets the open one, in one transaction.
    func close(_ span: ActivitySpan) throws {
        try transaction {
            try insert(span)
            try run("DELETE FROM open_spans WHERE span_id = ?;", [.text(span.id.uuidString)])
        }
    }

    /// Spans left open by a previous process, with the last moment each was
    /// known to be running.
    func openSpans() throws -> [(open: OpenSpan, lastSeen: Date)] {
        var result: [(OpenSpan, Date)] = []
        try query("SELECT payload, last_seen_ms FROM open_spans;") { stmt in
            guard let open = Self.decode(OpenSpan.self, stmt, 0) else { return }
            result.append((open, Self.date(sqlite3_column_int64(stmt, 1))))
        }
        return result
    }

    // MARK: - Reading

    /// Spans overlapping `range`, voided ones excluded.
    func spans(overlapping range: DateInterval) throws -> [ActivitySpan] {
        try rows(
            "SELECT payload FROM spans WHERE start_ms < ? AND end_ms > ? AND id NOT IN (SELECT target_id FROM voids) ORDER BY start_ms;",
            [.int(Self.ms(range.end)), .int(Self.ms(range.start))]
        )
    }

    /// Signals in `range`, plus those up to `lookback` before it — a window
    /// opened just before the range still reaches into it.
    func signals(in range: DateInterval, lookback: TimeInterval) throws -> [HumanSignal] {
        try rows(
            "SELECT payload FROM human_signals WHERE at_ms >= ? AND at_ms < ? AND id NOT IN (SELECT target_id FROM voids) ORDER BY at_ms;",
            [.int(Self.ms(range.start.addingTimeInterval(-lookback))), .int(Self.ms(range.end))]
        )
    }

    func rates() throws -> [RateRecord] {
        try rows(
            "SELECT payload FROM rates WHERE id NOT IN (SELECT target_id FROM voids) ORDER BY effective_ms, created_ms;",
            []
        )
    }

    func expenses(in range: DateInterval) throws -> [ExpenseRecord] {
        try rows(
            "SELECT payload FROM expenses WHERE date_ms >= ? AND date_ms < ? AND id NOT IN (SELECT target_id FROM voids) ORDER BY date_ms;",
            [.int(Self.ms(range.start)), .int(Self.ms(range.end))]
        )
    }

    // MARK: - Backup

    /// Every history record as NDJSON — one `{"table":…,"record":…}` per line.
    /// Readable, diffable, and safe to take while the database is in use
    /// (a raw copy of a WAL database can be torn).
    func exportNDJSON() throws -> String {
        var lines: [String] = []
        for table in Self.historyTables {
            try query("SELECT payload FROM \(table) ORDER BY rowid;") { stmt in
                guard let raw = sqlite3_column_text(stmt, 0) else { return }
                lines.append(#"{"table":"\#(table)","record":\#(String(cString: raw))}"#)
            }
        }
        return lines.joined(separator: "\n") + (lines.isEmpty ? "" : "\n")
    }

    /// Merges an export in: records already present (same id) are kept as
    /// they are, so importing twice — or restoring over live data — adds only
    /// what is missing and never loses anything. Returns the lines it could
    /// not read.
    @discardableResult
    func importNDJSON(_ text: String) throws -> Int {
        var skipped = 0
        try transaction {
            for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
                guard let data = line.data(using: .utf8),
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let table = object["table"] as? String,
                      let record = object["record"],
                      let recordData = try? JSONSerialization.data(withJSONObject: record)
                else { skipped += 1; continue }
                do {
                    switch table {
                    case "spans": try insert(Self.decoder.decode(ActivitySpan.self, from: recordData))
                    case "human_signals": try insert(Self.decoder.decode(HumanSignal.self, from: recordData))
                    case "voids": try insert(Self.decoder.decode(VoidRecord.self, from: recordData))
                    case "rates": try insert(Self.decoder.decode(RateRecord.self, from: recordData))
                    case "expenses": try insert(Self.decoder.decode(ExpenseRecord.self, from: recordData))
                    default: skipped += 1
                    }
                } catch { skipped += 1 }
            }
        }
        return skipped
    }

    /// A restore writes its export next to the database; it is merged here and
    /// removed. Left in place if the merge fails, to be tried on the next open.
    private func importPendingRestore() {
        let pending = url.deletingLastPathComponent().appendingPathComponent(Self.restoreFileName)
        guard let text = try? String(contentsOf: pending, encoding: .utf8) else { return }
        if (try? importNDJSON(text)) != nil {
            try? FileManager.default.removeItem(at: pending)
        }
    }

    // MARK: - SQLite plumbing

    enum Value {
        case int(Int64)
        case text(String)
        case null
    }

    func transaction(_ body: () throws -> Void) throws {
        try exec("BEGIN IMMEDIATE;")
        do {
            try body()
            try exec("COMMIT;")
        } catch {
            try? exec("ROLLBACK;")
            throw error
        }
    }

    private func exec(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? "unknown"
            sqlite3_free(error)
            throw DatabaseError.statement(message)
        }
    }

    private func prepare(_ sql: String, _ values: [Value]) throws -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw DatabaseError.statement(String(cString: sqlite3_errmsg(db)))
        }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case .int(let v): sqlite3_bind_int64(stmt, position, v)
            case .text(let v): sqlite3_bind_text(stmt, position, v, -1, Self.transient)
            case .null: sqlite3_bind_null(stmt, position)
            }
        }
        return stmt
    }

    /// Runs `sql` for effect; RAISE(ABORT) from a trigger surfaces as a throw.
    func run(_ sql: String, _ values: [Value]) throws {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        let code = sqlite3_step(stmt)
        guard code == SQLITE_DONE || code == SQLITE_ROW else {
            throw DatabaseError.statement(String(cString: sqlite3_errmsg(db)))
        }
    }

    private func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer?) -> Void) throws {
        let stmt = try prepare(sql, values)
        defer { sqlite3_finalize(stmt) }
        while true {
            let code = sqlite3_step(stmt)
            if code == SQLITE_ROW { row(stmt); continue }
            guard code == SQLITE_DONE else {
                throw DatabaseError.statement(String(cString: sqlite3_errmsg(db)))
            }
            return
        }
    }

    private func rows<T: Decodable>(_ sql: String, _ values: [Value]) throws -> [T] {
        var result: [T] = []
        try query(sql, values) { stmt in
            if let value = Self.decode(T.self, stmt, 0) { result.append(value) }
        }
        return result
    }

    private static func decode<T: Decodable>(_ type: T.Type, _ stmt: OpaquePointer?, _ column: Int32) -> T? {
        guard let raw = sqlite3_column_text(stmt, column) else { return nil }
        return try? decoder.decode(T.self, from: Data(String(cString: raw).utf8))
    }

    private static func json<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
    static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }
}

/// Cancels a record without deleting it. The voided record stays in history;
/// every read leaves it out.
struct VoidRecord: Codable, Equatable, Identifiable {
    var id: UUID = UUID()
    var targetID: UUID
    var reason: String?
    var createdAt: Date = .now
}

/// A span still running. `monotonicStart` is `ProcessInfo.systemUptime` when
/// it opened: the duration is measured on that clock, so a wall-clock change
/// while the span runs cannot stretch or shrink it.
struct OpenSpan: Codable, Equatable {
    var span: ActivitySpan
    var monotonicStart: TimeInterval
}
