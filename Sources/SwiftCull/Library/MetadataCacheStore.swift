import Foundation
import SQLite3

/// Rebuildable cache only. Originals and XMP remain authoritative. Each connection
/// is confined to one queue operation, including migration and shutdown writes.
struct MetadataCacheStore: Sendable {
    let root: URL
    private let queue = DispatchQueue(label: "SwiftCull.metadata", qos: .utility)

    func load() -> [String: MetadataRecord] {
        queue.sync {
            guard let db = open() else { return [:] }
            defer { sqlite3_close(db) }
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
            guard let db = open() else { return }
            defer { sqlite3_close(db) }
            if !write(changes, in: db) { NSLog("SwiftCull metadata cache: %s", sqlite3_errmsg(db)) }
        }
    }

    func flush() { queue.sync {} }

    private func open() -> OpaquePointer? {
        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        } catch { return nil }
        var connection: OpaquePointer?
        let file = root.appending(path: "metadata.sqlite", directoryHint: .notDirectory)
        let result = sqlite3_open(file.path, &connection)
        guard result == SQLITE_OK, let db = connection else {
            sqlite3_close(connection)
            return nil
        }
        sqlite3_busy_timeout(db, 1000)
        // An interrupted migration must leave the plist eligible for another try.
        if let query = prepare("SELECT 1 FROM metadata LIMIT 0", in: db) {
            sqlite3_finalize(query)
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
