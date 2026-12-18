import Foundation
import SQLite3

/// Rebuildable cache only. User edits are kept separately in Edits.sqlite. Each connection
/// is confined to one queue operation, including migration and shutdown writes.
final class MetadataCacheStore: @unchecked Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "SwiftCull.metadata", qos: .utility)
    private var connection: OpaquePointer?

    init(root: URL) {
        self.root = root
    }

    deinit {
        if let connection { sqlite3_close(connection) }
    }

    func load() -> [String: MetadataRecord] {
        queue.sync {
            guard let db = open() else { return [:] }
            guard let query = prepare("SELECT path, record FROM metadata", in: db) else { return [:] }
            defer { sqlite3_finalize(query) }
            let decoder = PropertyListDecoder()
            var records: [String: MetadataRecord] = [:]
            while sqlite3_step(query) == SQLITE_ROW {
                guard let path = sqlite3_column_text(query, 0), let bytes = sqlite3_column_blob(query, 1) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 1)))
                records[String(cString: path)] = try? decoder.decode(MetadataRecord.self, from: data)
            }
            return records
        }
    }

    func enqueue(_ changes: MetadataRecords.Changes) {
        guard !changes.isEmpty else { return }
        queue.async {
            guard let db = self.open() else { return }
            if !self.write(changes, in: db) { NSLog("SwiftCull metadata cache: %s", sqlite3_errmsg(db)) }
        }
    }

    func flush() { queue.sync {} }

    private func open() -> OpaquePointer? {
        if let connection { return connection }
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch { return nil }
        var raw: OpaquePointer?
        let file = root.appending(path: "metadata.sqlite", directoryHint: .notDirectory)
        let result = sqlite3_open(file.path, &raw)
        guard result == SQLITE_OK, let db = raw else {
            sqlite3_close(raw)
            return nil
        }
        SQLiteSupport.configure(db, busyTimeout: 1000, durable: false)
        // An interrupted migration must leave the plist eligible for another try.
        if let query = prepare("SELECT 1 FROM metadata LIMIT 0", in: db) {
            sqlite3_finalize(query)
            if SQLiteSupport.userVersion(db) < 1 { SQLiteSupport.setUserVersion(db, 1) }
            connection = db
            return db
        }
        let legacy = root.appending(path: "metadata.plist", directoryHint: .notDirectory)
        let records = (try? Data(contentsOf: legacy)).flatMap {
            try? PropertyListDecoder().decode([String: MetadataRecord].self, from: $0)
        } ?? [:]
        guard write(records, in: db, create: true) else {
            sqlite3_close(db)
            return nil
        }
        try? FileManager.default.removeItem(at: legacy)
        if SQLiteSupport.userVersion(db) < 1 { SQLiteSupport.setUserVersion(db, 1) }
        connection = db
        return db
    }

    private func prepare(_ sql: String, in db: OpaquePointer) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        return statement
    }

    private func write(_ changes: MetadataRecords.Changes, in db: OpaquePointer, create: Bool = false) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE", nil, nil, nil) == SQLITE_OK else { return false }
        var committed = false
        defer { if !committed { sqlite3_exec(db, "ROLLBACK", nil, nil, nil) } }
        if create {
            let sql = "CREATE TABLE metadata(path TEXT PRIMARY KEY, record BLOB NOT NULL) WITHOUT ROWID"
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { return false }
        }
        guard let upsert = prepare("INSERT OR REPLACE INTO metadata VALUES (?, ?)", in: db) else { return false }
        defer { sqlite3_finalize(upsert) }
        guard let delete = prepare("DELETE FROM metadata WHERE path = ?", in: db) else { return false }
        defer { sqlite3_finalize(delete) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        for (path, record) in changes {
            let statement = record == nil ? delete : upsert
            sqlite3_reset(statement)
            guard sqlite3_bind_text(statement, 1, path, -1, transient) == SQLITE_OK else { return false }
            if let record {
                guard let data = try? encoder.encode(record) else { return false }
                let bound = data.withUnsafeBytes {
                    sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), transient)
                }
                guard bound == SQLITE_OK else { return false }
            }
            guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        }
        committed = sqlite3_exec(db, "COMMIT", nil, nil, nil) == SQLITE_OK
        return committed
    }
}
