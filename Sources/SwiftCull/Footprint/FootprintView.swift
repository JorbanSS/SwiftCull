import MapKit
import SwiftUI

struct FootprintView: View {
    @Bindable var library: Library
    @Environment(\.colorScheme) private var colorScheme
    @ViewState private var dataset: FootprintDataset?
    @ViewState private var showTracks = true
    @ViewState private var clusterPhotos: [FootprintPhoto] = []
    @ViewState private var selectingCluster = false
    @ViewState private var selectedClusterIDs = Set<URL>()
    @ViewState private var focusTrackID: UUID?
    @ViewState private var focusToken = 0

    private struct LoadKey: Equatable {
        let revision: Int
        let photoCount: Int
    }

    private var loadKey: LoadKey {
        LoadKey(revision: library.footprintRevision, photoCount: library.allPhotos.count)
    }

    var body: some View {
        let display = dataset ?? library.cachedFootprintSnapshot() ?? FootprintDataset()
        ZStack {
            FootprintMKMapView(entries: display.entries, tracks: library.gpxTracks,
                               showTracks: showTracks, focusTrackID: focusTrackID,
                               focusToken: focusToken,
                               initialCamera: library.footprintMapCamera,
                               onCameraChange: { library.footprintMapCamera = $0 },
                               cache: library.cache, library: library,
                               onCluster: { photos in
                                   clusterPhotos = photos
                                   selectedClusterIDs = []
                                   selectingCluster = false
                               })
                .clipShape(.rect(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if !library.gpxTracks.isEmpty {
                        trackControls.padding(10)
                    }
                }

            if !clusterPhotos.isEmpty {
                VStack {
                    Spacer()
                    FootprintClusterDrawer(
                        library: library, photos: clusterPhotos, cache: library.cache,
                        selecting: $selectingCluster, selectedIDs: $selectedClusterIDs,
                        onClose: {
                            clusterPhotos = []
                            selectingCluster = false
                            selectedClusterIDs = []
                        })
                        .padding(12)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .padding(.top, 2)
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: colorScheme == .dark ? .windowBackgroundColor : .underPageBackgroundColor))
        .task(id: loadKey) {
            let result = await library.footprintDataset(for: FootprintQuery())
            guard !Task.isCancelled else { return }
            if result != dataset { dataset = result }
            let byID = Dictionary(result.entries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            clusterPhotos = clusterPhotos.compactMap { byID[$0.id] }
        }
    }

    private var trackControls: some View {
        Menu {
            Toggle("显示轨迹", isOn: $showTracks)
            Divider()
            ForEach(library.gpxTracks) { track in
                Menu(track.name) {
                    Button("定位到轨迹") {
                        showTracks = true
                        focusTrackID = track.id
                        focusToken += 1
                    }
                    Button("移除轨迹", role: .destructive) {
                        library.removeGPXTrack(track.id)
                        if focusTrackID == track.id {
                            focusTrackID = nil
                            focusToken += 1
                        }
                    }
                }
            }
        } label: {
            Label("轨迹", systemImage: "map")
                .labelStyle(.iconOnly)
                .frame(width: 32, height: 32)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .background(.regularMaterial, in: Circle())
        .help("管理 GPX 轨迹")
        .accessibilityLabel("管理 GPX 轨迹")
    }
}

private struct FootprintClusterDrawer: View {
    @Bindable var library: Library
    let photos: [FootprintPhoto]
    let cache: PreviewCache
    @Binding var selecting: Bool
    @Binding var selectedIDs: Set<URL>
    let onClose: () -> Void

    private func applyRating(_ stars: Int) {
        let ids = selectedIDs
        for entry in photos where ids.contains(entry.id) {
            library.rate(stars, for: entry.photo)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(photos.count) 张照片")
                    .font(.callout.weight(.semibold))
                    .monospacedDigit()
                Spacer(minLength: 8)
                Button(selecting ? "完成" : "多选") {
                    selecting.toggle()
                    if !selecting { selectedIDs.removeAll() }
                }
                Button("在网格中查看") {
                    let ids = selecting && !selectedIDs.isEmpty ? Array(selectedIDs) : photos.map(\.id)
                    library.showPhotos(ids, grid: true)
                }
                Button("关闭", systemImage: "xmark", action: onClose)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("关闭区域选片")
            }
            if selecting && !selectedIDs.isEmpty {
                HStack(spacing: 10) {
                    Text("已选 \(selectedIDs.count) 张")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    Menu("评星") {
                        ForEach(0...5, id: \.self) { stars in
                            Button(stars == 0 ? "取消星级" : "\(stars) 星") { applyRating(stars) }
                        }
                    }
                    .fixedSize()
                }
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(photos) { entry in
                        FootprintClusterThumb(
                            entry: entry, cache: cache,
                            selected: selectedIDs.contains(entry.id), selecting: selecting,
                            onTap: {
                                if selecting {
                                    if selectedIDs.contains(entry.id) { selectedIDs.remove(entry.id) }
                                    else { selectedIDs.insert(entry.id) }
                                } else {
                                    library.revealPhoto(entry.id)
                                }
                            },
                            onRate: { stars in library.rate(stars, for: entry.photo) },
                            onReveal: { library.revealPhoto(entry.id) },
                            onGrid: { library.showPhotos([entry.id], grid: true) })
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(12)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.separator.opacity(0.5), lineWidth: 1)
        }
        .frame(maxWidth: 940)
    }
}

private struct FootprintClusterThumb: View {
    let entry: FootprintPhoto
    let cache: PreviewCache
    let selected: Bool
    let selecting: Bool
    let onTap: () -> Void
    let onRate: (Int) -> Void
    let onReveal: () -> Void
    let onGrid: () -> Void
    @ViewState private var image: CGImage?

    var body: some View {
        Button(action: onTap) {
            ZStack {
                RoundedRectangle(cornerRadius: 8)
                    .fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 74, height: 74)
            .clipShape(.rect(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                if selecting {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.accentColor)
                        .padding(4)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if entry.stars > 0 {
                    Text("\(entry.stars)★")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.72), in: .capsule)
                        .padding(4)
                }
            }
            .overlay {
                if selecting && selected {
                    RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor, lineWidth: 2)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(entry.photo.name)，\(entry.dateText)，\(entry.opticsText)，\(entry.stars) 星")
        .contextMenu {
            Button("在预览中定位", action: onReveal)
            Menu("评星") {
                ForEach(0...5, id: \.self) { stars in
                    Button(stars == 0 ? "取消星级" : "\(stars) 星") { onRate(stars) }
                }
            }
            Button("在网格中查看", action: onGrid)
        }
        .task(id: entry.id) {
            image = await cache.thumbnail(entry.id)
        }
    }
}

struct FootprintPhotoPopover: View {
    let entry: FootprintPhoto
    let cache: PreviewCache?
    let onLocate: () -> Void
    @ViewState private var image: CGImage?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8).fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: 244, height: 156)
            .clipShape(.rect(cornerRadius: 8))
            Text(entry.dateText)
                .font(.callout.weight(.medium))
                .monospacedDigit()
            Text(entry.opticsText)
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("在预览中定位", action: onLocate)
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
        .frame(width: 272, alignment: .leading)
        .task(id: entry.id) {
            image = await cache?.thumbnail(entry.id)
        }
    }
}
