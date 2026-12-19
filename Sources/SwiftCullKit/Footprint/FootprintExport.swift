import AppKit
import ImageIO
import MapKit
import UniformTypeIdentifiers

enum FootprintExport {
    private struct PinGroup {
        var coordinate: CLLocationCoordinate2D
        var count: Int
        var photo: URL
        var stars: Int
    }

    private struct SnapshotBox: @unchecked Sendable {
        let snapshot: MKMapSnapshotter.Snapshot
    }

    static func fittingRegion(_ entries: [FootprintPhoto]) -> MKCoordinateRegion {
        guard !entries.isEmpty else {
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                                      span: MKCoordinateSpan(latitudeDelta: 32, longitudeDelta: 44))
        }
        let lats = entries.map(\.coordinate.latitude)
        let lons = entries.map(\.coordinate.longitude)
        var minLat = lats.min() ?? 0
        var maxLat = lats.max() ?? 0
        var minLon = lons.min() ?? 0
        var maxLon = lons.max() ?? 0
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

    @MainActor
    static func pngData(region: MKCoordinateRegion, viewSize: CGSize,
                        entries: [FootprintPhoto], tracks: [GPXArchivedTrack],
                        cache: PreviewCache) async throws -> Data {
        let scale = min(3, max(1, 2400 / max(1, max(viewSize.width, viewSize.height))))
        let options = MKMapSnapshotter.Options()
        options.region = region
        options.size = NSSize(width: max(640, viewSize.width * scale),
                              height: max(420, viewSize.height * scale))
        options.appearance = NSApp.effectiveAppearance
        let configuration = MKStandardMapConfiguration(elevationStyle: .flat)
        configuration.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration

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

        let groups = makeGroups(entries)
        var images: [URL: CGImage] = [:]
        for group in groups {
            guard !Task.isCancelled, images[group.photo] == nil else { continue }
            images[group.photo] = await cache.thumbnail(group.photo)
        }
        return try renderPNG(snapshot: snapshot, viewSize: viewSize,
                             groups: groups, tracks: tracks, images: images,
                             scale: scale)
    }

