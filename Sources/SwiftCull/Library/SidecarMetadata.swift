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

/// Managed metadata stored in a standard same-name XMP sidecar.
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
    enum Field { case rating, label, address, flag, gps }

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
        let data = try PhotoMetadata.run(["-q", "-j", "-n", "-G1"] + fields, files: [url], allowPartial: allowPartial)
        guard let rows = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw FileIssue("无法解析 XMP 侧车文件。")
        }
        guard let row = rows.first(where: { $0["SourceFile"] != nil }), row["Error"] == nil else {
            throw FileIssue("无法读取 \(url.lastPathComponent)。")
        }
        return parse(row: row)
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

    static func rowArguments(for metadata: SidecarMetadata, excluding field: Field) -> [String] {
        var arguments: [String] = []
        if field != .rating, let rating = metadata.rating, (0...5).contains(rating) {
            arguments.append("-XMP-xmp:Rating=\(rating)")
        }
        if field != .label, let label = metadata.label, !label.isEmpty {
            arguments.append("-XMP-xmp:Label=\(label)")
        }
        if field != .address {
            if let location = metadata.location, !location.isEmpty {
                arguments.append("-XMP-iptcCore:Location=\(location)")
            }
            if field != .gps {
                if let latitude = metadata.latitude, let longitude = metadata.longitude {
                    arguments += ["-XMP-exif:GPSLatitude=\(latitude)", "-XMP-exif:GPSLongitude=\(longitude)"]
                }
                if let altitude = metadata.altitude {
                    arguments += ["-XMP-exif:GPSAltitude=\(abs(altitude))",
                                  "-XMP-exif:GPSAltitudeRef=\(altitude < 0 ? 1 : 0)"]
                }
            }
        }
        if field != .flag, let pick = metadata.pick {
            arguments.append("-XMP-xmpDM:pick=\(pick)")
        }
        return arguments
    }

    private static func embeddedMetadata(for photo: Photo) -> SidecarMetadata {
        // Seed a newly created sidecar with metadata already embedded in the original file.
        guard let data = try? PhotoMetadata.run([
            "-q", "-j", "-n", "-G1",
            "-IFD0:Rating", "-XMP-xmp:Rating", "-XMP-xmp:Label", "-XMP-xmpDM:pick",
            "-GPS:GPSLatitude", "-GPS:GPSLatitudeRef", "-GPS:GPSLongitude", "-GPS:GPSLongitudeRef",
            "-XMP-exif:GPSLatitude", "-XMP-exif:GPSLongitude", "-XMP-iptcCore:Location"
        ], files: [photo.preview], allowPartial: true),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let row = rows.first(where: { $0["SourceFile"] != nil && $0["Error"] == nil }) else {
            return SidecarMetadata()
        }
        return parseEmbedded(row: row)
    }

    static func arguments(for metadata: SidecarMetadata) -> [String] {
        var arguments: [String] = []
        if let rating = metadata.rating, (0...5).contains(rating) {
            arguments.append("-XMP-xmp:Rating=\(rating)")
        }
        if let label = metadata.label, !label.isEmpty {
            arguments.append("-XMP-xmp:Label=\(label)")
        }
        if let location = metadata.location, !location.isEmpty {
            arguments.append("-XMP-iptcCore:Location=\(location)")
        }
        if let latitude = metadata.latitude {
            arguments.append("-XMP-exif:GPSLatitude=\(latitude)")
        }
        if let longitude = metadata.longitude {
            arguments.append("-XMP-exif:GPSLongitude=\(longitude)")
        }
        if let altitude = metadata.altitude {
            arguments += ["-XMP-exif:GPSAltitude=\(abs(altitude))",
                          "-XMP-exif:GPSAltitudeRef=\(altitude < 0 ? 1 : 0)"]
        }
        if let pick = metadata.pick {
            arguments.append("-XMP-xmpDM:pick=\(pick)")
        }
        return arguments
    }

    private static let emptyPacket = """
    <?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="SwiftCull">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="" xmlns:xmp="http://ns.adobe.com/xap/1.0/"/>
     </rdf:RDF>
    </x:xmpmeta>
    <?xpacket end="w"?>
    """

    /// Atomically update only the sidecar file; the original photo is never opened for writing.
    static func write(to photo: Photo, field: Field, arguments: [String],
                      verify: (SidecarMetadata) throws -> Void) throws {
        try update(photo, field: field, expected: nil, arguments: arguments, verify: verify)
    }

    static func migrate(_ photo: Photo, expected: SidecarMetadata?, arguments: [String],
                        verify: (SidecarMetadata) throws -> Void) throws {
        try update(photo, field: nil, expected: expected, arguments: arguments, verify: verify)
    }

    // Serialize edits to the same packet without making unrelated folders wait on ExifTool.
    private static let locks = (0..<32).map { _ in NSLock() }

    private static func update(_ photo: Photo, field: Field?, expected: SidecarMetadata?,
                               arguments: [String], verify: (SidecarMetadata) throws -> Void) throws {
        let key = (photo.raw ?? photo.preview).deletingPathExtension().standardizedFileURL.path.lowercased()
        let lock = locks[Int(UInt(bitPattern: key.hashValue) % UInt(locks.count))]
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        let target = url(for: photo)
        let existed = fm.fileExists(atPath: target.path)
        if existed { try FileIssue.checkFile(target) }
        let current = existed ? try read(at: target) : nil
        // A scan may have started before a manual edit or a move. Never apply a stale migration.
        if field == nil {
            guard current == expected, fm.fileExists(atPath: photo.preview.path) else { return }
        }
        if let current, (try? verify(current)) != nil { return }
        let folder = target.deletingLastPathComponent()
        let staging = folder.appending(path: ".SwiftCull-sidecar-\(UUID()).xmp", directoryHint: .notDirectory)
        defer { try? fm.removeItem(at: staging) }
        if existed {
            try fm.copyItem(at: target, to: staging)
        }
        var values = arguments
        if !existed {
            let seed = field.map { rowArguments(for: embeddedMetadata(for: photo), excluding: $0) } ?? []
            values = seed + arguments.filter { !$0.hasSuffix("=") }
        }
        if values.isEmpty {
            try Data(emptyPacket.utf8).write(to: staging, options: .atomic)
        } else {
            _ = try PhotoMetadata.run(["-overwrite_original"] + values, files: [staging])
        }
        let written = try read(at: staging, allowPartial: false)
        try verify(written)
        if existed {
            guard renamex_np(staging.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw FileIssue("无法安全写入 \(target.lastPathComponent)。\(String(cString: strerror(errno)))")
            }
        } else {
            try fm.moveItem(at: staging, to: target)
        }
    }
}
