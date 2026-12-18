import Foundation

/// One outstanding, short-lived request per app session. All IPC stays in Application Support.
/// The plug-in can only return numbered rows from the current request, never arbitrary file writes.
actor LightroomBridge {
    struct Result: Sendable {
        var status = "等待 Lightroom Classic 响应"
        var changes: [(Photo, CatalogEdit)] = []
        var submitted: [URL] = []
        var folders: [URL]? = nil
    }
    private struct Entry {
        let photo: Photo
        let key: EditStore.Key
        let edit: CatalogEdit
    }
    private let store: EditStore
    private let directory: URL
    private var request: URL { directory.appending(path: "request.tsv") }
    private var response: URL { directory.appending(path: "response.tsv") }
    private var token = ""
    private var issued = Date.distantPast
    private var entries: [Entry] = []
    private var cursor = 0
    private var status = Result().status
    private var revision = -1
    private var byPath: [String: Int] = [:]

    init(store: EditStore) {
        self.store = store
        directory = store.file.deletingLastPathComponent().appending(path: "Lightroom", directoryHint: .isDirectory)
    }

    func stop() {
        try? FileManager.default.removeItem(at: request)
        try? FileManager.default.removeItem(at: response)
        entries = []
        token = ""
        status = Result().status
        issued = .distantPast
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%25").replacingOccurrences(of: "\t", with: "%09")
            .replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }

    private static func decode(_ columns: [Substring]) throws -> [String: String] {
        guard columns.count == CatalogEdit.fields.count else { throw FileIssue("插件返回的字段数量不正确。") }
        var values: [String: String] = [:]
        for (key, column) in zip(CatalogEdit.fields, columns) {
            if column == "-" && key == "label" { continue } // custom Lightroom label
            guard column.first == "=", let value = String(column.dropFirst()).removingPercentEncoding else {
                throw FileIssue("插件返回的元数据格式不正确。")
            }
            let valid: Bool
            switch key {
            case "rating": valid = (0...5).contains(Int(value) ?? -1)
            case "pick": valid = (-1...1).contains(Int(value) ?? 2)
            case "label": valid = value.isEmpty || PhotoColorLabel(rawValue: value) != nil
            case "altitude": valid = value.isEmpty || Double(value)?.isFinite == true
            case "gps":
                let pair = value.split(separator: ",", omittingEmptySubsequences: false)
                valid = value.isEmpty || (pair.count == 2 && (-90...90).contains(Double(pair[0]) ?? 100)
                                         && (-180...180).contains(Double(pair[1]) ?? 200))
            default: valid = !value.contains("\0")
            }
            guard valid else { throw FileIssue("插件返回的元数据值无效。") }
            values[key] = value
        }
        return values
    }

    private func accept(_ lines: ArraySlice<Substring>) throws -> [(Photo, CatalogEdit)] {
        guard !lines.isEmpty else { return [] }
        return try store.transaction { db in
            var changes: [(Photo, CatalogEdit)] = []
            var seen = Set<Int>()
            for line in lines {
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard let first = columns.first, let i = Int(first), entries.indices.contains(i),
                      seen.insert(i).inserted else { throw FileIssue("插件返回了无效的照片编号。") }
                let entry = entries[i]
                guard FileFingerprint.read(entry.photo.preview)?.inode == entry.key.inode else { continue }
                let remote = try Self.decode(Array(columns.dropFirst()))
                let current = try db.get(entry.key)
                var updated = current
                updated.receive(remote, sent: entry.edit)
                if updated != current {
                    try db.put(updated, entry.key)
                    if updated.values != current.values { changes.append((entry.photo, updated)) }
                }
            }
            return changes
        }
    }

    func poll(photos: [Photo], revision: Int, selected: Photo?, priority: [Photo]) throws -> Result {
        try Task.checkCancellation()
        var result = Result(status: status)
        var page: [Photo] = []
        if !token.isEmpty, let text = try? String(contentsOf: response, encoding: .utf8),
           text.hasPrefix(token + "\t") {
            let lines = text.split(separator: "\n")
            let header = lines[0].split(separator: "\t", omittingEmptySubsequences: false)
            guard (3...4).contains(header.count) else { throw FileIssue("Lightroom Classic 插件版本不匹配。") }
            if header.count == 4, let text = String(header[3]).removingPercentEncoding {
                result.folders = text.split(separator: "\n", omittingEmptySubsequences: true).compactMap { value in
                    let path = String(value)
                    guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
                    return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
                }
            }
            if self.revision == revision { result.changes = try accept(lines.dropFirst()) }
            status = header[1] == "ok" ? "已连接 Lightroom Classic" : "部分更改未同步，将自动重试"
            if self.revision != revision {
                byPath.removeAll(keepingCapacity: true)
                for (index, photo) in photos.enumerated() {
                    byPath[photo.preview.path] = index
                    if let raw = photo.raw { byPath[raw.path] = index }
                }
                self.revision = revision
                cursor = 0
            }
            page = priority
            result.submitted = priority.map(\.id)
            if let selected { page.append(selected) }
            if let path = String(header[2]).removingPercentEncoding, let i = byPath[path], photos.indices.contains(i) {
                page.append(photos[i])
            }
            let end = min(cursor + 256, photos.count)
            page.append(contentsOf: photos[cursor..<end])
            cursor = end == photos.count ? 0 : end
        } else if Date().timeIntervalSince(issued) < 8 {
            return result
        } else {
            status = Result().status
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        try Task.checkCancellation()
        token = UUID().uuidString + "-f"
        var payload = token + "\n"
        entries = []
        if !page.isEmpty {
            try store.transaction { db in
                var seen = Set<URL>()
                for photo in page where seen.insert(photo.id).inserted {
                    guard let key = try? EditStore.Key(photo) else { continue }
                    let edit = try db.get(key)
                    let values = CatalogEdit.fields.map { field -> String in
                        let prefix = edit.pending.contains(field) ? "!" : edit.legacy.contains(field) ? "?" : "-"
                        return prefix == "-" ? prefix : prefix + Self.escape(edit.values[field] ?? "")
                    }
                    let columns = [String(entries.count), Self.escape(photo.raw?.path ?? ""), Self.escape(photo.preview.path)]
                    payload += (columns + values).joined(separator: "\t") + "\n"
                    entries.append(Entry(photo: photo, key: key, edit: edit))
                }
            }
        }
        try Task.checkCancellation()
        try Data(payload.utf8).write(to: request, options: .atomic)
        issued = Date()
        result.status = status
        return result
    }
}
