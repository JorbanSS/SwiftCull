import AppKit
import MapKit
import SwiftUI
import UniformTypeIdentifiers

enum PhotoMapGeometry {
    static let fallbackCenter = CLLocationCoordinate2D(latitude: 35, longitude: 105)
    static let fallbackRegion = MKCoordinateRegion(
        center: fallbackCenter,
        span: MKCoordinateSpan(latitudeDelta: 32, longitudeDelta: 44))

    static func region(for points: [AnalyticsSnapshot.GeoPoint]) -> MKCoordinateRegion {
        guard !points.isEmpty else { return fallbackRegion }
        let lats = points.map(\.latitude)
        let lons = points.map(\.longitude)
        var minLat = lats.min() ?? fallbackCenter.latitude
        var maxLat = lats.max() ?? fallbackCenter.latitude
        var minLon = lons.min() ?? fallbackCenter.longitude
        var maxLon = lons.max() ?? fallbackCenter.longitude
        if maxLat - minLat < 0.12 {
            minLat -= 0.06
            maxLat += 0.06
        }
        if maxLon - minLon < 0.12 {
            minLon -= 0.06
            maxLon += 0.06
        }
        let latPadding = (maxLat - minLat) * 0.18
        let lonPadding = (maxLon - minLon) * 0.18
        minLat -= latPadding
        maxLat += latPadding
        minLon -= lonPadding
        maxLon += lonPadding
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (minLat + maxLat) / 2,
                                           longitude: (minLon + maxLon) / 2),
            span: MKCoordinateSpan(latitudeDelta: max(0.2, maxLat - minLat),
                                   longitudeDelta: max(0.2, maxLon - minLon)))
    }

    static func coordinate(_ point: AnalyticsSnapshot.GeoPoint) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
    }
}

struct PhotoMapPin: View {
    let image: CGImage?
    let count: Int
    var size: CGFloat = 58

    var body: some View {
        VStack(spacing: -2) {
            ZStack(alignment: .bottomLeading) {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1)
                            .resizable()
                            .scaledToFill()
                    } else {
                        Rectangle().fill(Color(nsColor: .controlBackgroundColor))
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.system(size: size * 0.3))
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                        .stroke(.white, lineWidth: max(1.5, size * 0.045))
                }
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)

                Text("\(count)")
                    .font(.system(size: max(9, size * 0.19), weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, max(4, size * 0.11))
                    .padding(.vertical, max(2, size * 0.045))
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(max(4, size * 0.08))
            }
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: max(8, size * 0.17)))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .offset(y: -1)
        }
        .accessibilityElement(children: .ignore)
    }
}

struct PhotoMapPreview: View {
    let library: Library
    let points: [AnalyticsSnapshot.GeoPoint]
    @ViewState private var images: [URL: CGImage] = [:]

    private var initialRegion: MKCoordinateRegion {
        PhotoMapGeometry.region(for: points)
    }

