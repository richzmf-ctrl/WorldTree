import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

/// A value stored in or read from SQLite.
public enum SQLValue: Equatable, Sendable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public var string: String? {
        switch self {
        case .text(let s): return s
        case .int(let i): return String(i)
        case .double(let d): return String(d)
        default: return nil
        }
    }
    public var int: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(d)
        case .text(let s): return Int(s)
        default: return nil
        }
    }
    public var double: Double? {
        switch self {
        case .double(let d): return d
        case .int(let i): return Double(i)
        case .text(let s): return Double(s)
        default: return nil
        }
    }
    public var bool: Bool { (int ?? 0) != 0 }
    public var data: Data? { if case .blob(let d) = self { return d }; return nil }
}

/// Anything that can be bound as a statement parameter.
public protocol SQLBindable { var sqlValue: SQLValue { get } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .int(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Data: SQLBindable { public var sqlValue: SQLValue { .blob(self) } }
extension SQLValue: SQLBindable { public var sqlValue: SQLValue { self } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public struct SQLiteError: Error, CustomStringConvertible {
    public let code: Int32
    public let message: String
    public let sql: String?
    public var description: String { "SQLite error \(code): \(message)" + (sql.map { " [\($0.prefix(160))]" } ?? "") }
}

/// One result row, addressable by column name.
public struct Row {
    public let columns: [String]
    public let values: [SQLValue]
    public subscript(_ name: String) -> SQLValue {
        guard let i = columns.firstIndex(of: name) else { return .null }
        return values[i]
    }
    public func string(_ n: String) -> String? { self[n].string }
    public func text(_ n: String) -> String { self[n].string ?? "" }
    public func int(_ n: String) -> Int? { self[n].int }
    public func double(_ n: String) -> Double? { self[n].double }
    public func bool(_ n: String) -> Bool { self[n].bool }
}

private let SQLITE_TRANSIENT_PTR = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// A small, thread-safe SQLite connection wrapper. All access is serialised with a recursive lock,
/// so a `transaction { }` body may call back into the database.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    public let path: String
    private var statementCache: [String: OpaquePointer] = [:]

    public init(path: String) throws {
        self.path = path
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let db else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(db)
            throw SQLiteError(code: rc, message: msg, sql: nil)
        }
        handle = db
        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA foreign_keys = ON")
        if path != ":memory:" { try execute("PRAGMA journal_mode = WAL") }
        try execute("PRAGMA synchronous = NORMAL")
    }

    /// An in-memory database (tests, scratch work).
    public static func inMemory() throws -> SQLiteDatabase { try SQLiteDatabase(path: ":memory:") }

    deinit {
        for (_, s) in statementCache { sqlite3_finalize(s) }
        sqlite3_close(handle)
    }

    private func error(_ rc: Int32, _ sql: String?) -> SQLiteError {
        SQLiteError(code: rc, message: String(cString: sqlite3_errmsg(handle)), sql: sql)
    }

    /// Runs one or more statements without parameters.
    public func execute(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "error"
            sqlite3_free(err)
            throw SQLiteError(code: rc, message: msg, sql: sql)
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let s = statementCache[sql] {
            sqlite3_reset(s)
            sqlite3_clear_bindings(s)
            return s
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(handle, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc, sql) }
        if statementCache.count > 200 {
            for (_, s) in statementCache { sqlite3_finalize(s) }
            statementCache.removeAll()
        }
        statementCache[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ params: [SQLBindable], sql: String) throws {
        for (i, p) in params.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch p.sqlValue {
            case .null: rc = sqlite3_bind_null(stmt, idx)
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): rc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT_PTR)
            case .blob(let v):
                rc = v.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, idx, raw.baseAddress, Int32(v.count), SQLITE_TRANSIENT_PTR)
                }
            }
            if rc != SQLITE_OK { throw error(rc, sql) }
        }
    }

    /// Runs a statement that returns no rows. Returns the number of changed rows.
    @discardableResult
    public func run(_ sql: String, _ params: SQLBindable...) throws -> Int {
        try run(sql, params: params)
    }

    @discardableResult
    public func run(_ sql: String, params: [SQLBindable]) throws -> Int {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepared(sql)
        defer { sqlite3_reset(stmt) }
        try bind(stmt, params, sql: sql)
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw error(rc, sql) }
        return Int(sqlite3_changes(handle))
    }

    /// Runs a query and returns every row.
    public func query(_ sql: String, _ params: SQLBindable...) throws -> [Row] {
        try query(sql, params: params)
    }

    public func query(_ sql: String, params: [SQLBindable]) throws -> [Row] {
        var rows: [Row] = []
        try forEach(sql, params: params) { rows.append($0) }
        return rows
    }

    /// Streams rows without materialising them all.
    public func forEach(_ sql: String, params: [SQLBindable] = [], _ body: (Row) throws -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        let stmt = try prepared(sql)
        defer { sqlite3_reset(stmt) }
        try bind(stmt, params, sql: sql)
        let n = sqlite3_column_count(stmt)
        var cols: [String] = []
        for i in 0..<n { cols.append(String(cString: sqlite3_column_name(stmt, i))) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc, sql) }
            var vals: [SQLValue] = []
            vals.reserveCapacity(Int(n))
            for i in 0..<n {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: vals.append(.int(sqlite3_column_int64(stmt, i)))
                case SQLITE_FLOAT: vals.append(.double(sqlite3_column_double(stmt, i)))
                case SQLITE_TEXT: vals.append(.text(String(cString: sqlite3_column_text(stmt, i))))
                case SQLITE_BLOB:
                    let len = Int(sqlite3_column_bytes(stmt, i))
                    if let p = sqlite3_column_blob(stmt, i), len > 0 { vals.append(.blob(Data(bytes: p, count: len))) }
                    else { vals.append(.blob(Data())) }
                default: vals.append(.null)
                }
            }
            try body(Row(columns: cols, values: vals))
        }
    }

    public func scalar(_ sql: String, _ params: SQLBindable...) throws -> SQLValue {
        try query(sql, params: params).first?.values.first ?? .null
    }

    public func count(_ sql: String, _ params: SQLBindable...) throws -> Int {
        try query(sql, params: params).first?.values.first?.int ?? 0
    }

    /// Runs `body` inside a transaction. Nested calls use savepoints.
    private var depth = 0
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock(); defer { lock.unlock() }
        let sp = "sp\(depth)"
        if depth == 0 { try execute("BEGIN IMMEDIATE") } else { try execute("SAVEPOINT \(sp)") }
        depth += 1
        do {
            let r = try body()
            depth -= 1
            if depth == 0 { try execute("COMMIT") } else { try execute("RELEASE \(sp)") }
            return r
        } catch {
            depth -= 1
            if depth == 0 { try? execute("ROLLBACK") } else { try? execute("ROLLBACK TO \(sp); RELEASE \(sp)") }
            throw error
        }
    }

    public var userVersion: Int {
        (try? scalar("PRAGMA user_version").int) ?? 0
    }
    public func setUserVersion(_ v: Int) throws { try execute("PRAGMA user_version = \(v)") }

    /// Checks the database file (used by Settings → Diagnostics).
    public func integrityCheck() throws -> String {
        try scalar("PRAGMA integrity_check").string ?? "unknown"
    }
}
