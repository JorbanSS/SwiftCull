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

// Keep precise scroll geometry for keyboard reveal without publishing pixel-by-pixel changes.
private final class ScrollOffset {
    var value: CGFloat = 0
}

struct ThumbnailViewport<Item: Identifiable, Cell: View>: View {
    let items: [Item]
    let index: Int
    let grid: Bool
    var inspectorWidth: CGFloat = 0
    var folderWidth: CGFloat = 0
    @ViewBuilder let cell: (Item, Int, CGFloat, Bool) -> Cell
    @AppStorage("stripHeight") private var height = 74.0
    @AppStorage("gridColumns") private var gridColumns = 6
    @ViewState private var wheelColumns: Double?
    @ViewState private var pinchStart: CGFloat?
    @ViewState private var position = ScrollPosition()
    @ViewState private var resizing = false
    @ViewState private var offset = ScrollOffset()
    @ViewState private var firstLine = 0

    var body: some View {
        GeometryReader { proxy in
            let layout = GridLayout(width: proxy.size.width, requested: gridColumns)
            let ceiling = GridLayout(width: proxy.size.width, requested: 16).columns
            let columns = grid ? layout.columns : 1
            let stride = grid ? layout.stride : height + 6
            let count = items.count
            ScrollView(grid ? .vertical : .horizontal) {
                let lines = (count + columns - 1) / columns
                let length = CGFloat(lines) * stride + 18
                let viewport = grid ? proxy.size.height : proxy.size.width
                let start = min(lines, max(0, firstLine - 2))
                let end = min(lines, start + Int(ceil(viewport / stride)) + 5)
                let first = min(count, start * columns)
                let visible = items[first..<min(count, end * columns)]
                ZStack(alignment: .topLeading) {
                    Color.clear
                    ForEach(visible.enumerated(), id: \.element.id) { entry in
                        let i = first + entry.offset
                        cell(entry.element, i, stride - 6, resizing)
                            .offset(x: 12 + CGFloat(grid ? i % columns : i) * stride,
                                    y: grid ? 12 + CGFloat(i / columns) * stride : 6)
                    }
                }
                .frame(width: grid ? CGFloat(columns) * stride + 18 : length,
                       height: grid ? length : height + 12)
                .frame(maxWidth: grid ? .infinity : nil)
                .background {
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
                offset.value = value
                let line = max(0, Int(value / stride))
                if firstLine != line { firstLine = line }
            }
            .onChange(of: ceiling) { wheelColumns = nil }
            .onChange(of: gridColumns) {
                if wheelColumns?.rounded() != Double(gridColumns) { wheelColumns = nil }
            }
            .onChange(of: index, initial: true) {
                reveal(columns: columns, stride: stride, viewport: proxy.size)
            }
            .onChange(of: stride) { firstLine = max(0, Int(offset.value / stride)) }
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
        if !grid {
            // Keep the active photo centered in the bottom filmstrip, not merely visible.
            let itemCenter = 12 + CGFloat(index) * stride + (stride - 6) / 2
            let contentWidth = CGFloat(items.count) * stride + 18
            let target = min(max(0, contentWidth - viewport.width),
                             max(0, itemCenter - viewport.width / 2))
            position.scrollTo(x: target)
            return
        }
        let start = CGFloat(index / columns) * stride + 12
        let length = viewport.height
        let end = start + stride - 6
        let offset = self.offset.value
        guard start < offset || end > offset + length else { return }
        let target = max(0, start < offset ? start - 12 : end - length + 12)
        position.scrollTo(y: target)
    }

}