    var body: some View {
        Map(initialPosition: .region(initialRegion), interactionModes: []) {
            ForEach(points) { point in
                Annotation(coordinate: PhotoMapGeometry.coordinate(point), anchor: .bottom) {
                    PhotoMapPin(image: point.photo.flatMap { images[$0] }, count: point.count, size: 34)
                } label: {
                    EmptyView()
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
        .task(id: points) { await loadThumbnails() }
    }

    @MainActor
    private func loadThumbnails() async {
        for point in points {
            guard !Task.isCancelled, let url = point.photo, images[url] == nil else { continue }
            if let image = await library.cache.thumbnail(url) {
                images[url] = image
            }
        }
    }
}

struct PhotoMapPage: View {
    let library: Library
    let snapshot: AnalyticsSnapshot
    @ViewState private var camera: MapCameraPosition = .region(PhotoMapGeometry.fallbackRegion)
    @ViewState private var visibleRegion = PhotoMapGeometry.fallbackRegion
    @ViewState private var viewportSize = CGSize(width: 1200, height: 800)
    @ViewState private var images: [URL: CGImage] = [:]
    @ViewState private var prepared = false
    @ViewState private var exporting = false
    @ViewState private var issue: String?
    @ViewState private var usesSatellite = false

    private var initialRegion: MKCoordinateRegion {
        PhotoMapGeometry.region(for: snapshot.geoPoints)
    }

    var body: some View {
        GeometryReader { proxy in
            Group {
                if snapshot.geoPoints.isEmpty {
                    ContentUnavailableView("暂无拍摄足迹", systemImage: "map",
                                           description: Text("为照片添加地址或导入带 GPS 的照片后，这里会显示拍摄地图。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color(nsColor: .underPageBackgroundColor))
                } else {
                    mapContent
                }
            }
            .onAppear {
                viewportSize = proxy.size
                prepareMap()
            }
            .onChange(of: proxy.size) { _, size in viewportSize = size }
        }
        .overlay(alignment: .bottomLeading) {
            if exporting {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在导出地图…").font(.callout)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .glassEffect(.regular, in: Capsule())
                .padding(20)
            }
        }
        .alert("导出未完成", isPresented: Binding(
            get: { issue != nil }, set: { if !$0 { issue = nil } }
        )) {
            Button("好") { issue = nil }
        } message: {
            Text(issue ?? "")
        }
        .task(id: snapshot.geoPoints) { await loadThumbnails() }
        .toolbar { toolbar }
    }

    private var mapContent: some View {
        Map(position: $camera, interactionModes: .all) {
            ForEach(snapshot.geoPoints) { point in
                Annotation(coordinate: PhotoMapGeometry.coordinate(point), anchor: .bottom) {
                    PhotoMapPin(image: point.photo.flatMap { images[$0] }, count: point.count, size: 62)
                        .accessibilityLabel("\(point.name)，\(point.count) 张照片")
                } label: {
                    EmptyView()
                }
            }
        }
        .mapStyle(usesSatellite
                  ? .imagery(elevation: .flat)
                  : .standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .mapControls {
            MapCompass()
            MapZoomStepper()
            MapScaleView()
        }
        .mapControlVisibility(.visible)
        .onMapCameraChange(frequency: .onEnd) { context in
            visibleRegion = context.region
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                usesSatellite.toggle()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: usesSatellite ? "map.fill" : "globe.americas.fill")
                    Text(usesSatellite ? "标准地图" : "卫星图")
                }
                .fixedSize()
            }
            .help(usesSatellite ? "切换回标准地图" : "切换到卫星地图")
            .accessibilityLabel(usesSatellite ? "切换回标准地图" : "切换到卫星地图")
            Button {
                beginExport()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.up")
                    Text("导出这张图")
                }
                .fixedSize()
            }
            .disabled(exporting || snapshot.geoPoints.isEmpty)
            .help("将当前地图视图导出为 PNG")
        }
    }

    private func prepareMap() {
        guard !prepared else { return }
        prepared = true
        visibleRegion = initialRegion
        camera = .region(initialRegion)
    }

    @MainActor
    private func loadThumbnails() async {
        for point in snapshot.geoPoints {
            guard !Task.isCancelled, let url = point.photo, images[url] == nil else { continue }
            if let image = await library.cache.thumbnail(url) {
                images[url] = image
            }
        }
    }

    private func beginExport() {
        guard !exporting, !snapshot.geoPoints.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "SwiftCull-拍摄足迹.png"
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        let region = visibleRegion
        let size = viewportSize.width > 0 && viewportSize.height > 0
            ? viewportSize : CGSize(width: 1200, height: 800)
        exporting = true
        Task {
            defer { exporting = false }
            do {
                let data = try await PhotoMapExporter.pngData(region: region, viewSize: size,
                                                              points: snapshot.geoPoints,
                                                              cache: library.cache,
                                                              usesSatellite: usesSatellite)
                try await Task.detached(priority: .userInitiated) {
                    try data.write(to: destination, options: .atomic)
                }.value
            } catch {
                issue = "无法导出地图：\(error.localizedDescription)"
            }
        }
    }
}

enum PhotoMapExporter {
    private struct SnapshotBox: @unchecked Sendable {
        let snapshot: MKMapSnapshotter.Snapshot
    }

    @MainActor
    static func pngData(region: MKCoordinateRegion, viewSize: CGSize,
                        points: [AnalyticsSnapshot.GeoPoint], cache: PreviewCache,
                        usesSatellite: Bool) async throws -> Data {
        let scale = min(3, max(1, 2400 / max(1, max(viewSize.width, viewSize.height))))
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = NSSize(width: max(640, viewSize.width * scale),
                              height: max(420, viewSize.height * scale))
        options.appearance = NSApp.effectiveAppearance
        if usesSatellite {
            options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)
        } else {
            let configuration = MKStandardMapConfiguration(elevationStyle: .flat)
            configuration.pointOfInterestFilter = .excludingAll
            options.preferredConfiguration = configuration
        }

        let box = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SnapshotBox, Error>) in
            let snapshotter = MKMapSnapshotter(options: options)
            snapshotter.start { snapshot, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let snapshot {
                    continuation.resume(returning: SnapshotBox(snapshot: snapshot))
                } else {
                    continuation.resume(throwing: FileIssue("无法生成地图快照。"))
                }
            }
        }
        let snapshot = box.snapshot

