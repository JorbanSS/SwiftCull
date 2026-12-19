import MapKit
import SwiftUI

private struct FootprintPreviewGroup: Identifiable {
    let id: String
    let coordinate: CLLocationCoordinate2D
    let count: Int
    let photo: URL
    let stars: Int
}

struct FootprintMapPreview: View {
    let library: Library
    @ViewState private var shown: [FootprintPreviewGroup] = []
    @ViewState private var images: [URL: CGImage] = [:]
    @ViewState private var camera = MapCameraPosition.region(
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                           span: MKCoordinateSpan(latitudeDelta: 32, longitudeDelta: 44)))

    @concurrent private static func groups(for entries: [FootprintPhoto]) async -> [FootprintPreviewGroup] {
        var map: [String: FootprintPreviewGroup] = [:]
        for entry in entries {
            if Task.isCancelled { return [] }
            let key = entry.coordinate.geocodeKey
            if let existing = map[key] {
                let replace = entry.stars > existing.stars
                map[key] = FootprintPreviewGroup(
                    id: key, coordinate: existing.coordinate,
                    count: existing.count + 1,
                    photo: replace ? entry.id : existing.photo,
                    stars: replace ? entry.stars : existing.stars)
            } else {
                map[key] = FootprintPreviewGroup(
                    id: key, coordinate: entry.coordinate.clLocationCoordinate,
                    count: 1, photo: entry.id, stars: entry.stars)
            }
        }
        return map.values.sorted {
            $0.count != $1.count ? $0.count > $1.count : $0.stars > $1.stars
        }
    }

    private static func region(for groups: [FootprintPreviewGroup]) -> MKCoordinateRegion {
        let points = groups.map(\.coordinate)
        guard !points.isEmpty else {
            return MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                                      span: MKCoordinateSpan(latitudeDelta: 32, longitudeDelta: 44))
        }
        let lats = points.map(\.latitude)
        let lons = points.map(\.longitude)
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

    var body: some View {
        Map(position: $camera, interactionModes: []) {
            ForEach(shown) { group in
                Annotation(coordinate: group.coordinate, anchor: .bottom) {
                    FootprintPreviewPin(image: images[group.photo], count: group.count)
                } label: {
                    EmptyView()
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
        .allowsHitTesting(false)
        .task(id: library.footprintRevision) { await loadEntries() }
        .task(id: shown.map(\.photo)) { await loadThumbnails(for: shown) }
    }

    @MainActor
    private func loadEntries() async {
        let dataset = await library.footprintDataset(for: FootprintQuery())
        guard !Task.isCancelled else { return }
        let groups = await Self.groups(for: dataset.entries)
        guard !Task.isCancelled else { return }
        shown = Array(groups.prefix(10))
        camera = .region(Self.region(for: groups))
    }

    @MainActor
    private func loadThumbnails(for groups: [FootprintPreviewGroup]) async {
        for group in groups {
            guard !Task.isCancelled, images[group.photo] == nil else { continue }
            if let image = await library.cache.thumbnail(group.photo) {
                images[group.photo] = image
            }
        }
    }
}

private struct FootprintMarkerShape: Shape {
    let imageSide: CGFloat

    func path(in rect: CGRect) -> Path {
        FootprintMarkerStyle.markerPath(imageSide: imageSide)
    }
}

private struct FootprintPreviewPin: View {
    let image: CGImage?
    let count: Int
    let size: CGFloat = 42

    private var ratio: CGFloat { size / FootprintMarkerStyle.imageSide }
    private var border: CGFloat { FootprintMarkerStyle.border * ratio }
    private var tailHeight: CGFloat { FootprintMarkerStyle.tailHeight * ratio }
    private var outerSide: CGFloat { size + border * 2 }
    private var corner: CGFloat { size * FootprintMarkerStyle.cornerRatio }

    var body: some View {
        ZStack(alignment: .top) {
            ZStack {
                FootprintMarkerShape(imageSide: size)
                    .fill(.ultraThinMaterial)
                FootprintMarkerShape(imageSide: size)
                    .fill(.white.opacity(0.42))
            }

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
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))

                Text(count.formatted())
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.8), radius: 2, y: 1)
                    .padding(.leading, 5)
                    .padding(.bottom, 4)
            }
            .frame(width: size, height: size)
            .padding(.top, border)
        }
        .frame(width: outerSide, height: outerSide + tailHeight, alignment: .top)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) 张照片")
    }
}
