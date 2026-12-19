import Foundation

/// Application data backups written beside the picture backups, inside the chosen
/// destination root under `SwiftCull/数据/`. Rebuildable caches and downloaded models
/// are never included.
enum DataBackup {
    static let containerName = "SwiftCull"
    static let photosFolderName = "图片"
    static let dataFolderName = "数据"
    static let keep = 10

    /// Durable companion files stored next to `Edits.sqlite` in the application directory.
    static let payloadNames = [
        "GPXTracks.json", "StatsLedger.json", "Exported.json",
        "CardLedger.json", "CardHistory.json", "AnalyticsSnapshot.json"
    ]

    struct Snapshot: Identifiable, Sendable, Hashable {
        let url: URL
        let date: Date
        let bytes: Int64
        let fileCount: Int
        let hasDatabase: Bool
        var id: URL { url }
    }

    static func container(root: URL) -> URL {
        root.appending(path: containerName, directoryHint: .isDirectory)
    }

    static func photosDirectory(root: URL) -> URL {
        container(root: root).appending(path: photosFolderName, directoryHint: .isDirectory)
    }

    static func dataDirectory(root: URL) -> URL {
        container(root: root).appending(path: dataFolderName, directoryHint: .isDirectory)
    }

    private static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return formatter.string(from: date)
    }

    static func snapshots(root: URL) -> [Snapshot] {
        let fm = FileManager.default
        let directory = dataDirectory(root: root)
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        var result: [Snapshot] = []
        for name in names where !name.hasPrefix(".") {
            let url = directory.appending(path: name, directoryHint: .isDirectory)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let files = (try? fm.contentsOfDirectory(atPath: url.path)) ?? []
            var bytes: Int64 = 0
            for file in files {
                let attributes = try? fm.attributesOfItem(atPath: url.appending(path: file).path)
                bytes += (attributes?[.size] as? NSNumber)?.int64Value ?? 0
            }
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? Date.distantPast
            result.append(Snapshot(url: url, date: date, bytes: bytes, fileCount: files.count,
                                   hasDatabase: files.contains("Edits.sqlite")))
        }
        return result.sorted { $0.url.lastPathComponent > $1.url.lastPathComponent }
    }

    static func isBackupToday(root: URL, now: Date = .now) -> Bool {
        guard let latest = snapshots(root: root).first else { return false }
        return Calendar.current.isDate(latest.date, inSameDayAs: now)
    }

    /// Copies `Edits.sqlite` through SQLite's online backup API plus the companion JSON files
    /// into a timestamped folder. Partial results stay in a hidden temp folder and are removed
    /// on failure, so only complete snapshots are ever visible.
    static func backup(database: URL, directory: URL, root: URL, date: Date = .now) throws -> URL {
        let fm = FileManager.default
        let base = dataDirectory(root: root)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        let name = stamp(date)
        var snapshot = base.appending(path: name, directoryHint: .isDirectory)
        var suffix = 2
        while fm.fileExists(atPath: snapshot.path) {
            snapshot = base.appending(path: "\(name)-\(suffix)", directoryHint: .isDirectory)
            suffix += 1
        }
        let temp = base.appending(path: ".tmp-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        if fm.fileExists(atPath: database.path) {
            try WorkspaceBackup.copy(from: database, to: temp.appending(path: "Edits.sqlite", directoryHint: .notDirectory))
        }
        for name in payloadNames {
            let source = directory.appending(path: name, directoryHint: .notDirectory)
            guard fm.fileExists(atPath: source.path) else { continue }
            try fm.copyItem(at: source, to: temp.appending(path: name, directoryHint: .notDirectory))
        }
        try fm.moveItem(at: temp, to: snapshot)
        prune(root: root)
        return snapshot
    }

    static func prune(root: URL) {
        let fm = FileManager.default
        let directory = dataDirectory(root: root)
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(".tmp-") {
            try? fm.removeItem(at: directory.appending(path: name, directoryHint: .isDirectory))
        }
        let snapshots = names
            .filter { !$0.hasPrefix(".") }
            .sorted(by: >)
        for name in snapshots.dropFirst(keep) {
            try? fm.removeItem(at: directory.appending(path: name, directoryHint: .isDirectory))
        }
    }

    /// Replaces the durable application data with a snapshot. Callers must flush pending
    /// saves and close open database connections first.
    static func restore(snapshot: URL, directory: URL, database: URL) throws {
        let fm = FileManager.default
        let snapshotDatabase = snapshot.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
        guard fm.fileExists(atPath: snapshotDatabase.path), WorkspaceDatabase.isSQLite(snapshotDatabase) else {
            throw FileIssue("这份备份中没有可用的图库数据库。")
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appending(path: "Edits.sqlite.restore-\(UUID().uuidString)", directoryHint: .notDirectory)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: snapshotDatabase, to: temp)
        for suffix in ["", "-wal", "-shm", "-journal"] {
            let url = URL(filePath: database.path + suffix)
            if fm.fileExists(atPath: url.path) { try fm.removeItem(at: url) }
        }
        try fm.moveItem(at: temp, to: database)
        for name in payloadNames {
            let source = snapshot.appending(path: name, directoryHint: .notDirectory)
            let target = directory.appending(path: name, directoryHint: .notDirectory)
            if fm.fileExists(atPath: source.path) {
                let staging = directory.appending(path: name + ".restore-\(UUID().uuidString)", directoryHint: .notDirectory)
                defer { try? fm.removeItem(at: staging) }
                try fm.copyItem(at: source, to: staging)
                if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
                try fm.moveItem(at: staging, to: target)
            } else if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
        }
    }
}
