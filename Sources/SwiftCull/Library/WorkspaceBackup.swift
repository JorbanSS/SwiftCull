import Foundation
import SQLite3

/// Rolling daily snapshots of the durable database. Uses SQLite's online backup API so
/// WAL contents are included and a running app never blocks the copy for long.
enum WorkspaceBackup {
    static let keep = 3
    static let directoryName = "Backups"

    static func directory(for database: URL) -> URL {
        database.deletingLastPathComponent().appending(path: directoryName, directoryHint: .isDirectory)
    }

    static func backupIfNeeded(database: URL, now: Date = .now) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: database.path), WorkspaceDatabase.isSQLite(database) else { return }
        let directory = directory(for: database)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let base = database.deletingPathExtension().lastPathComponent
        let stamp = dayStamp(now)
        let destination = directory.appending(path: "\(base)-\(stamp).sqlite", directoryHint: .notDirectory)
        if fm.fileExists(atPath: destination.path) { return }

        let temporary = directory.appending(path: "\(base)-\(stamp).sqlite.tmp", directoryHint: .notDirectory)
        if fm.fileExists(atPath: temporary.path) { try? fm.removeItem(at: temporary) }
        do {
            try copy(from: database, to: temporary)
            if fm.fileExists(atPath: destination.path) { try? fm.removeItem(at: destination) }
            try fm.moveItem(at: temporary, to: destination)
        } catch {
            try? fm.removeItem(at: temporary)
            throw error
        }
        prune(directory, base: base)
    }

    private static func dayStamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private static func prune(_ directory: URL, base: String) {
        let fm = FileManager.default
        let prefix = base + "-"
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        let backups = names
            .filter { $0.hasPrefix(prefix) && $0.hasSuffix(".sqlite") }
            .sorted(by: >)
        for name in backups.dropFirst(keep) {
            try? fm.removeItem(at: directory.appending(path: name, directoryHint: .notDirectory))
        }
    }

    /// Copies a SQLite database using the online backup API so WAL contents are included.
    static func copy(from sourceURL: URL, to destinationURL: URL) throws {
        var source: OpaquePointer?
        guard sqlite3_open_v2(sourceURL.path, &source, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let source else {
            sqlite3_close(source)
            throw FileIssue("无法读取图库数据库以创建备份。")
        }
        defer { sqlite3_close(source) }
        sqlite3_busy_timeout(source, 5000)

        var destination: OpaquePointer?
        guard sqlite3_open_v2(destinationURL.path, &destination,
                              SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let destination else {
            sqlite3_close(destination)
            throw FileIssue("无法创建图库数据库备份。")
        }
        defer { sqlite3_close(destination) }

        guard let backup = sqlite3_backup_init(destination, "main", source, "main") else {
            throw FileIssue("无法初始化图库数据库备份。")
        }
        var result = sqlite3_backup_step(backup, -1)
        var attempts = 0
        while (result == SQLITE_BUSY || result == SQLITE_LOCKED) && attempts < 100 {
            sqlite3_sleep(50)
            attempts += 1
            result = sqlite3_backup_step(backup, -1)
        }
        sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE else {
            throw FileIssue("图库数据库备份未完成。\n" + String(cString: sqlite3_errmsg(destination)))
        }
    }
}
