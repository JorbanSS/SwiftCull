import AppKit
import MapKit
import SwiftUI

struct FootprintMKMapView: NSViewRepresentable {
    let entries: [FootprintPhoto]
    let tracks: [GPXArchivedTrack]
    let showTracks: Bool
    let focusTrackID: UUID?
    let focusToken: Int
    let initialCamera: FootprintMapCamera?
    let onCameraChange: (FootprintMapCamera) -> Void
    let cache: PreviewCache
    let library: Library
    let onCluster: ([FootprintPhoto]) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> MKMapView {
        let map = MKMapView()
        map.delegate = context.coordinator
        map.showsCompass = false
        map.showsScale = true
        map.showsZoomControls = false
        map.showsPitchControl = false
        map.preferredConfiguration = Self.standardConfiguration()
        map.isZoomEnabled = true
        map.isScrollEnabled = true
        map.isRotateEnabled = false
        map.isPitchEnabled = false
        Self.installControls(on: map)
        map.register(FootprintPhotoAnnotationView.self,
                     forAnnotationViewWithReuseIdentifier: "SwiftCull.FootprintPhoto")
        map.register(FootprintClusterAnnotationView.self,
                     forAnnotationViewWithReuseIdentifier: "SwiftCull.FootprintCluster")
        context.coordinator.mapView = map
        return map
    }

    func updateNSView(_ mapView: MKMapView, context: Context) {
        context.coordinator.update(entries: entries, tracks: tracks, showTracks: showTracks,
                                   focusTrackID: focusTrackID, focusToken: focusToken,
                                   initialCamera: initialCamera, onCameraChange: onCameraChange,
                                   cache: cache, library: library, onCluster: onCluster, mapView: mapView)
    }

    /// Uses MapKit's own control views and stacks them in one column at the bottom-right.
    private static func installControls(on map: MKMapView) {
        let zoom = MKZoomControl(mapView: map)
        let compass = MKCompassButton(mapView: map)
        compass.compassVisibility = .visible
        compass.setAccessibilityLabel("指南针")
        zoom.setAccessibilityLabel("缩放地图")
        for control in [zoom, compass] {
            control.translatesAutoresizingMaskIntoConstraints = false
            map.addSubview(control)
        }
        NSLayoutConstraint.activate([
            zoom.trailingAnchor.constraint(equalTo: map.trailingAnchor, constant: -12),
            zoom.bottomAnchor.constraint(equalTo: map.bottomAnchor, constant: -12),
            compass.trailingAnchor.constraint(equalTo: zoom.trailingAnchor),
            compass.bottomAnchor.constraint(equalTo: zoom.topAnchor, constant: -8)
        ])
    }

