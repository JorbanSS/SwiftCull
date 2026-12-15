import SwiftUI

struct StripHandle: View {
    @AppStorage("stripHeight") private var height = 74.0
    @ViewState private var startHeight: Double?
    @ViewState private var hovered = false

    var body: some View {
        Capsule()
            .fill(hovered || startHeight != nil ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            .frame(width: 42, height: 4)
            .frame(maxWidth: .infinity).frame(height: 12)
            .contentShape(.rect)
            .onHover { inside in
                guard inside != hovered else { return }
                hovered = inside
                if inside { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
            }
            .onDisappear { if hovered { NSCursor.pop(); hovered = false } }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { drag in
                    let base = startHeight ?? height
                    startHeight = base
                    height = min(180, max(48, (base - drag.translation.height).rounded()))
                }
                .onEnded { _ in startHeight = nil })
            .onTapGesture(count: 2) { height = 74 }
            .help("拖动调整缩略图高度，双击还原")
            .accessibilityLabel("缩略图高度")
            .accessibilityValue("\(Int(height)) 点")
            .accessibilityAdjustableAction { direction in
                height = min(180, max(48, height + (direction == .increment ? 8 : -8)))
            }
    }
}
