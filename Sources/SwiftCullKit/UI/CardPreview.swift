import SwiftUI

/// Read-only preview of the current copy candidates. Browsing never changes the copy set.
struct CardPreview: View {
    let card: CardTransfer
    let cache: PreviewCache
    @Environment(\.dismiss) private var dismiss
    @ViewState private var index = 0
    @ViewState private var grid = true
    @ViewState private var preview: Preview?

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Picker("预览方式", selection: $grid) {
                    Label("单图", systemImage: "photo").tag(false)
                    Label("网格", systemImage: "square.grid.3x3").tag(true)
                }.pickerStyle(.segmented).labelStyle(.iconOnly).labelsHidden().fixedSize()
                    .help("切换单图和网格")
                Spacer()
                if !grid {
                    Button("上一张", systemImage: "chevron.left") { index -= 1 }
                        .keyboardShortcut(.leftArrow, modifiers: []).disabled(index == 0)
                    Text("\(index + 1) / \(card.matchCount)").monospacedDigit()
                    Button("下一张", systemImage: "chevron.right") { index += 1 }
                        .keyboardShortcut(.rightArrow, modifiers: []).disabled(index + 1 >= card.matchCount)
                } else { Text("\(card.matchCount) 张").foregroundStyle(.secondary) }
                Spacer()
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            if card.isCamera {
                camera
            } else if grid {
                ThumbnailViewport(items: card.matches, index: index, grid: true) { photo, i, side, _ in
                    Thumbnail(photo: photo, transform: PhotoTransform(), selected: i == index,
                              cache: cache, index: i, selecting: false, marked: false, rating: 0) {
                        index = i
                        grid = false
                    }.frame(width: side, height: side)
                }
            } else if card.matches.indices.contains(index) {
                let photo = card.matches[index]
                Stage(photo: photo, preview: preview, cache: cache, active: true,
                      transform: PhotoTransform(), showOverlay: true)
                    .task(id: photo.id) {
                        preview = nil
                        let result = await cache.preview(photo.id)
                        if !Task.isCancelled { preview = result }
                    }
            }
        }
        .frame(minWidth: 560, idealWidth: 870, minHeight: 360, idealHeight: 570)
        .qualityHintOverlay()
        .onChange(of: card.matchCount) {
            if card.matchCount == 0 { dismiss() }
            index = min(index, max(0, card.matchCount - 1))
        }
    }

    @ViewBuilder
    private var camera: some View {
        if grid {
            ThumbnailViewport(items: card.cameraMatches, index: index, grid: true) { entry, i, side, _ in
                Button {
                    index = i
                    grid = false
                } label: {
                    CardCameraThumbnail(side: side, card: card, entry: entry)
                }.buttonStyle(.plain).accessibilityLabel(entry.name)
            }
        } else if card.cameraMatches.indices.contains(index) {
            let entry = card.cameraMatches[index]
            GeometryReader { proxy in
                CardCameraThumbnail(side: min(proxy.size.width, proxy.size.height), card: card, entry: entry)
                    .id(entry.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Text(entry.name).lineLimit(1).padding(8)
        }
    }
}
