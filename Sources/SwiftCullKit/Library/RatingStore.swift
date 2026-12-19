import Foundation

enum RatingStore {
    static var executable: URL { PhotoMetadata.executable }

    struct Batch: Sendable {
        var captures: [URL: PhotoFilter.Capture] = [:]
        var addresses: [URL: PhotoAddressStore.Metadata] = [:]
    }

    static func readBatch(_ files: [URL]) throws -> Batch {
        let fields = [
            "-IFD0:Make", "-IFD0:Model", "-ExifIFD:LensModel",
            "-ExifIFD:DateTimeOriginal", "-ExifIFD:SubSecTimeOriginal", "-ExifIFD:CreateDate", "-IFD0:ModifyDate",
            "-ExifIFD:FocalLength", "-ExifIFD:FNumber", "-ExifIFD:ExposureTime", "-ExifIFD:ISOSpeedRatings",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef", "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef",
            "-ExifIFD:SerialNumber",
            "-Nikon:SerialNumber",
            "-Canon:SerialNumber", "-Canon:InternalSerialNumber",
            "-Sony:SerialNumber", "-Sony:InternalSerialNumber",
            "-Pentax:SerialNumber", "-Pentax:InternalSerialNumber",
            "-FujiFilm:InternalSerialNumber"
        ]
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields, files: files, allowPartial: true)
        // The entire batch may have moved to the recycle bin during a background read.
        if data.isEmpty && files.allSatisfy({ !FileManager.default.fileExists(atPath: $0.path) }) {
            return Batch()
        }
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片元数据。")
        }
        var batch = Batch()
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            batch.captures[file] = PhotoFilter.Capture(row: row)
            batch.addresses[file] = Self.address(from: row)
        }
        return batch
    }

    static func address(from row: [String: Any]) -> PhotoAddressStore.Metadata {
        func number(_ key: String) -> Double? {
            if let value = row[key] as? Double { return value }
            if let value = row[key] as? Int { return Double(value) }
            return (row[key] as? NSNumber)?.doubleValue
        }
        var latitude: Double?
        if let value = number("GPS:GPSLatitude") {
            let ref = row["GPS:GPSLatitudeRef"] as? String
            latitude = ref == "S" ? -abs(value) : (ref == "N" ? abs(value) : value)
        }
        var longitude: Double?
        if let value = number("GPS:GPSLongitude") {
            let ref = row["GPS:GPSLongitudeRef"] as? String
            longitude = ref == "W" ? -abs(value) : (ref == "E" ? abs(value) : value)
        }
        return PhotoAddressStore.Metadata(location: nil, latitude: latitude, longitude: longitude)
    }
}
