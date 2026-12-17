import Foundation

/// Snapshots the GPS/location fields before a batch so the whole operation can be undone once.
struct GPXLocationSnapshot: Equatable, Sendable {
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    var location: String?

    static let empty = GPXLocationSnapshot(latitude: nil, longitude: nil, altitude: nil, location: nil)

    init(latitude: Double?, longitude: Double?, altitude: Double?, location: String?) {
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.location = location
    }

    init(metadata: SidecarMetadata?) {
        self.latitude = metadata?.latitude
        self.longitude = metadata?.longitude
        self.altitude = metadata?.altitude
        let trimmed = metadata?.location?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.location = trimmed?.isEmpty == false ? trimmed : nil
    }
}

struct GPXWriteItem: Equatable, Sendable {
    let photo: Photo
    let location: GPXMatchLocation
    let previous: GPXLocationSnapshot

    var coordinate: PhotoCoordinate { location.coordinate }
}

struct GPXWriteOutcome: Sendable {
    let written: [GPXWriteItem]
    let locations: [URL: String]
    let failures: [String]
    let cancelled: Bool
}

/// Writes standard XMP GPS fields through the existing same-name sidecar pipeline only.
/// The original RAW/JPEG file is never opened for writing.
enum GPXSidecarWriter {
    static func write(_ item: GPXWriteItem, includeAltitude: Bool) throws {
        try writeGPS(location: item.location, includeAltitude: includeAltitude, to: item.photo)
    }

    static func writeGPS(location: GPXMatchLocation, includeAltitude: Bool, to photo: Photo) throws {
        let coordinate = location.coordinate
        var arguments = [
            "-XMP-exif:GPSLatitude=\(coordinate.latitude)",
            "-XMP-exif:GPSLongitude=\(coordinate.longitude)"
        ]
        if includeAltitude, let elevation = location.elevation, elevation.isFinite {
            arguments += ["-XMP-exif:GPSAltitude=\(abs(elevation))",
                          "-XMP-exif:GPSAltitudeRef=\(elevation < 0 ? 1 : 0)"]
        }
        try SidecarStore.write(to: photo, field: .gps, arguments: arguments) { metadata in
            guard let latitude = metadata.latitude, let longitude = metadata.longitude,
                  abs(latitude - coordinate.latitude) <= 0.00001,
                  abs(longitude - coordinate.longitude) <= 0.00001 else {
                throw FileIssue("\(photo.name) GPS 坐标未通过 XMP 侧车校验。")
            }
            if includeAltitude, let elevation = location.elevation, elevation.isFinite {
                guard let written = metadata.altitude, abs(written - elevation) <= 0.05 else {
                    throw FileIssue("\(photo.name) GPS 海拔未通过 XMP 侧车校验。")
                }
            }
        }
    }

    static func writeLocation(_ location: String, to photo: Photo) throws {
        let trimmed = location.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw FileIssue("地址不能为空。") }
        try SidecarStore.write(to: photo, field: .address,
                               arguments: ["-XMP-iptcCore:Location=\(trimmed)"]) { metadata in
            guard metadata.location == trimmed else {
                throw FileIssue("\(photo.name) 地名未通过 XMP 侧车校验。")
            }
        }
    }

    /// Restores the GPS/location snapshot captured before writing. Other sidecar fields are preserved.
    static func restore(_ snapshot: GPXLocationSnapshot, to photo: Photo) throws {
        var arguments: [String] = []
        if let latitude = snapshot.latitude, let longitude = snapshot.longitude {
            arguments += ["-XMP-exif:GPSLatitude=\(latitude)", "-XMP-exif:GPSLongitude=\(longitude)"]
        } else {
            arguments += ["-XMP-exif:GPSLatitude=", "-XMP-exif:GPSLongitude="]
        }
        if let altitude = snapshot.altitude {
            arguments += ["-XMP-exif:GPSAltitude=\(abs(altitude))",
                          "-XMP-exif:GPSAltitudeRef=\(altitude < 0 ? 1 : 0)"]
        } else {
            arguments += ["-XMP-exif:GPSAltitude=", "-XMP-exif:GPSAltitudeRef="]
        }
        if let location = snapshot.location, !location.isEmpty {
            arguments.append("-XMP-iptcCore:Location=\(location)")
        } else {
            arguments.append("-XMP-iptcCore:Location=")
        }
        try SidecarStore.write(to: photo, field: .gps, arguments: arguments) { metadata in
            let restoredLatitude = snapshot.latitude
            let restoredLongitude = snapshot.longitude
            if let restoredLatitude, let restoredLongitude {
                guard let latitude = metadata.latitude, let longitude = metadata.longitude,
                      abs(latitude - restoredLatitude) <= 0.00001,
                      abs(longitude - restoredLongitude) <= 0.00001 else {
                    throw FileIssue("\(photo.name) 撤销后的 GPS 坐标校验失败。")
                }
            } else if metadata.latitude != nil || metadata.longitude != nil {
                throw FileIssue("\(photo.name) 撤销后 GPS 坐标未清除。")
            }
            let expectedLocation = snapshot.location?.trimmingCharacters(in: .whitespacesAndNewlines)
            let actualLocation = metadata.location?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (expectedLocation ?? "") == (actualLocation ?? "") else {
                throw FileIssue("\(photo.name) 撤销后的地名校验失败。")
            }
        }
    }
}
