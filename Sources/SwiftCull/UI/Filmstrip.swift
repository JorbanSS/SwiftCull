import SwiftUI

struct GridLayout {
    let columns: Int
    let stride: CGFloat

    init(width: CGFloat, requested: Int) {
        let available = max(1, width - 18)
        columns = max(1, min(requested, Int(available / 60)))
        stride = available / CGFloat(columns)
    }
}

struct Filmstrip: View {
    let library: Library
    let grid: Bool
    var inspectorWidth: CGFloat = 0
    var folderWidth: CGFloat = 0
    @AppStorage("stripHeight") private var height = 74.0
    @AppStorage("gridColumns") private var gridColumns = 6
    @ViewState private var wheelColumns: Double?
    @ViewState private var pinchStart: CGFloat?
    @ViewState private var position = ScrollPosition()
    @ViewState private var resizing = false
    @ViewState private var offset: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let layout = GridLayout(width: proxy.size.width, requested: gridColumns)
            let ceiling = GridLayout(width: proxy.size.width, requested: 16).columns
            let columns = grid ? layout.columns : 1
            let stride = grid ? layout.stride : height + 6
            let count = library.items.count
            ScrollView(grid ? .vertical : .horizontal) {
                let lines = (count + columns - 1) / columns
                let length = CGFloat(lines) * stride + 18
                let viewport = grid ? proxy.size.height : proxy.size.width
                let start = min(lines, max(0, Int(offset / stride) - 2))
                let end = min(lines, start + Int(ceil(viewport / stride)) + 5)
                let first = min(count, start * columns)
                ThumbnailRows(library: library, grid: grid, columns: columns, stride: stride,
                              first: first, end: min(count, end * columns), resizing: resizing)
                .frame(width: grid ? CGFloat(columns) * stride + 18 : length,
                       height: grid ? length : height + 12)
                .frame(maxWidth: grid ? .infinity : nil)
                .background {
                    if grid == library.grid {
                        PhotoWheel(inspectorWidth: inspectorWidth, folderWidth: folderWidth, strip: !grid, resizing: $resizing) { event, _ in
                            guard event.modifierFlags.contains(.command) else { return false }
                            let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.005 : 0.09)
                            if grid {
                                let base = wheelColumns ?? Double(columns)
                                let next = min(Double(ceiling), max(1, base * exp(-delta)))
                                wheelColumns = next
                                gridColumns = Int(next.rounded())
                            } else { resize(height * exp(delta)) }
                            return true
                        }
                    }
                }
            }
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let start = pinchStart ?? (grid ? Double(columns) : height)
                    pinchStart = start
                    if grid {
                        wheelColumns = nil
                        gridColumns = min(ceiling, max(1, Int((start / value.magnification).rounded())))
                    } else { resize(start * value.magnification) }
                }
                .onEnded { _ in pinchStart = nil })
            .scrollPosition($position)
            .scrollIndicators(.never, axes: .horizontal)
            .onScrollGeometryChange(for: CGFloat.self) { grid ? $0.visibleRect.minY : $0.visibleRect.minX } action: { _, value in
                offset = value
            }
            .onChange(of: ceiling) { wheelColumns = nil }
            .onChange(of: gridColumns) {
                if wheelColumns?.rounded() != Double(gridColumns) { wheelColumns = nil }
            }
            .onChange(of: library.grid == grid ? library.index : nil, initial: true) {
                reveal(columns: columns, stride: stride, viewport: proxy.size)
            }
            .onChange(of: columns) {
                reveal(columns: columns, stride: stride, viewport: proxy.size)
            }
            .onChange(of: grid ? nil : stride) {
                reveal(columns: columns, stride: stride, viewport: proxy.size)
            }
        }
        .frame(height: grid ? nil : height + 12)
    }

    private func resize(_ size: CGFloat) {
        height = min(180, max(48, size))
    }

    // Fixed-size rows let us jump directly to a distant selection without measuring earlier cells.
    private func reveal(columns: Int, stride: CGFloat, viewport: CGSize) {
        guard library.grid == grid else { return }
        let start = CGFloat(library.index / columns) * stride + 12
        let length = grid ? viewport.height : viewport.width
        let end = start + stride - 6
        guard start < offset || end > offset + length else { return }
        let target = max(0, start < offset ? start - 12 : end - length + 12)
        if grid { position.scrollTo(y: target) } else { position.scrollTo(x: target) }
    }

}

// Keep cell construction independent of pixel-by-pixel viewport changes.
private struct ThumbnailRows: View {
    let library: Library
    let grid: Bool
    let columns: Int
    let stride: CGFloat
    let first: Int
    let end: Int
    let resizing: Bool
    @AppStorage("animateDeletion") private var animate = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var lastClick: (id: URL, time: TimeInterval)?

    var body: some View {
        let photos = library.items
        let visible = photos[min(first, photos.count)..<min(end, photos.count)]
        ZStack(alignment: .topLeading) {
            Color.clear
            ForEach(Array(visible.enumerated()), id: \.element.id) { entry in
                let i = first + entry.offset
                cell(entry.element, index: i, side: stride - 6)
                    .transition(.asymmetric(insertion: .identity, removal: .scale(scale: 0.6).combined(with: .opacity)))
                    .offset(x: 12 + CGFloat(grid ? i % columns : i) * stride,
                            y: grid ? 12 + CGFloat(i / columns) * stride : 6)
            }
        }
    }

