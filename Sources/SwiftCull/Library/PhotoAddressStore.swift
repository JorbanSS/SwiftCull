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

}
