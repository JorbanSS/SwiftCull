import Foundation
import SQLite3

/// Shared connection setup and schema-version helpers for the app's SQLite stores.
enum SQLiteSupport {
    static func configure(_ handle: OpaquePointer, busyTimeout: Int32, durable: Bool) {
        sqlite3_busy_timeout(handle, busyTimeout)
        if scalarText(handle, "PRAGMA journal_mode")?.lowercased() != "wal" {
            // WAL is persistent. A failed switch (for example on a locked database)
            // leaves the connection on the rollback journal without failing the open.
            _ = try? execute(handle, "PRAGMA journal_mode = WAL")
        }
        _ = try? execute(handle, durable ? "PRAGMA synchronous = FULL" : "PRAGMA synchronous = NORMAL")
    }

    static func execute(_ handle: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
            throw FileIssue("图库数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
        }
    }

    static func userVersion(_ handle: OpaquePointer) -> Int {
        guard let statement = prepare(handle, "PRAGMA user_version") else { return 0 }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? Int(sqlite3_column_int64(statement, 0)) : 0
    }

    static func setUserVersion(_ handle: OpaquePointer, _ version: Int) {
        _ = try? execute(handle, "PRAGMA user_version = \(version)")
    }

    private static func scalarText(_ handle: OpaquePointer, _ sql: String) -> String? {
        guard let statement = prepare(handle, sql) else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    private static func prepare(_ handle: OpaquePointer, _ sql: String) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        return statement
    }
}
