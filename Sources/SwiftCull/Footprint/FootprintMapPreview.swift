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
    @ViewState private var entries: [FootprintPhoto] = []
    @ViewState private var images: [URL: CGImage] = [:]
    @ViewState private var camera = MapCameraPosition.region(
        MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: 35, longitude: 105),
                           span: MKCoordinateSpan(latitudeDelta: 32, longitudeDelta: 44)))

    private var groups: [FootprintPreviewGroup] {
        var map: [String: FootprintPreviewGroup] = [:]
        for entry in entries {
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

    private var region: MKCoordinateRegion {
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
        let shown = Array(groups.prefix(10))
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
        entries = dataset.entries
        camera = .region(region)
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

private struct FootprintPreviewPin: View {
    let image: CGImage?
    let count: Int
    let size: CGFloat = 34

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
                        .stroke(.white, lineWidth: 1.5)
                }
                .shadow(color: .black.opacity(0.3), radius: 4, y: 2)

                Text("\(count)")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(.black.opacity(0.58), in: Capsule())
                    .padding(3)
            }
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: 8))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .offset(y: -1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(count) 张照片")
    }
}