    @ViewBuilder
    private func cell(_ item: Photo, index i: Int, side: CGFloat) -> some View {
        let removing = library.departing == item.id
        let tile = Thumbnail(photo: item, transform: library.transform(for: item), selected: i == library.index,
                      cache: library.cache, index: i, selecting: library.selecting,
                      marked: library.marked.contains(item.id),
                      rating: library.pending[item.id] ?? library.ratings[item.id] ?? 0,
                      burstCount: library.burstBadge(for: item) ?? 0,
                      burstExpanded: library.burstGroup(for: item).map { library.isBurstExpanded($0.id) } ?? false,
                      onToggleBurst: library.burstCollapseApplies && library.burstGroup(for: item) != nil
                          ? { if let group = library.burstGroup(for: item) { library.toggleBurst(group.id) } }
                          : nil,
                      colorLabel: library.labels[item.id],
                      flag: library.flags[item.id],
                      similarity: library.visualSearchActive ? library.visualScores[item.id] : nil) {
                let flags = NSEvent.modifierFlags
                let plain = grid && flags.intersection([.command, .shift, .option, .control]).isEmpty
                let now = ProcessInfo.processInfo.systemUptime
                if plain, let previous = lastClick, previous.id == item.id,
                   now - previous.time <= NSEvent.doubleClickInterval {
                    lastClick = nil
                    library.select(i)
                    library.grid = false
                } else {
                    lastClick = plain ? (item.id, now) : nil
                    if library.comparing { library.exitComparison() }
                    library.pick(i, modifiers: flags)
                }
            }
        if resizing {
            tile.label(image: library.cache.cached(item.id, thumbnail: true)?.image)
                .frame(width: side, height: side)
        } else {
            tile.frame(width: side, height: side)
            .scaleEffect(removing ? 0.6 : 1)
            .opacity(removing ? 0 : 1)
            .contextMenu {
                if !library.inBin {
                    Button("查找视觉相似照片", systemImage: "photo.on.rectangle.angled") {
                        library.findVisuallySimilar(to: item)
                    }
                    if library.visualSearchActive {
                        Button("对比相似照片（固定基准）", systemImage: "rectangle.split.2x1") {
                            library.startVisualComparison(pinned: item)
                        }
                    }
                    if library.selecting, (2...4).contains(library.marked.count) {
                        Button("对比所选照片（\(library.marked.count) 张）", systemImage: "rectangle.split.2x1") {
                            library.startMarkedComparison()
                        }
                    }
                    Divider()
                }
                if let group = library.burstGroup(for: item), group.count >= 2 {
                    Button("对比这组连拍（\(group.count) 张）", systemImage: "rectangle.split.2x1") {
                        library.startBurstComparison(for: item)
                    }
                    if library.burstCollapseApplies {
                        Button(library.isBurstExpanded(group.id) ? "折叠连拍组（\(group.count) 张）"
                                                                 : "展开连拍组（\(group.count) 张）",
                               systemImage: "photo.stack") {
                            library.toggleBurst(group.id)
                        }
                    }
                    Divider()
                }
                EditorMenu(photo: item, library: library)
                if !library.inBin {
                    Menu("旗标", systemImage: library.flags[item.id] == .picked ? "flag.fill"
                         : (library.flags[item.id] == .rejected ? "flag.slash.fill" : "flag")) {
                        Button("标为选取") { library.setFlag(.picked, for: [item]) }
                        Button("标为排除") { library.setFlag(.rejected, for: [item]) }
                        Divider()
                        Button("取消旗标") { library.setFlag(.unflagged, for: [item]) }
                    }
                    .disabled(library.moving || library.addressWriting || library.importing || library.exporting)
                    Menu("颜色标签", systemImage: "circle.fill") {
                        ForEach(PhotoColorLabel.allCases, id: \.self) { label in
                            Button(label.title + (label.shortcutKey.map { "（\($0)）" } ?? "")) {
                                library.setLabel(label, for: [item])
                            }
                        }
                        Divider()
                        Button("无标签") { library.setLabel(nil, for: [item]) }
                    }
                    .disabled(library.moving || library.addressWriting || library.importing || library.exporting)
                }
                Divider()
                Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting(item.files)
                }
                Button("复制", systemImage: "doc.on.doc") {
                    let board = NSPasteboard.general
                    board.clearContents()
                    board.writeObjects(item.files.map { $0 as NSURL })
                }
                if !library.inBin && item.raw != nil {
                    Button("仅清理 RAW，保留 JPEG", systemImage: "trash.slash") {
                        library.cleanupRAW([item])
                    }
                    .disabled(!library.canCleanupRAW || !library.canDiscard(item))
                }
                Divider()
                Button(library.inBin ? "彻底删除…" : "删除", systemImage: "trash", role: .destructive) {
                    guard let index = library.items.firstIndex(of: item) else { return }
                    library.select(index)
                    if library.inBin { library.requestDeletePermanently(item) }
                    else { library.requestDecision(.discard, animate: animate && !reduceMotion) }
                }
                .disabled(library.inBin ? !library.canDeletePermanently : !library.canDiscard(item))
            }
        }
    }
}
