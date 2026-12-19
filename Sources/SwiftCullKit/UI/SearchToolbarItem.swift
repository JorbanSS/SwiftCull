import AppKit
import SwiftUI

/// Collapsible search control for the window toolbar: clicking the magnifier expands
/// the field, and clicking elsewhere with an empty query collapses it again.
struct SearchToolbarItem: View {
    @Bindable var library: Library
    @ViewState private var expanded = false
    @ViewState private var focused = false
    @ViewState private var focusRequest = 0
    @ViewState private var showHint = false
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
                        .help("搜索照片、地点或日期；用 -词 排除")
                        .accessibilityLabel("搜索照片")
                        .transition(.opacity)
                    }
                }
                .frame(width: expanded ? 236 : 36, height: 28, alignment: .trailing)
                .animation(animation, value: expanded)
            }
        }
        .onAppear {
            if searchable && !library.searchQuery.isEmpty {
                expanded = true
                requestFocus(showHint: false)
            }
        }
        .onChange(of: searchable) { _, available in
            if !available { collapse() }
        }
        .onChange(of: library.searchQuery) { _, value in
            if !value.isEmpty {
                showHint = false
                if !expanded && searchable { expand(showHint: false) }
            } else if !focused && expanded {
                collapse()
            }
        }
        .onChange(of: library.searchActive) { _, active in
            if !active && library.searchQuery.isEmpty && !focused && expanded {
                collapse()
            }
        }
        .task(id: showHint) {
            guard showHint else { return }
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled else { return }
            showHint = false
        }
    }

    private var field: some View {
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
                .contentShape(Rectangle())
                .onTapGesture { requestFocus(showHint: false) }
            SearchTextField(text: $library.searchQuery,
                            placeholder: "搜索照片、地点或日期",
                            focusRequest: focusRequest,
                            onEscape: {
                                library.clearSearch()
                                collapse()
                            },
                            onFocusChange: { isFocused in
                                focused = isFocused
                                if isFocused { presentHintIfNeeded() }
                            })
                .frame(maxWidth: .infinity)
                .accessibilityLabel("搜索照片、地点或日期")
                .help("支持日期、星级和自然语言；空格分隔关键词，词前加减号可排除，例如：海边 日落 -人")
            if !library.searchQuery.isEmpty {
                Button("清除搜索", systemImage: "xmark.circle.fill") {
                    library.clearSearch()
                    requestFocus(showHint: false)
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
        .background(ClickOutsideObserver(active: expanded && library.searchQuery.isEmpty) {
            guard library.searchQuery.isEmpty else { return }
            collapse()
        })
        .popover(isPresented: $showHint, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text("搜索输入提示")
                    .font(.headline)
                Text("用空格分隔多个关键词，结果需同时匹配。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("在词前加减号排除，例如：海边 日落 -人")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(width: 280, alignment: .leading)
        }
    }

    private func expand(showHint: Bool = true) {
        withAnimation(animation) { expanded = true }
        requestFocus(showHint: showHint)
    }

    private func requestFocus(showHint shouldShowHint: Bool) {
        focusRequest &+= 1
        if shouldShowHint { presentHintIfNeeded() }
    }

    private func presentHintIfNeeded() {
        if SearchInputHint.shared.showOnFirstInput() {
            showHint = true
        }
    }

    private func collapse() {
        expanded = false
        focused = false
        showHint = false
    }
}

/// AppKit-backed text field so the field can become first responder immediately
/// after the toolbar item expands, without requiring a second click.
private struct SearchTextField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let focusRequest: Int
    let onEscape: () -> Void
    let onFocusChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.textColor = .labelColor
        field.placeholderString = placeholder
        field.isEditable = true
        field.isSelectable = true
        field.lineBreakMode = .byTruncatingTail
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.delegate = context.coordinator
        field.stringValue = text
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text {
            field.stringValue = text
        }
        if context.coordinator.lastFocusRequest != focusRequest {
            context.coordinator.lastFocusRequest = focusRequest
            context.coordinator.focus(field)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchTextField
        var lastFocusRequest = 0

        init(_ parent: SearchTextField) {
            self.parent = parent
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if let editor = field.currentEditor() as? NSTextView, editor.hasMarkedText() { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            parent.onFocusChange(true)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            parent.onFocusChange(false)
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }

        func focus(_ field: NSTextField) {
            Self.focus(field, attempt: 0)
        }

        private static func focus(_ field: NSTextField, attempt: Int) {
            DispatchQueue.main.async { [weak field] in
                guard let field else { return }
                if let window = field.window {
                    if window.firstResponder !== field {
                        window.makeFirstResponder(field)
                    }
                } else if attempt < 6 {
                    Self.focus(field, attempt: attempt + 1)
                }
            }
        }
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
