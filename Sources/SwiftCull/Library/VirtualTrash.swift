import Foundation
import SQLite3

/// A mark applies to the exact original group. Replacing a file at the same
/// path must never silently select its replacement for the system Trash.
struct TrashMark: Codable, Sendable {
    let preview: FileFingerprint
    let raw: FileFingerprint?
    let rawPath: String?
    let sidecar: FileFingerprint?
    let discardedAt: Int64

    static func path(_ url: URL) -> String {
        PhotoPath.canonical(url).precomposedStringWithCanonicalMapping
    }

    init(_ photo: Photo, rawOnly: Bool) throws {
        discardedAt = Int64(Date.now.timeIntervalSince1970 * 1000)
        guard let fingerprint = FileFingerprint.read(photo.id) else { throw FileIssue("找不到原始照片。") }
        preview = fingerprint
        rawPath = photo.raw.map(Self.path)
        raw = photo.raw.flatMap(FileFingerprint.read)
        if photo.raw != nil && raw == nil { throw FileIssue("找不到配对的 RAW 文件。") }
        sidecar = rawOnly ? nil : SidecarStore.existingURL(for: photo.raw ?? photo.id).flatMap(FileFingerprint.read)
    }

    func matches(_ photo: Photo) -> Bool {
        photo.raw.map(Self.path) == rawPath && FileFingerprint.read(photo.id) == preview
            && photo.raw.flatMap(FileFingerprint.read) == raw
    }

    @discardableResult
    func sendToSystemTrash(_ photo: Photo) throws -> [URL] {
        guard matches(photo) else { throw FileIssue("原片已变化，请重新读取文件夹。") }
        var files = photo.files
        if let sidecar, let url = SidecarStore.existingURL(for: photo.raw ?? photo.id),
           FileFingerprint.read(url) == sidecar { files.append(url) }
        return try RecycleBin.trashFiles(files)
    }
}

extension EditStore {
    typealias TrashIndex = [String: (order: Int64, mark: TrashMark)]

    func trashIndex(for photos: [Photo]? = nil) throws -> TrashIndex {
        try transaction { db in
            let sql = "SELECT id, path, record FROM virtual_trash"
            let query = try db.prepare(photos == nil ? sql : sql + " WHERE path = ?")
            defer { sqlite3_finalize(query) }
            var result: TrashIndex = [:]
            func readRows() throws {
                while try db.row(query) {
                    try Task.checkCancellation()
                    let path = String(cString: sqlite3_column_text(query, 1))
                    result[path] = (sqlite3_column_int64(query, 0), try db.decode(query, 2))
                }
            }
            if let photos {
                for photo in photos {
                    sqlite3_reset(query)
                    try db.bindText(TrashMark.path(photo.id), to: query, at: 1)
                    try readRows()
                }
            } else { try readRows() }
            return result
        }
    }

    /// Validate the whole batch before taking SQLite's write lock. A failed
    /// transaction leaves every mark unchanged so the UI can roll back together.
    func markDiscarded(_ photos: [Photo], rawOnly: Bool = false) throws -> [TrashMark] {
        let marks = try photos.map { try TrashMark($0, rawOnly: rawOnly) }

        try transaction { db in
            let insert = try db.prepare("INSERT OR REPLACE INTO virtual_trash(path, record) VALUES(?, ?)")
            defer { sqlite3_finalize(insert) }
            let encoder = JSONEncoder()
            for (photo, mark) in zip(photos, marks) {
                try Task.checkCancellation()
                sqlite3_reset(insert)
                try db.bindText(TrashMark.path(photo.id), to: insert, at: 1)
                try db.bindText(String(decoding: encoder.encode(mark), as: UTF8.self), to: insert, at: 2)
                _ = try db.row(insert)
            }
        }
        return marks
    }

    func removeTrashMarks(_ ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        try transaction { db in
            let delete = try db.prepare("DELETE FROM virtual_trash WHERE id = ?")
            defer { sqlite3_finalize(delete) }
            for id in ids {
                sqlite3_reset(delete)
                guard sqlite3_bind_int64(delete, 1, id) == SQLITE_OK else { throw FileIssue("无法更新回收站。") }
                _ = try db.row(delete)
            }
        }
    }
}

struct TrashResult: Sendable {
    var storage: StorageIndex
    var completed: [Photo] = []
    var failures: [String] = []
    var restored: [Photo] = []
    var merged: [Photo] = []
}

extension EditStore {
    func processTrash(_ photos: [Photo], restoring: Bool, storage: StorageIndex) throws -> TrashResult {
        let index = try trashIndex(for: photos)
        var result = TrashResult(storage: storage)
        var ids: [Int64] = []
        for photo in photos {
            do {
                guard let entry = index[TrashMark.path(photo.id)] else { throw FileIssue("回收站已变化，请重新读取文件夹。") }
                if restoring {
                    guard entry.mark.matches(photo) else { throw FileIssue("原片已变化，请重新读取文件夹。") }
                } else {
                    try entry.mark.sendToSystemTrash(photo)
                    result.storage.remove(photo, discarded: true)
                }
                result.completed.append(photo)
                ids.append(entry.order)
            } catch {
                result.failures.append("\(photo.name)：\(error.localizedDescription)")
            }
        }
        do { try removeTrashMarks(ids) }
        catch {
            if restoring { throw error }
            // Files already handed to Finder must also disappear from the UI.
            result.failures.append(error.localizedDescription)
        }
        if restoring && !result.completed.isEmpty {
            (result.restored, result.merged) = result.storage.restore(result.completed)
        }
        return result
    }
}
