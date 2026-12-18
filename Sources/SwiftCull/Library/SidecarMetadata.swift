import Foundation

enum PhotoColorLabel: String, Codable, CaseIterable, Sendable {
    case red = "Red"
    case yellow = "Yellow"
    case green = "Green"
    case blue = "Blue"
    case purple = "Purple"

    init?(label: String?) {
        guard let value = label?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !value.isEmpty else { return nil }
        switch value {
        case "red", "红", "红色": self = .red
        case "yellow", "黄", "黄色": self = .yellow
        case "green", "绿", "绿色": self = .green
        case "blue", "蓝", "蓝色": self = .blue
        case "purple", "紫", "紫色", "violet", "magenta": self = .purple
        default: return nil
        }
    }

    var title: String {
        switch self {
        case .red: "红色"
        case .yellow: "黄色"
        case .green: "绿色"
        case .blue: "蓝色"
        case .purple: "紫色"
        }
    }

    /// Lightroom Classic color label shortcuts: 6 Red, 7 Yellow, 8 Green, 9 Blue.
    static let shortcutOrder: [PhotoColorLabel] = [.red, .yellow, .green, .blue]

    var shortcutKey: Character? {
        switch self {
        case .red: "6"
        case .yellow: "7"
        case .green: "8"
        case .blue: "9"
        case .purple: nil
        }
    }
}

/// Lightroom-compatible pick flag stored as xmpDM:pick (-1 rejected, 0 unflagged, 1 picked).
enum PhotoFlag: Int, Codable, CaseIterable, Sendable {
    case rejected = -1
    case unflagged = 0
    case picked = 1

    var title: String {
        switch self {
        case .rejected: "已排除"
        case .unflagged: "未标旗"
        case .picked: "已选取"
        }
    }
}

/// Values read from a source image or an existing external XMP packet.
struct SidecarMetadata: Equatable, Sendable {
    var rating: Int?
    var label: String?
    var location: String?
    var latitude: Double?
    var longitude: Double?
    var pick: Int? = nil
    var altitude: Double? = nil

    var colorLabel: PhotoColorLabel? { PhotoColorLabel(label: label) }
    var address: PhotoAddress? {
        guard let location, !location.isEmpty else { return nil }
        return PhotoAddress(formatted: location, latitude: latitude, longitude: longitude)
    }
    var flag: PhotoFlag? {
        if let pick {
            if pick < 0 { return .rejected }
            if pick > 0 { return .picked }
            return .unflagged
        }
        // Adobe XMP also allows xmp:Rating=-1 for rejected photos.
        return rating == -1 ? .rejected : nil
    }
}

enum SidecarStore {
    static let fields = [
        "-XMP-xmp:Rating", "-XMP-xmp:Label", "-XMP-xmpDM:pick",
        "-XMP-exif:GPSLatitude", "-XMP-exif:GPSLongitude",
        "-XMP-exif:GPSAltitude", "-XMP-exif:GPSAltitudeRef",
        "-XMP-iptcCore:Location"
    ]

    static func existingURL(for source: URL) -> URL? {
        let base = source.deletingPathExtension()
        let fm = FileManager.default
        for ext in ["xmp", "XMP"] {
            let candidate = base.appendingPathExtension(ext)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    static func url(for source: URL) -> URL {
        existingURL(for: source) ?? source.deletingPathExtension().appendingPathExtension("xmp")
    }

    static func url(for photo: Photo) -> URL {
        url(for: photo.raw ?? photo.preview)
    }

    static func exists(for source: URL) -> Bool {
        existingURL(for: source) != nil
    }

    static func parse(row: [String: Any]) -> SidecarMetadata {
        func number(_ key: String) -> Double? {
            if let value = row[key] as? Double { return value }
            if let value = row[key] as? Int { return Double(value) }
            return (row[key] as? NSNumber)?.doubleValue
        }
        let location = (row["XMP-iptcCore:Location"] as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pick = (row["XMP-xmpDM:Pick"] as? Int) ?? (row["XMP-xmpDM:pick"] as? Int)
            ?? (row["XMP-xmpDM:Pick"] as? NSNumber)?.intValue
            ?? (row["XMP-xmpDM:pick"] as? NSNumber)?.intValue
        var altitude = number("XMP-exif:GPSAltitude")
        if let value = altitude {
            let reference = row["XMP-exif:GPSAltitudeRef"]
            let below: Bool = {
                if let number = reference as? NSNumber { return number.intValue == 1 }
                if let text = reference as? String {
                    return text == "1" || text.localizedCaseInsensitiveContains("below")
                }
                return false
            }()
            altitude = below ? -abs(value) : abs(value)
        }
        return SidecarMetadata(rating: row["XMP-xmp:Rating"] as? Int,
                               label: (row["XMP-xmp:Label"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                               location: location.isEmpty ? nil : location,
                               latitude: number("XMP-exif:GPSLatitude"),
                               longitude: number("XMP-exif:GPSLongitude"),
                               pick: pick,
                               altitude: altitude)
    }

    static func read(at url: URL, allowPartial: Bool = true) throws -> SidecarMetadata {
        let parsed = parseRows([url], allowPartial: allowPartial)
        if let metadata = parsed.metadata[url] { return metadata }
        throw FileIssue(parsed.errors[url] ?? "无法读取 \(url.lastPathComponent)。")
    }

    private static func parseRows(_ urls: [URL], allowPartial: Bool)
        -> (metadata: [URL: SidecarMetadata], errors: [URL: String]) {
        var metadata: [URL: SidecarMetadata] = [:]
        var errors: [URL: String] = [:]
        guard !urls.isEmpty else { return (metadata, errors) }
        do {
            let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields,
                                             files: urls, allowPartial: allowPartial)
            guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
                throw FileIssue("无法解析 XMP 侧车文件。")
            }
            var rowsByPath: [String: [String: Any]] = [:]
            for row in rows {
                guard let path = row["SourceFile"] as? String else { continue }
                rowsByPath[path] = row
            }
            for url in urls {
                guard let row = rowsByPath[url.path] else {
                    errors[url] = "无法读取 \(url.lastPathComponent)。"
                    continue
                }
                if let error = row["Error"] as? String {
                    errors[url] = error.isEmpty ? "无法读取 \(url.lastPathComponent)。" : error
                } else {
                    metadata[url] = parse(row: row)
                }
            }
        } catch {
            for url in urls { errors[url] = error.localizedDescription }
        }
        return (metadata, errors)
    }

    static func parseEmbedded(row: [String: Any]) -> SidecarMetadata {
        let parsed = parse(row: row)
        let embeddedRating = row["IFD0:Rating"] as? Int
        var latitude = parsed.latitude
        var longitude = parsed.longitude
        func number(_ key: String) -> Double? {
            if let value = row[key] as? Double { return value }
            if let value = row[key] as? Int { return Double(value) }
            return (row[key] as? NSNumber)?.doubleValue
        }
        if latitude == nil, let value = number("GPS:GPSLatitude") {
            let ref = row["GPS:GPSLatitudeRef"] as? String
            latitude = ref == "S" ? -abs(value) : (ref == "N" ? abs(value) : value)
        }
        if longitude == nil, let value = number("GPS:GPSLongitude") {
            let ref = row["GPS:GPSLongitudeRef"] as? String
            longitude = ref == "W" ? -abs(value) : (ref == "E" ? abs(value) : value)
        }
        return SidecarMetadata(rating: embeddedRating ?? parsed.rating,
                               label: parsed.label,
                               location: parsed.location,
                               latitude: latitude,
                               longitude: longitude,
                               pick: parsed.pick)
    }

}
