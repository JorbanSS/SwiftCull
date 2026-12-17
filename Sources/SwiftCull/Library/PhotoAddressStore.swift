import Foundation

enum PhotoAddressStore {
    struct Metadata: Equatable, Sendable {
        var location: String?
        var latitude: Double?
        var longitude: Double?

        var address: PhotoAddress? {
            guard let location, !location.isEmpty else { return nil }
            return PhotoAddress(formatted: location, latitude: latitude, longitude: longitude)
        }
    }

    static func read(_ files: [URL], allowPartial: Bool = true) throws -> [URL: Metadata] {
        guard !files.isEmpty else { return [:] }
        let sidecarByFile: [URL: URL] = files.reduce(into: [:]) { result, file in
            if let sidecar = SidecarStore.existingURL(for: file) { result[file] = sidecar }
        }
        let query = files + Array(Set(sidecarByFile.values))
        let data = try PhotoMetadata.run([
            "-q", "-j", "-n", "-G1",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef",
            "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef",
            "-XMP-exif:GPSLatitude", "-XMP-exif:GPSLongitude",
            "-XMP-iptcCore:Location"
        ], files: query, allowPartial: allowPartial)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片地址。")
        }
        var rowByPath: [String: [String: Any]] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String else { continue }
            rowByPath[path] = row
        }
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        var result: [URL: Metadata] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            if let sidecar = sidecarByFile[file], let sidecarRow = rowByPath[sidecar.path], sidecarRow["Error"] == nil {
                let meta = SidecarStore.parse(row: sidecarRow)
                result[file] = Metadata(location: meta.location, latitude: meta.latitude, longitude: meta.longitude)
            } else {
                result[file] = RatingStore.address(from: row)
            }
        }
        return result
    }

    static func write(_ address: PhotoAddress?, to photo: Photo) throws {
        let failures = write(address, to: [photo])
        if let failure = failures.first { throw FileIssue(failure.message) }
    }

    /// Writes the same address to many photos in one ExifTool batch, returning per-photo failures.
    static func write(_ address: PhotoAddress?, to photos: [Photo]) -> [(photo: Photo, message: String)] {
        guard !photos.isEmpty else { return [] }
        if let address, address.formatted.isEmpty {
            return photos.map { ($0, "地址不能为空。") }
        }
        var arguments = [
            "-XMP-exif:GPSLatitude=", "-XMP-exif:GPSLongitude=",
            "-XMP-exif:GPSAltitude=", "-XMP-exif:GPSAltitudeRef=", "-XMP-iptcCore:Location="
        ]
        if let address {
            arguments.append("-XMP-iptcCore:Location=\(address.formatted)")
            if let latitude = address.latitude, let longitude = address.longitude {
                arguments += ["-XMP-exif:GPSLatitude=\(latitude)", "-XMP-exif:GPSLongitude=\(longitude)"]
            }
        }
        let edits = photos.map { photo in
            SidecarStore.BatchEdit(photo: photo, field: .address, arguments: arguments) { metadata in
                guard matches(Metadata(location: metadata.location,
                                       latitude: metadata.latitude, longitude: metadata.longitude), address) else {
                    throw FileIssue("\(photo.preview.lastPathComponent) 未通过 XMP 侧车地址校验。")
                }
            }
        }
        return SidecarStore.writeBatch(edits).map { (photos[$0.index], $0.message) }
    }

    private static func matches(_ value: Metadata, _ address: PhotoAddress?) -> Bool {
        guard let address else {
            return value.location == nil && value.latitude == nil && value.longitude == nil
        }
        guard value.location == address.formatted else { return false }
        if let latitude = address.latitude, let longitude = address.longitude {
            guard let actualLatitude = value.latitude, let actualLongitude = value.longitude else { return false }
            return abs(actualLatitude - latitude) < 0.00001 && abs(actualLongitude - longitude) < 0.00001
        }
        return value.latitude == nil && value.longitude == nil
    }
}
