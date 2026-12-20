import FoliaCore
import Foundation
import SQLite3

public enum SQLiteValue: Sendable, Equatable {
    case null
    case integer(Int64)
    case double(Double)
    case text(String)
    case blob(Data)

    public static func int(_ value: Int) -> SQLiteValue { .integer(Int64(value)) }
    public static func bool(_ value: Bool) -> SQLiteValue { .integer(value ? 1 : 0) }
    public static func optionalText(_ value: String?) -> SQLiteValue {
        value.map(SQLiteValue.text) ?? .null
    }
    public static func optionalInt(_ value: Int?) -> SQLiteValue {
        value.map { .integer(Int64($0)) } ?? .null
    }
}

public struct SQLiteRow: Sendable {
    private let values: [String: SQLiteValue]

    public init(values: [String: SQLiteValue]) {
        self.values = values
    }

    public func string(_ column: String) -> String? {
        guard case let .text(v) = values[column] else { return nil }
        return v
    }

    public func int64(_ column: String) -> Int64? {
        guard case let .integer(v) = values[column] else { return nil }
        return v
    }

    public func int(_ column: String) -> Int? {
        int64(column).map(Int.init)
    }

    public func bool(_ column: String) -> Bool {
        (int64(column) ?? 0) != 0
    }

    public func double(_ column: String) -> Double? {
        switch values[column] {
        case let .double(v): return v
        case let .integer(v): return Double(v)
        default: return nil
        }
    }

    public func data(_ column: String) -> Data? {
        guard case let .blob(v) = values[column] else { return nil }
        return v
    }
}

