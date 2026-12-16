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
        let data = try PhotoMetadata.run([
            "-q", "-j", "-n", "-G1",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef",
            "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef",
            "-XMP-iptcCore:Location"
        ], files: files, allowPartial: allowPartial)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析照片地址。")
        }
        let lookup = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        var result: [URL: Metadata] = [:]
        for row in rows {
            guard let path = row["SourceFile"] as? String, let file = lookup[path], row["Error"] == nil else { continue }
            let location = (row["XMP-iptcCore:Location"] as? String ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var latitude = number(row["GPS:GPSLatitude"])
            var longitude = number(row["GPS:GPSLongitude"])
            if let value = latitude {
                let ref = row["GPS:GPSLatitudeRef"] as? String
                latitude = ref == "S" ? -abs(value) : (ref == "N" ? abs(value) : value)
            }
            if let value = longitude {
                let ref = row["GPS:GPSLongitudeRef"] as? String
                longitude = ref == "W" ? -abs(value) : (ref == "E" ? abs(value) : value)
            }
            result[file] = Metadata(location: location.isEmpty ? nil : location,
                                    latitude: latitude, longitude: longitude)
        }
        return result
    }

    static func write(_ address: PhotoAddress?, to photo: Photo) throws {
        if let address, address.formatted.isEmpty { throw FileIssue("地址不能为空。") }
        try PhotoMetadata.edit(photo, arguments: arguments(for: address)) { copies in
            let values = try read(copies, allowPartial: false)
            guard values.count == copies.count else {
                throw FileIssue("无法验证照片地址写入结果。")
            }
            for copy in copies {
                guard let value = values[copy], matches(value, address) else {
                    throw FileIssue("\(copy.lastPathComponent) 未通过地址校验。")
                }
            }
        }
    }

    private static func arguments(for address: PhotoAddress?) -> [String] {
        var arguments = [
            "-overwrite_original_in_place",
            "-GPS:GPSLatitude=", "-GPS:GPSLatitudeRef=",
            "-GPS:GPSLongitude=", "-GPS:GPSLongitudeRef=",
            "-XMP-exif:GPSLatitude=", "-XMP-exif:GPSLongitude=",
            "-XMP-iptcCore:Location="
        ]
        guard let address else { return arguments }
        arguments.append("-XMP-iptcCore:Location=\(address.formatted)")
        if let latitude = address.latitude, let longitude = address.longitude {
            let latRef = latitude < 0 ? "S" : "N"
            let lonRef = longitude < 0 ? "W" : "E"
            arguments += [
                "-GPS:GPSLatitude=\(abs(latitude))",
                "-GPS:GPSLatitudeRef=\(latRef)",
                "-GPS:GPSLongitude=\(abs(longitude))",
                "-GPS:GPSLongitudeRef=\(lonRef)",
                "-XMP-exif:GPSLatitude=\(latitude)",
                "-XMP-exif:GPSLongitude=\(longitude)"
            ]
        }
        return arguments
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

    private static func number(_ value: Any?) -> Double? {
        if let value = value as? Double { return value }
        if let value = value as? Int { return Double(value) }
        return (value as? NSNumber)?.doubleValue
    }
}
