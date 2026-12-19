import SwiftUI

/// Bottom strip listing every photo in the comparison session when more exist than fit above.
struct CompareFilmstrip: View {
    let library: Library
    @AppStorage("stripHeight") private var height = 74.0

    var body: some View {
        if let comparison = library.comparison {
            let visible = Set(comparison.photos.map(\.id))
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 6) {
                        ForEach(comparison.pool.indices, id: \.self) { index in
                            let photo = comparison.pool[index]
                            let shown = visible.contains(photo.id)
                            let pinned = comparison.pinned == photo.id
                            let kept = comparison.kept.contains(photo.id)
                            Thumbnail(photo: photo, transform: library.transform(for: photo),
                                      selected: shown, cache: library.cache, index: index,
                                      selecting: false, marked: false,
                                      rating: library.pending[photo.id] ?? library.ratings[photo.id] ?? 0,
                                      colorLabel: library.labels[photo.id],
                                      flag: library.flags[photo.id]) {
                                library.focusComparison(on: photo)
                            }
                            .id(photo.id)
                            .frame(width: height, height: height)
                            .overlay {
                                if shown {
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.accentColor, lineWidth: 2)
                                }
                            }
                            .overlay(alignment: .topTrailing) {
                                if pinned {
                                    Image(systemName: "pin.circle.fill")
                                        .font(.callout)
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Color.accentColor)
                                        .padding(4)
                                        .accessibilityLabel("基准")
                                } else if kept {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.callout)
                                        .foregroundStyle(.green)
                                        .background(.black.opacity(0.45), in: .circle)
                                        .padding(4)
                                        .accessibilityLabel("已保留")
                                }
                            }
                            .opacity(shown ? 1 : 0.58)
                            .help(shown ? photo.name : "显示 \(photo.name) 参与对比")
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .onChange(of: comparison.photos.map(\.id), initial: true) { _, ids in
                    guard let first = ids.first else { return }
                    proxy.scrollTo(first, anchor: .center)
                }
            }
            .frame(height: height + 12)
            .background(.bar)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("对比照片，共 \(comparison.pool.count) 张，当前显示 \(comparison.photos.count) 张")
        }
    }
}
