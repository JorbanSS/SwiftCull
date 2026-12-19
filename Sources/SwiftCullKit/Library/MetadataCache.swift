import Foundation

struct FileFingerprint: Codable, Equatable, Sendable {
    let inode: UInt64
    let size: Int64
    let modifiedSeconds: Int64
    let modifiedNanoseconds: Int64

    func cacheKey(for url: URL, version: String) -> String {
        FileHash.digest("\(version)|\(inode)|\(size)|\(modifiedSeconds)|\(modifiedNanoseconds)|\(url.path)")
    }

    @concurrent
    static func readBatch(_ photos: [Photo]) async -> [URL: Self] {
        var result: [URL: Self] = [:]
        result.reserveCapacity(photos.count)
        for photo in photos {
            if Task.isCancelled { break }
            if let fingerprint = read(photo.preview) { result[photo.id] = fingerprint }
        }
        return result
    }

    static func read(_ url: URL) -> FileFingerprint? {
        // Virtual Photos assets have stable identities before an original is materialized.
        if PhotoLibraryPath.isVirtual(url) {
            let digest = FileHash.digest(PhotoPath.canonical(url).precomposedStringWithCanonicalMapping)
            let inode = UInt64(digest.prefix(16), radix: 16) ?? 1
            return FileFingerprint(inode: inode, size: 0, modifiedSeconds: 0, modifiedNanoseconds: 0)
        }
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
    var burstID: URL? = nil
    var latitude: Double? = nil
    var longitude: Double? = nil
    var coordinatesChecked: Bool? = nil
    var shutter: ShutterReading? = nil
    var shutterChecked: Bool? = nil
    var serialChecked: Bool? = nil
}

/// Only changed rows cross the writer queue. A nil value is a deletion, including
/// the old path of a moved photo. Never snapshot the whole dictionary on edit.
struct MetadataRecords {
    typealias Changes = [String: MetadataRecord?]
    private var records: [String: MetadataRecord]
    private var changes: Changes = [:]

    init(_ records: [String: MetadataRecord] = [:]) {
        self.records = records
    }

    subscript(path: String) -> MetadataRecord? {
        get { records[path] }
        set {
            records[path] = newValue
            changes.updateValue(newValue, forKey: path)
        }
    }

    @discardableResult
    mutating func removeValue(forKey path: String) -> MetadataRecord? {
        guard let record = records.removeValue(forKey: path) else { return nil }
        changes.updateValue(nil, forKey: path)
        return record
    }

    mutating func takeChanges() -> Changes {
        defer { changes = [:] }
        return changes
    }
}
