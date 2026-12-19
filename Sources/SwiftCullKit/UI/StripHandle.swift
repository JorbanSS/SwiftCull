import SwiftUI

struct StripHandle: View {
    @AppStorage("stripHeight") private var height = 74.0

    var body: some View {
        ResizeEdge(value: $height, range: 48...180, initial: 74, horizontal: false, label: "缩略图高度")
    }
}

struct ResizeEdge: NSViewRepresentable {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let initial: Double
    var horizontal = true
    var leading = false
    var label = "侧栏宽度"

    func makeNSView(context: Context) -> Edge { Edge(config: self) }
    func updateNSView(_ edge: Edge, context: Context) { edge.config = self }

    final class Edge: NSView {
        var config: ResizeEdge
        private var origin: (position: CGFloat, value: Double)?

        init(config: ResizeEdge) {
            self.config = config
            super.init(frame: .zero)
            toolTip = "拖动调整\(config.label)，双击还原"
            setAccessibilityElement(true)
            setAccessibilityRole(.splitter)
            setAccessibilityLabel(config.label)
        }

        required init?(coder: NSCoder) { nil }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: config.horizontal ? .resizeLeftRight : .resizeUpDown)
        }

        private func position(_ event: NSEvent) -> CGFloat {
            config.horizontal ? (config.leading ? 1 : -1) * event.locationInWindow.x : event.locationInWindow.y
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 {
                resize(config.initial)
                origin = nil
            } else {
                origin = (position(event), clamped(config.value))
            }
        }

        override func mouseDragged(with event: NSEvent) {
            guard let origin else { return }
            resize(origin.value + position(event) - origin.position)
        }

        override func mouseUp(with event: NSEvent) { origin = nil }

        private func clamped(_ value: Double) -> Double {
            min(config.range.upperBound, max(config.range.lowerBound, value.rounded()))
        }

        private func resize(_ value: Double) { config.value = clamped(value) }
        override func accessibilityValue() -> Any? { clamped(config.value) }
        override func accessibilityPerformIncrement() -> Bool { resize(clamped(config.value) + 8); return true }
        override func accessibilityPerformDecrement() -> Bool { resize(clamped(config.value) - 8); return true }
    }
}
