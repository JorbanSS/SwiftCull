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

/// Lightroom-compatible pick flag (-1 rejected, 0 unflagged, 1 picked).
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

/// Editable metadata values stored in Edits.sqlite.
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
        guard let pick else { return nil }
        if pick < 0 { return .rejected }
        if pick > 0 { return .picked }
        return .unflagged
    }
}

/// Existing sidecar files still travel with their photo group in the recycle bin,
/// but SwiftCull does not read or write metadata from them.
enum SidecarStore {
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
}
