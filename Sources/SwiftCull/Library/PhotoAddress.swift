import CoreLocation
import Foundation
import MapKit

struct PhotoAddress: Codable, Equatable, Hashable, Sendable {
    var name: String
    var formatted: String
    var latitude: Double?
    var longitude: Double?

    init(name: String = "", formatted: String, latitude: Double? = nil, longitude: Double? = nil) {
        self.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        self.formatted = formatted.trimmingCharacters(in: .whitespacesAndNewlines)
        if let latitude, let longitude, (-90...90).contains(latitude), (-180...180).contains(longitude) {
            self.latitude = latitude
            self.longitude = longitude
        } else {
            self.latitude = nil
            self.longitude = nil
        }
    }

    var query: String {
        formatted.split(whereSeparator: { $0.isNewline })
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude,
              (-90...90).contains(latitude), (-180...180).contains(longitude) else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

enum PhotoAddressFactory {
    static func mapItem(_ item: MKMapItem, fallbackTitle: String = "", fallbackSubtitle: String = "") -> PhotoAddress? {
        let title = (item.name ?? fallbackTitle).trimmingCharacters(in: .whitespacesAndNewlines)
        var text = item.address?.fullAddress ?? ""
        if text.isEmpty {
            text = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true) ?? ""
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var hasAddress = !text.isEmpty
        if text.isEmpty {
            text = [fallbackTitle, fallbackSubtitle]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: "，")
            hasAddress = false
        }
        guard !text.isEmpty else { return nil }
        let coordinate = item.location.coordinate
        let name = hasAddress && title != text ? title : ""
        return PhotoAddress(name: name, formatted: text,
                            latitude: coordinate.latitude, longitude: coordinate.longitude)
    }
}
