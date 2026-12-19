import CoreLocation
import Foundation

/// A validated WGS-84 coordinate stored in Edits.sqlite, sidecar previews and GPX archives.
struct PhotoCoordinate: Codable, Equatable, Hashable, Sendable {
    var latitude: Double
    var longitude: Double

    init?(latitude: Double, longitude: Double) {
        guard latitude.isFinite, longitude.isFinite,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        self.latitude = latitude
        self.longitude = longitude
    }

    var clLocationCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// Same ~100 m grid used to deduplicate reverse geocoding requests and cache entries.
    var geocodeKey: String {
        String(format: "%.3f,%.3f", latitude, longitude)
    }

    func distance(to other: PhotoCoordinate) -> CLLocationDistance {
        CLLocation(latitude: latitude, longitude: longitude)
            .distance(from: CLLocation(latitude: other.latitude, longitude: other.longitude))
    }
}
