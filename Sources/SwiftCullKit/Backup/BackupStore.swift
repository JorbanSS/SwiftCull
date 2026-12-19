import Foundation
import SQLite3

/// One backed-up source file. Size and modification time identify the version that was copied.
struct BackupFileStamp: Equatable, Sendable {
    var size: Int64
    var mtime: Int64

    static func stamp(size: Int64, modified: Date) -> BackupFileStamp {
        BackupFileStamp(size: size, mtime: Int64((modified.timeIntervalSince1970 * 1_000_000_000).rounded()))
    }
}

struct FolderBackupRecord: Equatable, Sendable {
    var folder: String
    var destination: String
    var photosDirectory: String
    var lastSuccess: Date?
    var lastError: String?
    var fileCount: Int
    var totalBytes: Int64
    /// The backup was cancelled but the cloud copies were kept. The folder is no longer
    /// tracked on the sidebar or marked in Finder, only listed in Settings for deletion.
    var keptOnly = false
}

/// Durable backup records and per-folder file manifests in `Backup.sqlite`, kept next to
/// `Edits.sqlite` so backup state survives restarts without touching user edits.
struct BackupStore: Sendable {
    let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func records() throws -> [String: FolderBackupRecord] {
        try transaction { db in
            let query = try db.prepare("""
                SELECT folder, destination, photos_directory, last_success, last_error, file_count, total_bytes, kept_only
                FROM folder_backups
                """)
            defer { sqlite3_finalize(query) }
            var result: [String: FolderBackupRecord] = [:]
            while try db.row(query) {
                guard let folder = db.text(query, 0),
                      let destination = db.text(query, 1),
                      let photosDirectory = db.text(query, 2) else { continue }
                let lastSuccess = sqlite3_column_type(query, 3) == SQLITE_NULL
                    ? nil
                    : Date(timeIntervalSince1970: sqlite3_column_double(query, 3))
                result[folder] = FolderBackupRecord(folder: folder,
                                                    destination: destination,
                                                    photosDirectory: photosDirectory,
                                                    lastSuccess: lastSuccess,
                                                    lastError: db.text(query, 4),
                                                    fileCount: Int(sqlite3_column_int64(query, 5)),
                                                    totalBytes: sqlite3_column_int64(query, 6),
                                                    keptOnly: sqlite3_column_int(query, 7) != 0)
            }
            return result
        }
    }

