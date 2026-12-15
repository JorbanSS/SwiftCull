import SwiftUI

/// Observe only the photo workspace. Inspector scrolling and horizontal trackpad panning stay native.
struct PhotoWheel: NSViewRepresentable {
    let library: Library

    func makeNSView(context: Context) -> Region { Region(library: library) }
    func updateNSView(_ view: Region, context: Context) { view.library = library }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.stop() }

    final class Region: NSView {
        var library: Library
        private var monitor: Any?
        private var wheel = Steps()

        init(library: Library) {
            self.library = library
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil, self.bounds.contains(self.convert(event.locationInWindow, from: nil)),
                      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX) else { return event }
                if event.momentumPhase.isEmpty {
                    let step = self.wheel.consume(delta: event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                                  timestamp: event.timestamp, began: event.phase.contains(.began))
                    let destination = self.library.index + step
                    if step != 0, self.library.items.indices.contains(destination) { self.library.select(destination) }
                }
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    struct Steps {
        private var distance = 0.0
        private var last = 0.0

        mutating func consume(delta: Double, precise: Bool, timestamp: Double, began: Bool) -> Int {
            guard delta != 0 else { return 0 }
            if !precise { return delta < 0 ? 1 : -1 }
            if began || timestamp - last > 0.22 || distance * delta < 0 { distance = 0 }
            last = timestamp
            distance += delta
            guard abs(distance) >= 44 else { return 0 }
            distance = 0
            return delta < 0 ? 1 : -1
        }
    }
}
