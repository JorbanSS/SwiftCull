import Foundation

enum PhotoLabelStore {
    static func read(_ files: [URL]) throws -> [URL: PhotoColorLabel] {
        guard !files.isEmpty else { return [:] }
        let sidecarByFile: [URL: URL] = files.reduce(into: [:]) { result, file in
            if let sidecar = SidecarStore.existingURL(for: file) { result[file] = sidecar }
        }
        let query = files + Array(Set(sidecarByFile.values))
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1", "-XMP-xmp:Label"], files: query)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片颜色标签。")
        }
        var rowByPath: [String: [String: Any]] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String else { continue }
            rowByPath[path] = row
        }
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        var result: [URL: PhotoColorLabel] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            if let sidecar = sidecarByFile[file], let sidecarRow = rowByPath[sidecar.path], sidecarRow["Error"] == nil {
                if let label = PhotoColorLabel(label: sidecarRow["XMP-xmp:Label"] as? String) { result[file] = label }
            } else if let label = PhotoColorLabel(label: row["XMP-xmp:Label"] as? String) {
                result[file] = label
            }
        }
        return result
    }

    static func write(_ label: PhotoColorLabel?, to photo: Photo) throws {
        try edit(label, to: photo).write()
    }

    static func edit(_ label: PhotoColorLabel?, to photo: Photo) -> SidecarStore.BatchEdit {
        SidecarStore.BatchEdit(photo: photo, field: .label,
                               arguments: ["-XMP-xmp:Label=\(label?.rawValue ?? "")"]) { metadata in
            guard metadata.colorLabel == label else {
                throw FileIssue("\(photo.preview.lastPathComponent) 未通过颜色标签校验。")
            }
        }
    }
}
