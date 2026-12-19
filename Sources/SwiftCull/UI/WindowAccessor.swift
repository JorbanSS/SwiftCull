import AppKit
import SwiftUI

/// Reports the hosting NSWindow without triggering state changes during a SwiftUI update.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: @MainActor (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowObservingView {
        let view = WindowObservingView()
        view.onWindowChange = onWindow
        return view
    }

    func updateNSView(_ nsView: WindowObservingView, context: Context) {
        nsView.onWindowChange = onWindow
    }
}

final class WindowObservingView: NSView {
    var onWindowChange: (@MainActor (NSWindow?) -> Void)?
    private var reported: ObjectIdentifier?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Task { @MainActor [weak self] in
            guard let self else { return }
            let current = self.window.map { ObjectIdentifier($0) }
            guard current != self.reported else { return }
            self.reported = current
            self.onWindowChange?(self.window)
        }
    }
}
