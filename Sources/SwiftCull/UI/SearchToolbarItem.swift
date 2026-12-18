import SwiftUI

/// Collapsible search control for the window toolbar: clicking the magnifier expands
/// the field, and clicking elsewhere with an empty query collapses it again.
struct SearchToolbarItem: View {
    @Bindable var library: Library
    @ViewState private var expanded = false
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var searchable: Bool {
        !library.comparing && !library.showsFootprintMap
            && library.mode != .dashboard && library.mode != .creation && library.mode != .export
    }
    private var animation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.24, extraBounce: 0.03)
    }

    var body: some View {
        Group {
            if searchable {
                ZStack(alignment: .trailing) {
                    if expanded {
                        field.transition(.opacity)
                    } else {
                        Button("搜索照片", systemImage: "magnifyingglass") {
                            expand()
                        }
                        .labelStyle(.iconOnly)
                        .help("搜索照片、地点或日期")
                        .accessibilityLabel("搜索照片")
                        .transition(.opacity)
                    }
                }
                .frame(width: expanded ? 236 : 36, height: 28, alignment: .trailing)
                .animation(animation, value: expanded)
            }
        }
        .onAppear {
            if searchable && !library.searchQuery.isEmpty { expanded = true }
        }
        .onChange(of: searchable) { _, available in
            if !available { collapse() }
        }
        .onChange(of: library.searchQuery) { _, value in
            if !value.isEmpty && !expanded && searchable {
                expand()
            } else if value.isEmpty && !focused && expanded {
                collapse()
            }
        }
        .onChange(of: library.searchActive) { _, active in
            if !active && library.searchQuery.isEmpty && !focused && expanded {
                collapse()
            }
        }
        .task(id: expanded) {
            guard expanded, searchable else {
                focused = false
                return
            }
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, expanded else { return }
            focused = true
        }
    }

    private var field: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("搜索照片、地点或日期", text: $library.searchQuery)
                .textFieldStyle(.plain)
                .focused($focused)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("搜索照片、地点或日期")
            if !library.searchQuery.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") {
                    library.clearSearch()
                    Task {
                        try? await Task.sleep(for: .milliseconds(20))
                        guard expanded else { return }
                        focused = true
                    }
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("清除搜索")
                .accessibilityLabel("清除搜索")
            } else {
                Button("关闭搜索", systemImage: "xmark") {
                    collapse()
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("关闭搜索")
                .accessibilityLabel("关闭搜索")
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .onKeyPress(.escape) {
            library.clearSearch()
            collapse()
            return .handled
        }
        .onChange(of: focused) { _, isFocused in
            if !isFocused && library.searchQuery.isEmpty && expanded {
                collapse()
            }
        }
        .background(ClickOutsideObserver(active: expanded && library.searchQuery.isEmpty) {
            guard library.searchQuery.isEmpty else { return }
            focused = false
            collapse()
        })
    }

    private func expand() {
        withAnimation(animation) { expanded = true }
    }

    private func collapse() {
        withAnimation(animation) { expanded = false }
    }
}


/// Collapses the search field when the user clicks anywhere outside it.
private struct ClickOutsideObserver: NSViewRepresentable {
    let active: Bool
    let onOutsideClick: () -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onOutsideClick = onOutsideClick
        view.active = active
        return view
    }

    func updateNSView(_ view: TrackingView, context: Context) {
        view.onOutsideClick = onOutsideClick
        view.active = active
    }

    final class TrackingView: NSView {
        var active = false {
            didSet {
                guard active != oldValue else { return }
                updateMonitor()
            }
        }
        var onOutsideClick: (() -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func updateMonitor() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
            guard active else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let point = self.convert(event.locationInWindow, from: nil)
                if !self.bounds.contains(point) {
                    DispatchQueue.main.async { [weak self] in
                        self?.onOutsideClick?()
                    }
                }
                return event
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil { active = false }
            super.viewWillMove(toWindow: newWindow)
        }
    }
}
