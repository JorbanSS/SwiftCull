import SwiftUI

extension NSEvent {
    var isCommandWheelZoom: Bool {
        modifierFlags.contains(.command) && !hasPreciseScrollingDeltas && phase.isEmpty && momentumPhase.isEmpty
    }
}

/// Translate the vertical wheel into horizontal movement without changing selection.
struct PhotoWheel: NSViewRepresentable {
    var inspectorWidth: CGFloat = 0
    var folderWidth: CGFloat = 0
    var strip = false
    var resizing: Binding<Bool>?
    let handle: (NSEvent, CGPoint) -> Bool
    func makeNSView(context: Context) -> Region { Region() }
    func updateNSView(_ view: Region, context: Context) {
        view.inspectorWidth = inspectorWidth
        view.folderWidth = folderWidth
        view.strip = strip
        view.resizing = resizing
        view.handle = handle
    }
    static func dismantleNSView(_ view: Region, coordinator: ()) { view.stop() }

    final class Region: NSView {
        var inspectorWidth: CGFloat = 0
        var folderWidth: CGFloat = 0
        var strip = false
        var handle: ((NSEvent, CGPoint) -> Bool)?
        override var isFlipped: Bool { true }
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        var resizing: Binding<Bool>?
        override func viewWillStartLiveResize() {
            super.viewWillStartLiveResize()
            resizing?.wrappedValue = true
        }
        override func viewDidEndLiveResize() {
            super.viewDidEndLiveResize()
            resizing?.wrappedValue = false
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                      window.attachedSheet == nil else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                let inside = self.enclosingScrollView.map {
                    $0.bounds.contains($0.convert(event.locationInWindow, from: nil))
                } ?? self.bounds.contains(point)
                if inside, self.handle?(event, point) == true { return nil }
                guard self.strip, !event.modifierFlags.contains(.command),
                      abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX),
                      self.scrollList(at: event.locationInWindow, delta: event.scrollingDeltaY,
                                      precise: event.hasPreciseScrollingDeltas) else { return event }
                return nil
            }
        }

        func scrollList(at point: NSPoint, delta: CGFloat, precise: Bool) -> Bool {
            guard let window, let scroll = enclosingScrollView else { return false }
            // Extend the filmstrip's span over the image, leaving the inspector alone.
            var area = scroll.convert(scroll.bounds, to: nil)
            if point.y > area.maxY {
                guard !precise else { return false }
                area.origin.x += folderWidth
                area.size.width -= inspectorWidth + folderWidth
            }
            area.size.height = window.contentLayoutRect.maxY - area.minY
            guard area.contains(point) else { return false }
            let clip = scroll.contentView
            var rect = clip.bounds
            rect.origin.x -= delta * (precise ? 1 : 36)
            clip.scroll(to: clip.constrainBoundsRect(rect).origin)
            scroll.reflectScrolledClipView(clip)
            return true
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