    private static func makeGroups(_ entries: [FootprintPhoto]) -> [PinGroup] {
        var grouped: [String: PinGroup] = [:]
        for entry in entries {
            let key = entry.coordinate.geocodeKey
            if var existing = grouped[key] {
                existing.count += 1
                if entry.stars > existing.stars {
                    existing.stars = entry.stars
                    existing.photo = entry.id
                }
                grouped[key] = existing
            } else {
                grouped[key] = PinGroup(coordinate: entry.coordinate.clLocationCoordinate,
                                        count: 1, photo: entry.id, stars: entry.stars)
            }
        }
        return grouped.values.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.stars > $1.stars
        }
    }

    @MainActor
    private static func blurredBackdropImage(mapImage: NSImage, width: Int, height: Int,
                                             radius: CGFloat) -> NSImage? {
        guard let bitmap = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        let full = NSRect(x: 0, y: 0, width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        mapImage.draw(in: full, from: .zero, operation: .copy, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        guard let raw = bitmap.cgImage,
              let blurred = FootprintMarkerStyle.blurred(raw, radius: radius) else { return nil }
        return NSImage(cgImage: blurred, size: NSSize(width: width, height: height))
    }

    @MainActor
    private static func renderPNG(snapshot: MKMapSnapshotter.Snapshot,
                                  viewSize: CGSize,
                                  groups: [PinGroup],
                                  tracks: [GPXArchivedTrack],
                                  images: [URL: CGImage],
                                  scale: CGFloat) throws -> Data {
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
        let factor = scale * pointScale
        let imageSide = FootprintMarkerStyle.imageSide * factor
        let border = FootprintMarkerStyle.border * factor
        let tailHeight = FootprintMarkerStyle.tailHeight * factor
        let outerSide = imageSide + border * 2
        let cornerRadius = imageSide * FootprintMarkerStyle.cornerRatio

        func isVisible(_ anchor: CGPoint) -> Bool {
            anchor.x > -outerSide && anchor.x < CGFloat(width) + outerSide
                && anchor.y > -outerSide - tailHeight && anchor.y < CGFloat(height) + outerSide
        }

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        mapImage.draw(in: full, from: .zero, operation: .copy, fraction: 1)

        // Draw GPX tracks under photo markers.
        for track in tracks {
            let coordinates = track.lineCoordinates.map(\.clLocationCoordinate)
            guard coordinates.count > 1 else { continue }
            let path = NSBezierPath()
            path.lineWidth = max(1.5, 3 * factor)
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            for (index, coordinate) in coordinates.enumerated() {
                let point = snapshot.point(for: coordinate)
                if index == 0 { path.move(to: point) } else { path.line(to: point) }
            }
            NSColor.controlAccentColor.withAlphaComponent(0.55).setStroke()
            path.stroke()
        }

        // Frosted border and downward right-angle tail: the map behind them is blurred.
        let silhouette = FootprintMarkerStyle.silhouettePath()
        let combined = NSBezierPath()
        for group in groups {
            let anchor = snapshot.point(for: group.coordinate)
            guard isVisible(anchor) else { continue }
            let transform = CGAffineTransform(
                a: factor, b: 0, c: 0, d: factor,
                tx: anchor.x - outerSide / 2, ty: anchor.y)
            guard let transformed = withUnsafePointer(to: transform, { silhouette.copy(using: $0) }) else {
                continue
            }
            combined.append(NSBezierPath(cgPath: transformed))
        }
        if !combined.isEmpty,
           let blurred = blurredBackdropImage(mapImage: mapImage, width: width, height: height,
                                               radius: FootprintMarkerStyle.backdropBlurRadius * factor) {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            combined.addClip()
            blurred.draw(in: full, from: .zero, operation: .copy, fraction: 1)
            NSColor.white.withAlphaComponent(0.42).setFill()
            combined.fill()
            NSGraphicsContext.restoreGraphicsState()
        }

        for group in groups {
            let anchor = snapshot.point(for: group.coordinate)
            guard isVisible(anchor) else { continue }
            let outerRect = CGRect(x: anchor.x - outerSide / 2, y: anchor.y + tailHeight,
                                   width: outerSide, height: outerSide)
            let imageRect = outerRect.insetBy(dx: border, dy: border)
            let imagePath = NSBezierPath(cgPath: FootprintMarkerStyle.roundedRectPath(
                in: imageRect, cornerRadius: cornerRadius))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            imagePath.addClip()
            if let cgImage = images[group.photo] {
                let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
                let sourceSize = image.size
                let ratio = max(imageRect.width / max(1, sourceSize.width),
                                imageRect.height / max(1, sourceSize.height))
                let drawSize = NSSize(width: sourceSize.width * ratio, height: sourceSize.height * ratio)
                let drawRect = NSRect(x: imageRect.midX - drawSize.width / 2,
                                      y: imageRect.midY - drawSize.height / 2,
                                      width: drawSize.width, height: drawSize.height)
                image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            } else {
                NSColor.gray.withAlphaComponent(0.35).setFill()
                NSBezierPath(rect: imageRect).fill()
            }
            NSGraphicsContext.restoreGraphicsState()

            NSGraphicsContext.current?.cgContext.setShadow(offset: .zero, blur: 0, color: nil)
            let textShadow = NSShadow()
            textShadow.shadowColor = NSColor.black.withAlphaComponent(0.82)
            textShadow.shadowBlurRadius = max(2, imageSide * 0.04)
            textShadow.shadowOffset = NSSize(width: 0, height: -1 * factor)
            let badgeFont = NSFont.systemFont(ofSize: max(10, imageSide * 0.17), weight: .bold)
            let text = NSAttributedString(string: group.count.formatted(), attributes: [
                .font: badgeFont, .foregroundColor: NSColor.white, .shadow: textShadow
            ])
            text.draw(at: NSPoint(x: imageRect.minX + imageSide * 0.05,
                                  y: imageRect.minY + imageSide * 0.045))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .png, properties: [:]) else {
            throw FileIssue("地图 PNG 编码失败。")
        }
        return data
    }
}