        var images: [URL: CGImage] = [:]
        for point in points {
            guard !Task.isCancelled, let url = point.photo, images[url] == nil else { continue }
            images[url] = await cache.thumbnail(url)
        }
        return try renderPNG(snapshot: snapshot, points: points, images: images)
    }

    @MainActor
    private static func renderPNG(snapshot: MKMapSnapshotter.Snapshot,
                                  points: [AnalyticsSnapshot.GeoPoint],
                                  images: [URL: CGImage]) throws -> Data {
        let mapImage = snapshot.image
        let props = mapImage.size
        let width = max(1, Int(props.width.rounded()))
        let height = max(1, Int(props.height.rounded()))
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw FileIssue("无法创建地图画布。")
        }
        let full = NSRect(x: 0, y: 0, width: width, height: height)
        let pointScale = CGFloat(width) / max(1, props.width)
        let pinSize = 62 * pointScale
        let tailHeight = pinSize * 0.17

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        mapImage.draw(in: full, from: .zero, operation: .copy, fraction: 1)

        for point in points {
            let anchor = snapshot.point(for: PhotoMapGeometry.coordinate(point))
            let cardRect = NSRect(x: anchor.x - pinSize / 2,
                                  y: anchor.y + tailHeight * 0.55,
                                  width: pinSize, height: pinSize)
            let radius = pinSize * 0.2

            // Pointer tail.
            let tail = NSBezierPath()
            tail.move(to: NSPoint(x: anchor.x, y: anchor.y))
            tail.line(to: NSPoint(x: anchor.x - pinSize * 0.13, y: anchor.y + tailHeight))
            tail.line(to: NSPoint(x: anchor.x + pinSize * 0.13, y: anchor.y + tailHeight))
            tail.close()
            NSColor.white.setFill()
            tail.fill()

            // Card shadow.
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 6 * pointScale
            shadow.shadowOffset = NSSize(width: 0, height: -2 * pointScale)
            shadow.set()

            let cardPath = NSBezierPath(roundedRect: cardRect, xRadius: radius, yRadius: radius)
            NSColor.controlBackgroundColor.setFill()
            cardPath.fill()

            NSGraphicsContext.saveGraphicsState()
            cardPath.addClip()
            if let url = point.photo, let cgImage = images[url] {
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let sourceSize = image.size
                let ratio = max(cardRect.width / max(1, sourceSize.width),
                                cardRect.height / max(1, sourceSize.height))
                let drawSize = NSSize(width: sourceSize.width * ratio, height: sourceSize.height * ratio)
                let drawRect = NSRect(x: cardRect.midX - drawSize.width / 2,
                                      y: cardRect.midY - drawSize.height / 2,
                                      width: drawSize.width, height: drawSize.height)
                image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                NSColor.gray.withAlphaComponent(0.35).setFill()
                NSBezierPath(rect: cardRect).fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            let borderWidth = max(1.5, pinSize * 0.045)
            NSColor.white.setStroke()
            let border = NSBezierPath(roundedRect: cardRect.insetBy(dx: borderWidth / 2, dy: borderWidth / 2),
                                      xRadius: radius, yRadius: radius)
            border.lineWidth = borderWidth
            border.stroke()

            // Count badge.
            let badgeFont = NSFont.systemFont(ofSize: max(10, pinSize * 0.19), weight: .bold)
            let text = NSAttributedString(string: "\(point.count)", attributes: [
                .font: badgeFont, .foregroundColor: NSColor.white
            ])
            let textSize = text.size()
            let paddingX = max(4, pinSize * 0.11)
            let paddingY = max(2, pinSize * 0.055)
            let badgeRect = NSRect(x: cardRect.minX + pinSize * 0.08,
                                   y: cardRect.minY + pinSize * 0.08,
                                   width: textSize.width + paddingX * 2,
                                   height: textSize.height + paddingY * 2)
            NSColor.black.withAlphaComponent(0.6).setFill()
            NSBezierPath(roundedRect: badgeRect, xRadius: badgeRect.height / 2,
                         yRadius: badgeRect.height / 2).fill()
            text.draw(at: NSPoint(x: badgeRect.midX - textSize.width / 2,
                                  y: badgeRect.midY - textSize.height / 2))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw FileIssue("地图 PNG 编码失败。")
        }
        return data
    }
}
