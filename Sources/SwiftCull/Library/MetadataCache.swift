import Foundation

struct FileFingerprint: Codable, Equatable, Sendable {
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    func cacheKey(for url: URL, version: String) -> String {
        FileHash.digest("\(version)|\(inode)|\(size)|\(modifiedSeconds)|\(modifiedNanoseconds)|\(RecycleBin.cachePath(for: url))")
    }

    static func read(_ url: URL) -> FileFingerprint? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let time = info.st_mtimespec
        return FileFingerprint(inode: UInt64(info.st_ino), size: Int64(info.st_size),
                               modifiedSeconds: Int64(time.tv_sec),
                               modifiedNanoseconds: Int64(time.tv_nsec))
    }
}

struct MetadataRecord: Codable, Sendable {
    var fingerprint: FileFingerprint
    var rating: Int
    var capture: PhotoFilter.Capture
    var label: PhotoColorLabel? = nil
    var flag: PhotoFlag? = nil
    var sidecarChecked: Bool? = nil
    var sidecarFingerprint: FileFingerprint? = nil
    var burstID: URL? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var coordinatesChecked: Bool? = nil
}

/// Persists EXIF/rating results keyed by path and file fingerprint so unchanged
/// photos are not re-read through ExifTool on every launch or folder navigation.
struct MetadataCacheStore: Sendable {
    private let file: URL

    init(root: URL) {
        self.file = root.appending(path: "metadata.plist", directoryHint: .notDirectory)
    }

    func load() -> [String: MetadataRecord] {
        guard let data = try? Data(contentsOf: file),
              let records = try? PropertyListDecoder().decode([String: MetadataRecord].self, from: data) else {
            return [:]
        }
        return records
    }

    func save(_ records: [String: MetadataRecord]) {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            let data = try PropertyListEncoder().encode(records)
            try data.write(to: file, options: .atomic)
        } catch {
            // A cache write failure must never block browsing.
        }
    }
}
