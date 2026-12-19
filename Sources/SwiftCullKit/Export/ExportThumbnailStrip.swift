import SwiftUI

/// Bottom strip listing every photo included in the current export; clicking one previews it.
struct ExportThumbnailStrip: View {
    let library: Library
    let photos: [Photo]
    let selectedID: URL?
    let onSelect: (Photo) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 6) {
                    ForEach(Array(photos.enumerated()), id: \.element.id) { index, photo in
                        ExportThumbnailCell(library: library, photo: photo, index: index,
                                            selected: photo.id == selectedID) {
                            onSelect(photo)
                        }
                        .id(photo.id)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .task(id: selectedID) {
                guard let selectedID else { return }
                await Task.yield()
                proxy.scrollTo(selectedID, anchor: .center)
            }
        }
        .frame(height: 76)
        .background(.bar)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("导出照片缩略图，共 \(photos.count) 张")
    }
}

private struct ExportThumbnailCell: View {
    let library: Library
    let photo: Photo
    let index: Int
    let selected: Bool
    let action: () -> Void
    @ViewState private var image: CGImage?

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .underPageBackgroundColor))
                if let image {
                    OrientedPhoto(image: image, transform: library.transform(for: photo))
                        .padding(3)
                } else {
                    Image(systemName: "photo")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 60, height: 60)
            .clipShape(.rect(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(selected ? Color.accentColor : Color.primary.opacity(0.12),
                                  lineWidth: selected ? 2.5 : 0.5)
            }
            .contentShape(.rect(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .help(photo.name)
        .accessibilityLabel("第 \(index + 1) 张，\(photo.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .task(id: photo.id) {
            image = await library.cache.thumbnail(photo.id)
        }
    }
}
