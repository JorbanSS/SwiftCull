import Foundation
import SQLite3

/// A missing field inherits the source metadata. An empty string explicitly clears a field.
struct CatalogEdit: Codable, Equatable, Sendable {
    static let fields = ["rating", "label", "pick", "location", "gps", "altitude"]
    var values: [String: String] = [:]
    var pending: Set<String> = []

    static func position(_ latitude: Double?, _ longitude: Double?) -> String {
        guard let latitude, let longitude else { return "" }
        return "\(latitude),\(longitude)"
    }

    static func address(_ address: PhotoAddress?) -> [String: String] {
        ["location": address?.formatted ?? "", "gps": position(address?.latitude, address?.longitude), "altitude": ""]
    }

    func applying(to source: SidecarMetadata = SidecarMetadata()) -> SidecarMetadata {
        var result = source
        if let value = values["rating"] { result.rating = Int(value) }
        if let value = values["label"] { result.label = value.isEmpty ? nil : value }
        if let value = values["pick"] { result.pick = Int(value) }
        if let value = values["location"] { result.location = value.isEmpty ? nil : value }
        if let value = values["gps"] {
            let pair = value.split(separator: ",").compactMap { Double($0) }
            result.latitude = pair.count == 2 ? pair[0] : nil
            result.longitude = pair.count == 2 ? pair[1] : nil
        }
        if let value = values["altitude"] { result.altitude = Double(value) }
        if let value = values["dateTime"] { result.dateTime = value.isEmpty ? nil : value }
        return result
    }

    /// Only acknowledge the exact outbound field value. Newer edits stay queued.
    mutating func receive(_ remote: [String: String], sent: CatalogEdit) {
        for (field, value) in remote {
            if pending.contains(field) {
                guard sent.pending.contains(field), sent.values[field] == values[field],
                      value == values[field] || Self.equivalent(field, value, values[field]) else { continue }
                pending.remove(field)
            }
            values[field] = value
        }
    }

    private static func equivalent(_ key: String, _ a: String, _ b: String?) -> Bool {
        guard key == "gps" || key == "altitude", let b, !a.isEmpty, !b.isEmpty else { return false }
        let x = a.split(separator: ",").compactMap { Double($0) }
        let y = b.split(separator: ",").compactMap { Double($0) }
        return x.count == y.count && zip(x, y).allSatisfy { abs($0 - $1) < (key == "gps" ? 0.000001 : 0.01) }
    }
}

/// Durable user edits and workspace data share Edits.sqlite, independently of the disposable metadata cache.
/// Each transaction owns its connection. BEGIN IMMEDIATE serializes read/modify/write across tasks.
struct EditStore: Sendable {
    let file: URL
    private let lock = NSLock()
    init(session: URL) {
        file = session
    }

    struct Key: Hashable, Sendable {
        let path: String
        let inode: UInt64

        init(_ photo: Photo, inode: UInt64) {
            path = photo.preview.path.precomposedStringWithCanonicalMapping
            self.inode = inode
        }

        init(_ photo: Photo) throws {
            guard let file = FileFingerprint.read(photo.preview) else { throw FileIssue("找不到原始照片。") }
            self.init(photo, inode: file.inode)
        }

        init(path: String, inode: UInt64) { self.path = path; self.inode = inode }
    }

    func load() throws -> [Key: CatalogEdit] {
        try transaction { db in
            let query = try db.prepare("SELECT path, inode, record FROM edits")
            defer { sqlite3_finalize(query) }
            var result: [Key: CatalogEdit] = [:]
            while try db.row(query) {
                let key = Key(path: String(cString: sqlite3_column_text(query, 0)),
                              inode: UInt64(bitPattern: sqlite3_column_int64(query, 1)))
                result[key] = try db.decode(query, 2)
            }
            return result
        }
    }

    func read(_ photo: Photo) throws -> CatalogEdit {
        try transaction { try $0.get(Key(photo)) }
    }

    func write(_ fields: [String: String], to photo: Photo) throws {
        if let error = writeBatch([(photo, fields)]).first { throw FileIssue(error.message) }
    }

    func writeBatch(_ edits: [(Photo, [String: String])]) -> [(index: Int, message: String)] {
        do {
            return try transaction { db in
                var failures: [(Int, String)] = []
                for (index, item) in edits.enumerated() {
                    let key: Key
                    do { key = try Key(item.0) }
                    catch { failures.append((index, error.localizedDescription)); continue }
                    var record = try db.get(key)
                    record.values.merge(item.1) { _, new in new }
                    // Only Lightroom-synchronized fields participate in the pending handshake.
                    record.pending.formUnion(item.1.keys.filter { CatalogEdit.fields.contains($0) })
                    try db.put(record, key)
                }
                return failures
            }
        } catch {
            return edits.indices.map { ($0, error.localizedDescription) }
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
        private let handle: OpaquePointer
        private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        private var lookup: OpaquePointer?
        private var upsert: OpaquePointer?
        private var failure: FileIssue { FileIssue("图库编辑数据库错误。\n" + String(cString: sqlite3_errmsg(handle))) }

        init(_ file: URL) throws {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开图库编辑数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS edits(path TEXT NOT NULL, inode INTEGER NOT NULL, record TEXT NOT NULL, PRIMARY KEY(path, inode)) WITHOUT ROWID")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS virtual_trash(id INTEGER PRIMARY KEY AUTOINCREMENT, path TEXT NOT NULL UNIQUE, record TEXT NOT NULL)")
                if SQLiteSupport.userVersion(raw) < 1 {
                    SQLiteSupport.setUserVersion(raw, 1)
                }
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("图库编辑数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        deinit {
            sqlite3_finalize(lookup)
            sqlite3_finalize(upsert)
            sqlite3_close(handle)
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

        func bindText(_ value: String, to statement: OpaquePointer, at index: Int32) throws {
            guard sqlite3_bind_text(statement, index, value, -1, transient) == SQLITE_OK else { throw failure }
        }

        private func bind(_ key: Key, to statement: OpaquePointer) throws {
            sqlite3_reset(statement)
            guard sqlite3_bind_text(statement, 1, key.path, -1, transient) == SQLITE_OK,
                  sqlite3_bind_int64(statement, 2, Int64(bitPattern: key.inode)) == SQLITE_OK else { throw failure }
        }

        func decode<Value: Decodable>(_ statement: OpaquePointer, _ column: Int32) throws -> Value {
            let json = String(cString: sqlite3_column_text(statement, column))
            return try JSONDecoder().decode(Value.self, from: Data(json.utf8))
        }

        func get(_ key: Key) throws -> CatalogEdit {
            if lookup == nil { lookup = try prepare("SELECT record FROM edits WHERE path=? AND inode=?") }
            guard let lookup else { throw failure }
            try bind(key, to: lookup)
            return try row(lookup) ? decode(lookup, 0) : CatalogEdit()
        }

        func put(_ edit: CatalogEdit, _ key: Key) throws {
            if upsert == nil { upsert = try prepare("INSERT OR REPLACE INTO edits VALUES(?,?,?)") }
            guard let upsert else { throw failure }
            let json = String(decoding: try JSONEncoder().encode(edit), as: UTF8.self)
            try bind(key, to: upsert)
            guard sqlite3_bind_text(upsert, 3, json, -1, transient) == SQLITE_OK else { throw failure }
            _ = try row(upsert)
        }
    }
}