    private static func standardConfiguration() -> MKStandardMapConfiguration {
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat)
        configuration.pointOfInterestFilter = .excludingAll
        return configuration
    }

    static func dismantleNSView(_ nsView: MKMapView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator: NSObject, MKMapViewDelegate {
        weak var mapView: MKMapView?
        private var entriesByID: [URL: FootprintPhoto] = [:]
        private var annotationByID: [URL: FootprintPhotoAnnotation] = [:]
        private var renderedTrackSignature = ""
        private var lastFocusToken: Int
        private var cache: PreviewCache?
        private var library: Library?
        private var onCluster: ([FootprintPhoto]) -> Void
        private var initialCamera: FootprintMapCamera?
        private var onCameraChange: ((FootprintMapCamera) -> Void)?
        private var didApplyInitialCamera = false
        private var popover: NSPopover?

        private var reduceMotion: Bool {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        }

        init(_ parent: FootprintMKMapView) {
            lastFocusToken = parent.focusToken
            onCluster = parent.onCluster
            cache = parent.cache
            library = parent.library
            initialCamera = parent.initialCamera
            onCameraChange = parent.onCameraChange
            super.init()
            renderedTrackSignature = ""
        }

        func update(entries: [FootprintPhoto], tracks: [GPXArchivedTrack], showTracks: Bool,
                    focusTrackID: UUID?, focusToken: Int,
                    initialCamera: FootprintMapCamera?, onCameraChange: @escaping (FootprintMapCamera) -> Void,
                    cache: PreviewCache, library: Library,
                    onCluster: @escaping ([FootprintPhoto]) -> Void, mapView: MKMapView) {
            self.cache = cache
            self.library = library
            self.onCluster = onCluster
            self.onCameraChange = onCameraChange
            self.mapView = mapView
            if !didApplyInitialCamera { self.initialCamera = initialCamera }

            updateAnnotations(entries, mapView: mapView)

            let signature = trackSignature(tracks: tracks, show: showTracks)
            if signature != renderedTrackSignature {
                renderedTrackSignature = signature
                mapView.removeOverlays(mapView.overlays)
                if showTracks {
                    for track in tracks {
                        let coordinates = track.points.compactMap(\.coordinate).map(\.clLocationCoordinate)
                        guard coordinates.count > 1 else { continue }
                        let polyline = MKPolyline(coordinates: coordinates, count: coordinates.count)
                        polyline.title = "track:\(track.id.uuidString)"
                        mapView.addOverlay(polyline)
                    }
                }
            }

            if !didApplyInitialCamera {
                if let initialCamera {
                    didApplyInitialCamera = true
                    apply(camera: initialCamera, to: mapView)
                } else if !entries.isEmpty {
                    didApplyInitialCamera = true
                    fit(mapView, includeTracks: showTracks && !mapView.overlays.isEmpty, animated: false)
                } else if showTracks, !mapView.overlays.isEmpty {
                    didApplyInitialCamera = true
                    fit(mapView, includeTracks: true, animated: false)
                }
            }

            if focusToken != lastFocusToken {
                lastFocusToken = focusToken
                if let focusTrackID,
                   let overlay = mapView.overlays.compactMap({ $0 as? MKPolyline }).first(where: {
                       $0.title == "track:\(focusTrackID.uuidString)"
                   }) {
                    mapView.setVisibleMapRect(overlay.boundingMapRect,
                                              edgePadding: NSEdgeInsets(top: 10, left: 14, bottom: 14, right: 14),
                                              animated: !reduceMotion)
                } else if focusTrackID == nil {
                    fit(mapView, includeTracks: false, animated: true)
                }
            }
        }

        private func updateAnnotations(_ entries: [FootprintPhoto], mapView: MKMapView) {
            let newByID = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            var removed: [FootprintPhotoAnnotation] = []
            for (id, annotation) in annotationByID {
                guard let incoming = newByID[id] else {
                    annotationByID.removeValue(forKey: id)
                    removed.append(annotation)
                    continue
                }
                let coordinate = incoming.coordinate
                if abs(annotation.coordinate.latitude - coordinate.latitude) > 1e-9
                    || abs(annotation.coordinate.longitude - coordinate.longitude) > 1e-9 {
                    annotationByID.removeValue(forKey: id)
                    removed.append(annotation)
                }
            }
            if !removed.isEmpty {
                closePopover()
                mapView.removeAnnotations(removed)
            }
            for entry in entries where annotationByID[entry.id] == nil {
                let annotation = FootprintPhotoAnnotation(entry: entry)
                annotationByID[entry.id] = annotation
                mapView.addAnnotation(annotation)
            }
            entriesByID = newByID
        }

        private func apply(camera: FootprintMapCamera, to mapView: MKMapView) {
            let span = MKCoordinateSpan(latitudeDelta: max(camera.latitudeDelta, 0.0001),
                                        longitudeDelta: max(camera.longitudeDelta, 0.0001))
            mapView.setRegion(MKCoordinateRegion(center: camera.center.clLocationCoordinate, span: span),
                              animated: false)
        }

        private func trackSignature(tracks: [GPXArchivedTrack], show: Bool) -> String {
            guard show else { return "hidden" }
            return tracks.map { "\($0.id.uuidString):\($0.points.count)" }.joined(separator: ",")
        }

        func teardown() {
            closePopover()
            mapView?.delegate = nil
        }

        private func closePopover() {
            popover?.close()
            popover = nil
        }

        private func fit(_ mapView: MKMapView, includeTracks: Bool, animated: Bool) {
            let pointAnnotations = mapView.annotations.compactMap { $0 as? FootprintPhotoAnnotation }
            if pointAnnotations.count == 1, !includeTracks {
                let coordinate = pointAnnotations[0].coordinate
                mapView.setRegion(MKCoordinateRegion(center: coordinate,
                                                     latitudinalMeters: 1500, longitudinalMeters: 1500),
                                  animated: animated && !reduceMotion)
                return
            }
            var rect = MKMapRect.null
            for annotation in pointAnnotations {
                let point = MKMapPoint(annotation.coordinate)
                rect = rect.union(MKMapRect(x: point.x, y: point.y, width: 1, height: 1))
            }
            if includeTracks {
                for case let polyline as MKPolyline in mapView.overlays {
                    rect = rect.union(polyline.boundingMapRect)
                }
            }
            guard !rect.isNull else { return }
            let dx = max(rect.width * 0.08, 400)
            let dy = max(rect.height * 0.08, 400)
            mapView.setVisibleMapRect(rect.insetBy(dx: -dx, dy: -dy),
                                      edgePadding: NSEdgeInsets(top: 10, left: 14, bottom: 14, right: 14),
                                      animated: animated && !reduceMotion)
        }

        func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
            if let cluster = annotation as? MKClusterAnnotation {
                let identifier = "SwiftCull.FootprintCluster"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? FootprintClusterAnnotationView
                    ?? FootprintClusterAnnotationView(annotation: cluster, reuseIdentifier: identifier)
                view.annotation = cluster
                view.configure(cluster: cluster, cache: cache)
                return view
            }
            if let annotation = annotation as? FootprintPhotoAnnotation {
                let identifier = "SwiftCull.FootprintPhoto"
                let view = mapView.dequeueReusableAnnotationView(withIdentifier: identifier) as? FootprintPhotoAnnotationView
                    ?? FootprintPhotoAnnotationView(annotation: annotation, reuseIdentifier: identifier)
                view.annotation = annotation
                view.clusteringIdentifier = "SwiftCull.FootprintClusterGroup"
                view.configure(photoID: annotation.photoID, title: annotation.title, cache: cache)
                return view
            }
            return nil
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let polyline = overlay as? MKPolyline else { return MKOverlayRenderer(overlay: overlay) }
            let renderer = MKPolylineRenderer(polyline: polyline)
            renderer.strokeColor = NSColor.controlAccentColor.withAlphaComponent(0.55)
            renderer.lineWidth = 3
            renderer.lineCap = .round
            renderer.lineJoin = .round
            return renderer
        }

        func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
            if let cluster = view.annotation as? MKClusterAnnotation {
                closePopover()
                let photos = cluster.memberAnnotations
                    .compactMap { ($0 as? FootprintPhotoAnnotation)?.photoID }
                    .compactMap { entriesByID[$0] }
                if !photos.isEmpty { onCluster(photos) }
                mapView.deselectAnnotation(cluster, animated: false)
                return
            }
            guard let annotation = view.annotation as? FootprintPhotoAnnotation,
                  let entry = entriesByID[annotation.photoID] else { return }
            showPopover(for: entry, from: view)
        }

        func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
            closePopover()
        }

        func mapView(_ mapView: MKMapView, regionWillChangeAnimated animated: Bool) {
            if popover != nil { closePopover() }
        }

        func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
            guard didApplyInitialCamera else { return }
            let region = mapView.region
            guard region.span.latitudeDelta > 0, region.span.longitudeDelta > 0,
                  let center = PhotoCoordinate(latitude: region.center.latitude,
                                               longitude: region.center.longitude) else { return }
            onCameraChange?(FootprintMapCamera(center: center,
                                               latitudeDelta: region.span.latitudeDelta,
                                               longitudeDelta: region.span.longitudeDelta))
        }

        private func showPopover(for entry: FootprintPhoto, from view: MKAnnotationView) {
            closePopover()
            let content = FootprintPhotoPopover(entry: entry, cache: cache) { [weak self] in
                self?.closePopover()
                self?.library?.revealPhoto(entry.id)
            }
            let controller = NSHostingController(rootView: content)
            let popover = NSPopover()
            popover.behavior = .transient
            popover.animates = !reduceMotion
            popover.contentViewController = controller
            popover.show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
            self.popover = popover
        }
    }
}

