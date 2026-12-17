import MapKit
import SwiftUI

/// Lightweight map used in the GPX match preview: draws track polylines and matched photo points.
struct GPXPreviewMap: NSViewRepresentable {
    let tracks: [GPXTrack]
    let matches: [PhotoCoordinate]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.showsScale = false
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        map.pointOfInterestFilter = .excludingAll
        return map
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        let coordinator = context.coordinator
        let trackSignature = tracks.map { "\($0.points.count):\($0.points.first?.latitude ?? 0):\($0.points.last?.longitude ?? 0)" }
        if coordinator.trackSignature != trackSignature {
            coordinator.trackSignature = trackSignature
            mapView.removeOverlays(mapView.overlays)
            for track in tracks {
                let coordinates = track.points.compactMap(\.coordinate).map(\.clLocationCoordinate)
                guard coordinates.count > 1 else { continue }
                let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
                mapView.addOverlay(polyline)
            }
            coordinator.points = []
        }
        let matchSignature = matches.map { "\($0.latitude),\($0.longitude)" }
        if coordinator.matchSignature != matchSignature {
            coordinator.matchSignature = matchSignature
            mapView.removeAnnotations(coordinator.points)
            coordinator.points = matches.map { coordinate in
                GPXPreviewPointAnnotation(coordinate: coordinate.clLocationCoordinate)
            }
            mapView.addAnnotations(coordinator.points)
        }
        if !coordinator.didFit && (!tracks.isEmpty || !matches.isEmpty) {
            coordinator.didFit = true
            DispatchQueue.main.async {
                coordinator.fit(mapView)
            }
        }
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        var points: [GPXPreviewPointAnnotation] = []
        var trackSignature: [String] = []
        var matchSignature: [String] = []
        var didFit = false

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.75)
            renderer.lineWidth = 2.5
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            guard annotation is GPXPreviewPointAnnotation else { return nil }
            let identifier = "gpx-preview-point"
            let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier)
                ?? MKAnnotationView(annotation: annotation, reuseIdentifier: identifier)
            view.annotation = annotation
            view.canShowCallout = false
            view.wantsLayer = true
            view.frame = CGRect(x: 0, y: 0, width: 10, height: 10)
            view.layer?.cornerRadius = 5
            view.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
            view.layer?.borderWidth = 1.5
            view.layer?.borderColor = NSColor.white.cgColor
            return view
        }

        func fit(_ mapView: MKMapView) {
            var rect = MKMapRect.null
            for overlay in mapView.overlays {
                if let polyline = overlay as? MKPolyline {
                    rect = rect.union(polyline.boundingMapRect)
                }
            }
            for annotation in points {
                let point = MKMapPoint(annotation.coordinate)
                rect = rect.union(MKMapRect(origin: point, size: MKMapSize(width: 1, height: 1)))
            }
            guard !rect.isNull else { return }
            let width = max(rect.width, 1)
            let height = max(rect.height, 1)
            let padded = rect.insetBy(dx: -width * 0.18 - 500, dy: -height * 0.18 - 500)
            mapView.setVisibleMapRect(padded, edgePadding: NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24), animated: false)
        }
    }
}

final class GPXPreviewPointAnnotation: NSObject, MKAnnotation {
    let coordinate: CLLocationCoordinate2D
    init(coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
}
