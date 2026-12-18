import Foundation
import SQLite3

/// Durable custom smart-folder rules inside the shared `Edits.sqlite` database.
/// Each operation owns its connection and serializes writes with `BEGIN IMMEDIATE`.
struct CustomSmartCategoryDatabase: Sendable {
    let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func load() throws -> [CustomSmartCategory] {
        try transaction { db in
            var categories: [CustomSmartCategory] = []
            let query = try db.prepare("SELECT id, name, created_at, icon FROM custom_smart_categories ORDER BY created_at, id")
            defer { sqlite3_finalize(query) }
            while try db.row(query) {
                guard let idText = sqlite3_column_text(query, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let nameText = sqlite3_column_text(query, 1) else { continue }
                let name = String(cString: nameText).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let iconText = sqlite3_column_text(query, 3).map { String(cString: $0) } ?? ""
                let icon = iconText.trimmingCharacters(in: .whitespacesAndNewlines)
                categories.append(CustomSmartCategory(
                    id: id, name: name, includes: [], excludes: [],
                    icon: icon.isEmpty ? CustomSmartCategory.defaultIcon : icon,
                    createdAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 2))))
            }
            var includes: [UUID: [String]] = [:]
            var excludes: [UUID: [String]] = [:]
            let terms = try db.prepare("SELECT category_id, kind, term FROM custom_smart_category_terms ORDER BY category_id, position")
            defer { sqlite3_finalize(terms) }
            while try db.row(terms) {
                guard let idText = sqlite3_column_text(terms, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let kind = sqlite3_column_text(terms, 1),
                      let term = sqlite3_column_text(terms, 2) else { continue }
                let value = String(cString: term)
                if String(cString: kind) == "exclude" {
                    excludes[id, default: []].append(value)
                } else {
                    includes[id, default: []].append(value)
                }
            }
            return categories.map { category in
                CustomSmartCategory(id: category.id, name: category.name,
                                    includes: includes[category.id] ?? [],
                                    excludes: excludes[category.id] ?? [],
                                    icon: category.icon,
                                    createdAt: category.createdAt)
            }
        }
    }

    func upsert(_ category: CustomSmartCategory) throws {
        try transaction { db in
            let upsert = try db.prepare("""
                INSERT INTO custom_smart_categories(id, name, created_at, icon) VALUES(?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET name = excluded.name, icon = excluded.icon
                """)
            defer { sqlite3_finalize(upsert) }
            guard sqlite3_bind_text(upsert, 1, category.id.uuidString, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_text(upsert, 2, category.name, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_double(upsert, 3, category.createdAt.timeIntervalSince1970) == SQLITE_OK,
                  sqlite3_bind_text(upsert, 4, category.icon, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(upsert)

            let clear = try db.prepare("DELETE FROM custom_smart_category_terms WHERE category_id = ?")
            defer { sqlite3_finalize(clear) }
            guard sqlite3_bind_text(clear, 1, category.id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(clear)

            let insert = try db.prepare("INSERT INTO custom_smart_category_terms(category_id, position, kind, term) VALUES(?, ?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            var position = 0
            for (kind, terms) in [("include", category.includes), ("exclude", category.excludes)] {
                for term in terms {
                    sqlite3_reset(insert)
                    guard sqlite3_bind_text(insert, 1, category.id.uuidString, -1, db.transient) == SQLITE_OK,
                          sqlite3_bind_int64(insert, 2, Int64(position)) == SQLITE_OK,
                          sqlite3_bind_text(insert, 3, kind, -1, db.transient) == SQLITE_OK,
                          sqlite3_bind_text(insert, 4, term, -1, db.transient) == SQLITE_OK else {
                        throw db.failure
                    }
                    _ = try db.row(insert)
                    position += 1
                }
            }
        }
    }

    func delete(_ id: UUID) throws {
        try transaction { db in
            let delete = try db.prepare("DELETE FROM custom_smart_categories WHERE id = ?")
            defer { sqlite3_finalize(delete) }
            guard sqlite3_bind_text(delete, 1, id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(delete)
        }
    }

    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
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
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var failure: FileIssue {
            FileIssue("自定义类别数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
        }

        init(_ file: URL) throws {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开自定义类别数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "PRAGMA foreign_keys = ON")
                try Self.exec(raw, """
                    CREATE TABLE IF NOT EXISTS custom_smart_categories(
                        id TEXT PRIMARY KEY NOT NULL,
                        name TEXT NOT NULL,
                        created_at REAL NOT NULL,
                        icon TEXT NOT NULL DEFAULT 'tag'
                    )
                    """)
                try Self.ensureColumn(raw, table: "custom_smart_categories", column: "icon",
                                      definition: "TEXT NOT NULL DEFAULT 'tag'")
                try Self.exec(raw, """
                    CREATE TABLE IF NOT EXISTS custom_smart_category_terms(
                        category_id TEXT NOT NULL REFERENCES custom_smart_categories(id) ON DELETE CASCADE,
                        position INTEGER NOT NULL,
                        kind TEXT NOT NULL,
                        term TEXT NOT NULL,
                        PRIMARY KEY(category_id, position)
                    )
                    """)
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("自定义类别数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        private static func ensureColumn(_ handle: OpaquePointer, table: String, column: String,
                                         definition: String) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, "PRAGMA table_info(\(table))", -1, &statement, nil) == SQLITE_OK,
                  let statement else {
                throw FileIssue("自定义类别数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
            defer { sqlite3_finalize(statement) }
            var exists = false
            while sqlite3_step(statement) == SQLITE_ROW {
                if let name = sqlite3_column_text(statement, 1), String(cString: name) == column {
                    exists = true
                    break
                }
            }
            if !exists {
                try exec(handle, "ALTER TABLE \(table) ADD COLUMN \(column) \(definition)")
            }
        }

        deinit {
            sqlite3_close(handle)
        }

        func execute(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw failure
            }
            return statement
        }

        func row(_ statement: OpaquePointer) throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw failure
            }
        }
    }
}
