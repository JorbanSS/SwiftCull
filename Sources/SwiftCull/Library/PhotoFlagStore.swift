import Foundation

enum PhotoFlagStore {
    static func read(_ files: [URL]) throws -> [URL: PhotoFlag] {
        guard !files.isEmpty else { return [:] }
        let sidecarByFile: [URL: URL] = files.reduce(into: [:]) { result, file in
            if let sidecar = SidecarStore.existingURL(for: file) { result[file] = sidecar }
        }
        let query = files + Array(Set(sidecarByFile.values))
        let data = try PhotoMetadata.run([
            "-q", "-j", "-n", "-G1", "-XMP-xmpDM:pick", "-XMP-xmp:Rating"
        ], files: query)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片旗标。")
        }
        var rowByPath: [String: [String: Any]] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String else { continue }
            rowByPath[path] = row
        }
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        var result: [URL: PhotoFlag] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            if let sidecar = sidecarByFile[file], let sidecarRow = rowByPath[sidecar.path], sidecarRow["Error"] == nil {
                if let flag = SidecarStore.parse(row: sidecarRow).flag, flag != .unflagged { result[file] = flag }
            } else {
                let meta = SidecarStore.parseEmbedded(row: row)
                if let flag = meta.flag, flag != .unflagged { result[file] = flag }
            }
        }
        return result
    }

    static func write(_ flag: PhotoFlag, to photo: Photo) throws {
        try edit(flag, to: photo).write()
    }

    static func edit(_ flag: PhotoFlag, to photo: Photo) -> SidecarStore.BatchEdit {
        SidecarStore.BatchEdit(photo: photo, field: .flag,
                               arguments: ["-XMP-xmpDM:pick=\(flag.rawValue)"],
                               clearsRejectedRating: flag != .rejected) { metadata in
            guard metadata.flag == flag else {
                throw FileIssue("\(photo.preview.lastPathComponent) 未通过旗标校验。")
            }
        }
    }
}
