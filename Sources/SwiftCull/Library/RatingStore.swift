import Foundation

enum RatingStore {
    static var executable: URL { PhotoMetadata.executable }

    static func read(_ files: [URL], verify expected: Int? = nil) throws -> [URL: Int] {
        try readBatch(files, verify: expected).ratings
    }

    static func readBatch(_ files: [URL], verify expected: Int? = nil) throws
        -> (ratings: [URL: Int], captures: [URL: PhotoFilter.Capture], labels: [URL: PhotoColorLabel],
            addresses: [URL: PhotoAddressStore.Metadata], flags: [URL: PhotoFlag], sidecars: Set<URL>,
            embedded: [URL: SidecarMetadata], sidecarMetadata: [URL: SidecarMetadata]) {
        let sidecarByFile: [URL: URL] = files.reduce(into: [:]) { result, file in
            if let sidecar = SidecarStore.existingURL(for: file) { result[file] = sidecar }
        }
        let sidecarFiles = Array(Set(sidecarByFile.values))
        let query = files + sidecarFiles
        let fields = [
            "-IFD0:Make", "-IFD0:Model", "-ExifIFD:LensModel", "-XMP-aux:Lens",
            "-ExifIFD:DateTimeOriginal", "-ExifIFD:SubSecTimeOriginal", "-ExifIFD:CreateDate", "-IFD0:ModifyDate",
            "-ExifIFD:FocalLength", "-ExifIFD:FNumber", "-ExifIFD:ExposureTime", "-ExifIFD:ISOSpeedRatings",
            "-IFD0:Rating", "-XMP-xmp:Rating", "-XMP-xmp:Label", "-XMP-xmpDM:pick",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef", "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef",
            "-XMP-exif:GPSLatitude", "-XMP-exif:GPSLongitude", "-XMP-iptcCore:Location"
        ]
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields, files: query,
                                         allowPartial: expected == nil)
        // The entire batch may have moved to the recycle bin during a background read.
        if data.isEmpty && expected == nil && files.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
            return ([:], [:], [:], [:], [:], [], [:], [:])
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片星级。")
        }
        var rowByPath: [String: [String: Any]] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String else { continue }
            rowByPath[path] = row
        }
        var ratings: [URL: Int] = [:]
        var captures: [URL: PhotoFilter.Capture] = [:]
        var labels: [URL: PhotoColorLabel] = [:]
        var addresses: [URL: PhotoAddressStore.Metadata] = [:]
        var flags: [URL: PhotoFlag] = [:]
        var sidecars: Set<URL> = []
        var embedded: [URL: SidecarMetadata] = [:]
        var sidecarMetadata: [URL: SidecarMetadata] = [:]
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            captures[file] = PhotoFilter.Capture(row: row)
            let embeddedMeta = SidecarStore.parseEmbedded(row: row)
            embedded[file] = embeddedMeta
            let exif = row["IFD0:Rating"] as? Int
            let xmp = row["XMP-xmp:Rating"] as? Int
            let sidecarRow = sidecarByFile[file].flatMap { rowByPath[$0.path] }.flatMap { $0["Error"] == nil ? $0 : nil }
            var rating: Int
            if let sidecarRow {
                let meta = SidecarStore.parse(row: sidecarRow)
                sidecarMetadata[file] = meta
                rating = min(5, max(0, meta.rating ?? 0))
                if let label = meta.colorLabel { labels[file] = label }
                if let flag = meta.flag, flag != .unflagged { flags[file] = flag }
                addresses[file] = PhotoAddressStore.Metadata(location: meta.location,
                                                              latitude: meta.latitude, longitude: meta.longitude)
                sidecars.insert(file)
                if let expected, rating != expected {
                    throw FileIssue("\(file.lastPathComponent) 未通过星级校验。")
                }
            } else {
                rating = min(5, max(0, exif ?? xmp ?? 0))
                if let expected, exif != expected || xmp != expected {
                    throw FileIssue("\(file.lastPathComponent) 未通过星级校验。")
                }
                if let label = PhotoColorLabel(label: row["XMP-xmp:Label"] as? String) { labels[file] = label }
                if let flag = embeddedMeta.flag, flag != .unflagged { flags[file] = flag }
                addresses[file] = Self.address(from: row)
            }
            ratings[file] = rating
        }
        if expected != nil, ratings.count != files.count { throw FileIssue("无法验证所有文件，已取消写入。") }
        return (ratings, captures, labels, addresses, flags, sidecars, embedded, sidecarMetadata)
    }

    static func address(from row: [String: Any]) -> PhotoAddressStore.Metadata {
        func number(_ key: String) -> Double? {
            if let value = row[key] as? Double { return value }
            if let value = row[key] as? Int { return Double(value) }
            return (row[key] as? NSNumber)?.doubleValue
        }
        let location = (row["XMP-iptcCore:Location"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var latitude = number("XMP-exif:GPSLatitude")
        var longitude = number("XMP-exif:GPSLongitude")
        if latitude == nil, let value = number("GPS:GPSLatitude") {
            let ref = row["GPS:GPSLatitudeRef"] as? String
            latitude = ref == "S" ? -abs(value) : (ref == "N" ? abs(value) : value)
        }
        if longitude == nil, let value = number("GPS:GPSLongitude") {
            let ref = row["GPS:GPSLongitudeRef"] as? String
            longitude = ref == "W" ? -abs(value) : (ref == "E" ? abs(value) : value)
        }
        return PhotoAddressStore.Metadata(location: location.isEmpty ? nil : location,
                                          latitude: latitude, longitude: longitude)
    }

    static func write(_ stars: Int, to photo: Photo) throws {
        guard (0...5).contains(stars) else { throw FileIssue("无效的星级。") }
        try edit(stars, to: photo).write()
    }

    static func edit(_ stars: Int, to photo: Photo) -> SidecarStore.BatchEdit {
        SidecarStore.BatchEdit(photo: photo, field: .rating,
                               arguments: ["-XMP-xmp:Rating=\(stars)"]) { metadata in
            guard metadata.rating == stars else {
                throw FileIssue("\(photo.preview.lastPathComponent) 未通过星级校验。")
            }
        }
    }
}
