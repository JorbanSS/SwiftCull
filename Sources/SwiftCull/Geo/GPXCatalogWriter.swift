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

extension EditStore {
    func writeGPS(_ item: GPXWriteItem, includeAltitude: Bool) throws {
        var fields = ["gps": CatalogEdit.position(item.coordinate.latitude, item.coordinate.longitude)]
        if includeAltitude, let elevation = item.location.elevation, elevation.isFinite {
            fields["altitude"] = String(elevation)
        }
        try write(fields, to: item.photo)
    }

    func restore(_ previous: GPXLocationSnapshot, to photo: Photo) throws {
        try write(["gps": CatalogEdit.position(previous.latitude, previous.longitude),
                   "location": previous.location ?? "", "altitude": previous.altitude.map { String($0) } ?? ""], to: photo)
    }
}