    func manifest(folder: String) throws -> [String: BackupFileStamp] {
        try transaction { db in
            let query = try db.prepare("SELECT relative_path, size, mtime FROM backup_files WHERE folder = ?")
            defer { sqlite3_finalize(query) }
            guard sqlite3_bind_text(query, 1, folder, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else {
                throw db.failure
            }
            var result: [String: BackupFileStamp] = [:]
            while try db.row(query) {
                guard let path = db.text(query, 0) else { continue }
                result[path] = BackupFileStamp(size: sqlite3_column_int64(query, 1),
                                               mtime: sqlite3_column_int64(query, 2))
            }
            return result
        }
    }

    /// Writes the run result. A non-nil manifest replaces the stored manifest and recomputes
    /// counts; a nil manifest keeps the old one (used when a run fails before copying).
    func save(folder: String, destination: String, photosDirectory: String,
              manifest: [String: BackupFileStamp]?, successDate: Date?, error: String?,
              keptOnly: Bool? = nil) throws {
        try transaction { db in
            if let manifest {
                try db.execute("DELETE FROM backup_files WHERE folder = \(try db.literal(folder))")
                let insert = try db.prepare("INSERT OR REPLACE INTO backup_files(folder, relative_path, size, mtime) VALUES(?, ?, ?, ?)")
                defer { sqlite3_finalize(insert) }
                for (path, stamp) in manifest {
                    sqlite3_reset(insert)
                    guard sqlite3_bind_text(insert, 1, folder, -1, db.transient) == SQLITE_OK,
                          sqlite3_bind_text(insert, 2, path, -1, db.transient) == SQLITE_OK,
                          sqlite3_bind_int64(insert, 3, stamp.size) == SQLITE_OK,
                          sqlite3_bind_int64(insert, 4, stamp.mtime) == SQLITE_OK else { throw db.failure }
                    _ = try db.row(insert)
                }
            }
            let count = manifest?.count
            let bytes = manifest?.values.reduce(Int64(0)) { $0 + $1.size }
            let existing = try db.record(folder)
            let lastSuccess = successDate ?? existing?.lastSuccess
            let fileCount = count ?? existing?.fileCount ?? 0
            let totalBytes = bytes ?? existing?.totalBytes ?? 0
            let kept = keptOnly ?? existing?.keptOnly ?? false
            try db.run("""
                INSERT OR REPLACE INTO folder_backups
                (folder, destination, photos_directory, last_success, last_error, file_count, total_bytes, kept_only)
                VALUES(?, ?, ?, ?, ?, ?, ?, ?)
                """, [.text(folder), .text(destination), .text(photosDirectory),
                      lastSuccess == nil ? .null : .real(lastSuccess!.timeIntervalSince1970),
                      error.map { .text($0) } ?? .null, .int(fileCount), .int64(totalBytes),
                      .int(kept ? 1 : 0)])
        }
    }

    func setKeptOnly(folder: String, keptOnly: Bool) throws {
        try transaction { db in
            try db.run("UPDATE folder_backups SET kept_only = ? WHERE folder = ?",
                       [.int(keptOnly ? 1 : 0), .text(folder)])
        }
    }

    func remove(folder: String) throws {
        try transaction { db in
            try db.run("DELETE FROM backup_files WHERE folder = ?", [.text(folder)])
            try db.run("DELETE FROM folder_backups WHERE folder = ?", [.text(folder)])
        }
    }

    func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let db = try Connection(file)
        try db.execute("BEGIN IMMEDIATE")
        do {
            let result = try body(db)
            try db.execute("COMMIT")
            return result
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    final class Connection {
        enum Value {
            case text(String)
            case int(Int)
            case int64(Int64)
            case real(Double)
            case null
        }

        private let handle: OpaquePointer
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var failure: FileIssue { FileIssue("备份记录数据库错误。\n" + String(cString: sqlite3_errmsg(handle))) }

        init(_ file: URL) throws {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开备份记录数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS folder_backups(folder TEXT PRIMARY KEY, destination TEXT NOT NULL, photos_directory TEXT NOT NULL, last_success REAL, last_error TEXT, file_count INTEGER NOT NULL DEFAULT 0, total_bytes INTEGER NOT NULL DEFAULT 0, kept_only INTEGER NOT NULL DEFAULT 0)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS backup_files(folder TEXT NOT NULL, relative_path TEXT NOT NULL, size INTEGER NOT NULL, mtime INTEGER NOT NULL, PRIMARY KEY(folder, relative_path)) WITHOUT ROWID")
                if !Self.hasColumn(raw, table: "folder_backups", column: "kept_only") {
                    try Self.exec(raw, "ALTER TABLE folder_backups ADD COLUMN kept_only INTEGER NOT NULL DEFAULT 0")
                }
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        deinit {
            sqlite3_close(handle)
        }

        private static func hasColumn(_ handle: OpaquePointer, table: String, column: String) -> Bool {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
                  let statement else { return false }
            while sqlite3_step(statement) == SQLITE_ROW {
                if let name = sqlite3_column_text(statement, 1), String(cString: name) == column { return true }
            }
            return false
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("备份记录数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        func execute(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw failure }
            return statement
        }

        func row(_ statement: OpaquePointer) throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw failure
            }
        }

        func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(statement, column))
        }

        func literal(_ value: String) throws -> String {
            "'" + value.replacingOccurrences(of: "'", with: "''") + "'"
        }

        func record(_ folder: String) throws -> FolderBackupRecord? {
            let query = try prepare("SELECT folder, destination, photos_directory, last_success, last_error, file_count, total_bytes, kept_only FROM folder_backups WHERE folder = ?")
            defer { sqlite3_finalize(query) }
            guard sqlite3_bind_text(query, 1, folder, -1, transient) == SQLITE_OK else { throw failure }
            guard try row(query), let destination = text(query, 1), let photosDirectory = text(query, 2) else { return nil }
            let lastSuccess = sqlite3_column_type(query, 3) == SQLITE_NULL
                ? nil : Date(timeIntervalSince1970: sqlite3_column_double(query, 3))
            return FolderBackupRecord(folder: folder,
                                      destination: destination,
                                      photosDirectory: photosDirectory,
                                      lastSuccess: lastSuccess,
                                      lastError: text(query, 4),
                                      fileCount: Int(sqlite3_column_int64(query, 5)),
                                      totalBytes: sqlite3_column_int64(query, 6),
                                      keptOnly: sqlite3_column_int(query, 7) != 0)
        }

        func run(_ sql: String, _ values: [Value]) throws {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            for (offset, value) in values.enumerated() {
                let index = Int32(offset + 1)
                let status: Int32
                switch value {
                case .text(let text):
                    status = sqlite3_bind_text(statement, index, text, -1, transient)
                case .int(let number):
                    status = sqlite3_bind_int64(statement, index, Int64(number))
                case .int64(let number):
                    status = sqlite3_bind_int64(statement, index, number)
                case .real(let number):
                    status = sqlite3_bind_double(statement, index, number)
                case .null:
                    status = sqlite3_bind_null(statement, index)
                }
                guard status == SQLITE_OK else { throw failure }
            }
            _ = try row(statement)
        }
    }
}