private final class FootprintPhotoAnnotation: NSObject, MKAnnotation {
    let photoID: URL
    let coordinate: CLLocationCoordinate2D
    let title: String?

    init(entry: FootprintPhoto) {
        photoID = entry.id
        coordinate = entry.coordinate.clLocationCoordinate
        title = entry.photo.name
    }
}

private final class FootprintFrostedBackdropView: NSView {
    private let effectView = NSVisualEffectView()
    private let tintView = FootprintFrostTintView()

    var maskImage: NSImage? {
        didSet { effectView.maskImage = maskImage }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        effectView.material = .popover
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        addSubview(effectView)
        addSubview(tintView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        tintView.frame = bounds
    }
}

private final class FootprintFrostTintView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.withAlphaComponent(0.42).setFill()
        NSBezierPath(cgPath: FootprintMarkerStyle.silhouettePath()).fill()
    }

    override var isOpaque: Bool { false }
}

@MainActor
private class FootprintThumbnailAnnotationView: MKAnnotationView {
    let imageView = NSView()
    private let backdropView = FootprintFrostedBackdropView()
    private var loadTask: Task<Void, Never>?
    private var representedID: URL?

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        wantsLayer = true
        layer?.masksToBounds = false

        addSubview(backdropView)

        imageView.wantsLayer = true
        imageView.layer?.masksToBounds = true
        imageView.layer?.contentsGravity = .resizeAspectFill
        imageView.layer?.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        imageView.layer?.cornerCurve = .continuous
        addSubview(imageView)