public actor SQLiteDatabase {
    private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private nonisolated(unsafe) var db: OpaquePointer?
    public nonisolated let path: String

    public init(path: String) throws {
        self.path = path
        if path != ":memory:" {
            let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &handle, flags, nil)
        guard rc == SQLITE_OK, let opened = handle else {
            let message = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Unknown SQLite open error"
            if let handle { sqlite3_close(handle) }
            throw FoliaError.databaseError("Failed to open SQLite at \(path): \(message)")
        }

        try Self.configureHandle(opened, path: path)
        self.db = opened
    }

    deinit {
        if let db {
            sqlite3_close_v2(db)
        }
    }

    public func close() {
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    private static func configureHandle(_ handle: OpaquePointer, path: String) throws {
        try execRawOnHandle(handle, sql: "PRAGMA foreign_keys = ON;")
        try execRawOnHandle(handle, sql: "PRAGMA busy_timeout = 5000;")
        try execRawOnHandle(handle, sql: "PRAGMA synchronous = NORMAL;")

        if path != ":memory:" {
            // Try WAL for APFS concurrency; gracefully fall back to DELETE on ExFAT/network volumes.
            var stmt: OpaquePointer?
            var walEnabled = false
            if sqlite3_prepare_v2(handle, "PRAGMA journal_mode = WAL;", -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW, let ptr = sqlite3_column_text(stmt, 0) {
                    walEnabled = String(cString: ptr).lowercased() == "wal"
                }
            }
            if !walEnabled {
                try? execRawOnHandle(handle, sql: "PRAGMA journal_mode = DELETE;")
            }
        }
    }

    private static func execRawOnHandle(_ handle: OpaquePointer, sql: String) throws {
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(handle, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
            if let errMsg { sqlite3_free(errMsg) }
            throw FoliaError.databaseError("\(msg) [SQL: \(sql.prefix(120))]")
        }
    }

    public func execRaw(_ sql: String) throws {
        let db = try requireDB()
        var errMsg: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errMsg)
        if rc != SQLITE_OK {
            let msg = errMsg.map { String(cString: $0) } ?? currentErrorMessage(db)
            if let errMsg { sqlite3_free(errMsg) }
            throw FoliaError.databaseError("\(msg) [SQL: \(sql.prefix(120))]")
        }
    }

    public func execute(_ sql: String, bindings: [SQLiteValue] = []) throws {
        let stmt = try prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmt) }

        let rc = sqlite3_step(stmt)
        guard rc == SQLITE_DONE || rc == SQLITE_ROW else {
            throw FoliaError.databaseError("\(currentErrorMessage(try requireDB())) [SQL: \(sql.prefix(120))]")
        }
    }

    public func query(_ sql: String, bindings: [SQLiteValue] = []) throws -> [SQLiteRow] {
        let stmt = try prepare(sql, bindings: bindings)
        defer { sqlite3_finalize(stmt) }

        let colCount = sqlite3_column_count(stmt)
        var colNames: [String] = []
        colNames.reserveCapacity(Int(colCount))
        for i in 0..<colCount {
            colNames.append(String(cString: sqlite3_column_name(stmt, i)))
        }

        var rows: [SQLiteRow] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var dict: [String: SQLiteValue] = [:]
                dict.reserveCapacity(Int(colCount))
                for i in 0..<colCount {
                    let colType = sqlite3_column_type(stmt, i)
                    let value: SQLiteValue
                    switch colType {
                    case SQLITE_NULL:
                        value = .null
                    case SQLITE_INTEGER:
                        value = .integer(sqlite3_column_int64(stmt, i))
                    case SQLITE_FLOAT:
                        value = .double(sqlite3_column_double(stmt, i))
                    case SQLITE_TEXT:
                        if let ptr = sqlite3_column_text(stmt, i) {
                            value = .text(String(cString: ptr))
                        } else {
                            value = .text("")
                        }
                    case SQLITE_BLOB:
                        let length = Int(sqlite3_column_bytes(stmt, i))
                        if let bytes = sqlite3_column_blob(stmt, i), length > 0 {
                            value = .blob(Data(bytes: bytes, count: length))
                        } else {
                            value = .blob(Data())
                        }
                    default:
                        value = .null
                    }
                    dict[colNames[Int(i)]] = value
                }
                rows.append(SQLiteRow(values: dict))
            } else if rc == SQLITE_DONE {
                break
            } else {
                throw FoliaError.databaseError("\(currentErrorMessage(try requireDB())) [SQL: \(sql.prefix(120))]")
            }
        }
        return rows
    }

    public func transaction<T: Sendable>(_ body: () throws -> T) throws -> T {
        try execRaw("BEGIN IMMEDIATE TRANSACTION;")
        do {
            let result = try body()
            try execRaw("COMMIT TRANSACTION;")
            return result
        } catch {
            try? execRaw("ROLLBACK TRANSACTION;")
            throw error
        }
    }

    /// Creates a consistent, lock-safe point-in-time snapshot using SQLite VACUUM INTO.
    public func vacuumInto(destinationURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
        }
        try fm.createDirectory(at: destinationURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let escaped = destinationURL.path.replacingOccurrences(of: "'", with: "''")
        try execRaw("VACUUM INTO '\(escaped)';")
    }

    public func userVersion() throws -> Int {
        let rows = try query("PRAGMA user_version;")
        return rows.first?.int("user_version") ?? 0
    }

    public func setUserVersion(_ version: Int) throws {
        try execRaw("PRAGMA user_version = \(version);")
    }

    private func requireDB() throws -> OpaquePointer {
        guard let db else {
            throw FoliaError.databaseError("Database connection is closed.")
        }
        return db
    }

    private func prepare(_ sql: String, bindings: [SQLiteValue]) throws -> OpaquePointer {
        let db = try requireDB()
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let prepared = stmt else {
            throw FoliaError.databaseError("\(currentErrorMessage(db)) [SQL: \(sql.prefix(120))]")
        }

        for (idx, value) in bindings.enumerated() {
            let bindIndex = Int32(idx + 1)
            let bindRC: Int32
            switch value {
            case .null:
                bindRC = sqlite3_bind_null(prepared, bindIndex)
            case let .integer(v):
                bindRC = sqlite3_bind_int64(prepared, bindIndex, v)
            case let .double(v):
                bindRC = sqlite3_bind_double(prepared, bindIndex, v)
            case let .text(v):
                bindRC = sqlite3_bind_text(prepared, bindIndex, v, -1, Self.sqliteTransient)
            case let .blob(data):
                bindRC = data.withUnsafeBytes { rawBuffer in
                    sqlite3_bind_blob(prepared, bindIndex, rawBuffer.baseAddress, Int32(data.count), Self.sqliteTransient)
                }
            }
            if bindRC != SQLITE_OK {
                sqlite3_finalize(prepared)
                throw FoliaError.databaseError("Failed to bind parameter \(bindIndex): \(currentErrorMessage(db))")
            }
        }
        return prepared
    }

    private func currentErrorMessage(_ db: OpaquePointer) -> String {
        String(cString: sqlite3_errmsg(db))
    }
}
