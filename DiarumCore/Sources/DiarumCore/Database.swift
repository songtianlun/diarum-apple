import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif

public struct DatabaseError: Error, CustomStringConvertible {
    public let description: String
}

/// A thin wrapper around one SQLite connection. Calls from any thread are
/// serialised; `transaction` holds the lock for its whole body.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    private let lock = NSRecursiveLock()

    public init(path: String) throws {
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
            defer { sqlite3_close_v2(handle) }
            throw error()
        }
        sqlite3_busy_timeout(handle, 5000)
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = NORMAL")
    }

    deinit {
        statements.values.forEach { sqlite3_finalize($0) }
        sqlite3_close_v2(handle)
    }

    private func error() -> DatabaseError {
        DatabaseError(description: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "out of memory")
    }

    public struct Row {
        fileprivate let statement: OpaquePointer
        public func string(_ column: Int32) -> String {
            sqlite3_column_text(statement, column).map { String(cString: $0) } ?? ""
        }
        public func int(_ column: Int32) -> Int { Int(sqlite3_column_int64(statement, column)) }
        public func double(_ column: Int32) -> Double { sqlite3_column_double(statement, column) }
        public func bool(_ column: Int32) -> Bool { int(column) != 0 }
    }

    public func execute(_ sql: String, _ arguments: Any...) throws {
        _ = try run(sql, arguments) { _ in () }
    }

    public func query<T>(_ sql: String, _ arguments: Any..., map: (Row) throws -> T) throws -> [T] {
        try run(sql, arguments, map)
    }

    private func run<T>(_ sql: String, _ arguments: [Any], _ map: (Row) throws -> T) throws -> [T] {
        lock.lock()
        defer { lock.unlock() }
        // A cached statement may be in use by an outer query; prepare another.
        var statement = statements.removeValue(forKey: sql)
        if statement == nil {
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { throw error() }
        }
        guard let statement else { return [] }
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            if let other = statements.updateValue(statement, forKey: sql) { sqlite3_finalize(other) }
        }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, argument) in arguments.enumerated() {
            let position = Int32(index + 1)
            switch argument {
            case let value as String: sqlite3_bind_text(statement, position, value, Int32(value.utf8.count), transient)
            case let value as Bool: sqlite3_bind_int64(statement, position, value ? 1 : 0)
            case let value as Int: sqlite3_bind_int64(statement, position, Int64(value))
            case let value as Double: sqlite3_bind_double(statement, position, value)
            default: throw DatabaseError(description: "unsupported argument \(type(of: argument))")
            }
        }
        var rows: [T] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: rows.append(try map(Row(statement: statement)))
            case SQLITE_DONE: return rows
            default: throw error()
            }
        }
    }

    private var depth = 0

    public func transaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        if depth > 0 { return try body() }
        try execute("BEGIN IMMEDIATE")
        depth += 1
        defer { depth -= 1 }
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
}