        canShowCallout = false
        collisionMode = .circle
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func applyStyle() {
        let size = FootprintMarkerStyle.rootSize
        frame = CGRect(origin: .zero, size: size)
        let tipY = size.height
        centerOffset = CGPoint(x: 0, y: size.height / 2 - tipY)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        backdropView.maskImage = FootprintMarkerStyle.maskImage(scale: scale)
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override func layout() {
        super.layout()
        backdropView.frame = bounds
        let side = FootprintMarkerStyle.imageSide
        imageView.frame = CGRect(x: FootprintMarkerStyle.margin, y: FootprintMarkerStyle.margin,
                                 width: side, height: side)
        imageView.layer?.cornerRadius = side * FootprintMarkerStyle.cornerRatio
    }

    func positionBadge(_ badge: NSTextField) {
        let side = FootprintMarkerStyle.imageSide
        let size = badge.attributedStringValue.size()
        let height = ceil(size.height) + 2
        let x = FootprintMarkerStyle.margin + max(4, side * 0.05)
        let bottom = FootprintMarkerStyle.margin + side - max(3, side * 0.035)
        badge.frame = CGRect(x: x, y: bottom - height,
                             width: ceil(size.width) + 2, height: height)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        imageView.layer?.contents = nil
        representedID = nil
    }

    func configure(photoID url: URL, title: String?, cache: PreviewCache?) {
        setAccessibilityLabel(title ?? "照片")
        guard representedID != url else { return }
        representedID = url
        imageView.layer?.contents = nil
        loadTask?.cancel()
        guard let cache else { return }
        loadTask = Task { @MainActor [weak self] in
            let image = await cache.thumbnail(url)
            guard !Task.isCancelled, let self, self.representedID == url else { return }
            if let image {
                self.imageView.layer?.contents = image
            }
        }
    }
}

@MainActor
private final class FootprintPhotoAnnotationView: FootprintThumbnailAnnotationView {
    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        displayPriority = .defaultHigh
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

@MainActor
private final class FootprintClusterAnnotationView: FootprintThumbnailAnnotationView {
    private let badge = NSTextField(labelWithString: "")
    private var representedCount = 0

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        badge.alignment = .left
        badge.drawsBackground = false
        badge.isBezeled = false
        badge.isEditable = false
        badge.isSelectable = false
        addSubview(badge)
        displayPriority = .required
        badge.setAccessibilityElement(false)
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        positionBadge(badge)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        representedCount = 0
        badge.attributedStringValue = NSAttributedString(string: "")
    }

    private func attributedCount(_ count: Int) -> NSAttributedString {
        let side = FootprintMarkerStyle.imageSide
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.82)
        shadow.shadowBlurRadius = max(2, side * 0.04)
        shadow.shadowOffset = CGSize(width: 0, height: -1)
        return NSAttributedString(string: count.formatted(), attributes: [
            .font: NSFont.systemFont(ofSize: max(10, side * 0.17), weight: .bold),
            .foregroundColor: NSColor.white,
            .shadow: shadow
        ])
    }

    func configure(cluster: MKClusterAnnotation, cache: PreviewCache?) {
        let count = cluster.memberAnnotations.count
        if representedCount != count {
            representedCount = count
            badge.attributedStringValue = attributedCount(count)
            positionBadge(badge)
            needsLayout = true
        }
        setAccessibilityLabel("\(count) 张照片")
        guard let first = cluster.memberAnnotations.compactMap({ $0 as? FootprintPhotoAnnotation }).first else {
            return
        }
        super.configure(photoID: first.photoID, title: first.title, cache: cache)
    }
}
