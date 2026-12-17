import CoreLocation
import Foundation
import MapKit

/// Serial, rate-limited reverse geocoder. Results are cached by the caller in Library.json
/// and deduplicated on a ~100 m grid before ever reaching Apple's geocoding service.
actor PlaceGeocoder {
    private var lastRequest: ContinuousClock.Instant?
    private let minimumInterval: Duration

    init(minimumInterval: Duration = .milliseconds(350)) {
        self.minimumInterval = minimumInterval
    }

    func placeName(for coordinate: PhotoCoordinate) async -> String? {
        if let lastRequest {
            let elapsed = lastRequest.duration(to: .now)
            if elapsed < minimumInterval {
                do { try await Task.sleep(for: minimumInterval - elapsed) } catch { return nil }
            }
        }
        lastRequest = .now
        let location = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        guard let request = MKReverseGeocodingRequest(location: location) else { return nil }
        request.preferredLocale = Locale(identifier: "zh_CN")
        do {
            let items = try await request.mapItems
            guard let item = items.first else { return nil }
            if let address = item.address?.fullAddress {
                let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
            if let text = item.addressRepresentations?.fullAddress(includingRegion: true, singleLine: true)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            let name = (item.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? nil : name
        } catch {
            // Offline or throttled: silently leave the location field untouched.
            return nil
        }
    }
}
