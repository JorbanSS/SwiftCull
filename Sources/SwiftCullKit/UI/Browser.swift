import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @Bindable var studio: CreationStudio
    @Binding var compact: Bool
    @Binding var inspector: Bool
    @ViewState private var hovering = false
    @ViewState private var window: NSWindow?
    @ViewState private var slideshowFullScreen = false
    @AppStorage("showQuickFolders") private var showFolders = true
    @AppStorage("recursive") private var recursive = false
    @AppStorage(QualityCheck.enabledKey) private var qualityEnabled = true
    @AppStorage(QualityCheck.selectionKey) private var qualitySelection = QualityCheck.all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0)
    }

    private var showsFootprintMap: Bool {
        library.showsFootprintMap && library.mode != .dashboard && library.mode != .creation && library.mode != .export
    }

    private var navigationTitle: String {
        if library.mode == .creation { return studio.editing ? studio.project.kind.rawValue : "创作" }
        if library.mode == .dashboard { return "看板" }
        if showsFootprintMap { return "足迹地图" }
        return library.title
    }

    private func syncSlideshowFullScreen(_ active: Bool) {
        guard let window else { return }
        if active {
            if window.styleMask.contains(.fullScreen) {
                slideshowFullScreen = false
            } else {
                slideshowFullScreen = true
                window.toggleFullScreen(nil)
            }
        } else if slideshowFullScreen, window.styleMask.contains(.fullScreen) {
            window.toggleFullScreen(nil)
        }
    }

    var body: some View {
        BrowserContent(library: library, studio: studio, compact: $compact, inspector: $inspector)
        .frame(minWidth: 680, minHeight: 490)
        .qualityHintOverlay()
        .navigationTitle(navigationTitle)
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 18).stroke(Color.accentColor, lineWidth: 3).padding(10) }
        }
        .modifier(BrowserDropTarget(library: library, studio: studio, recursive: recursive))
        .onDropSessionUpdated { session in
            hovering = session.phase == .entering || session.phase == .active
        }
        .toolbar {
            BrowserToolbar(library: library, studio: studio, showFolders: $showFolders,
                           inspector: $inspector, sidebarAnimation: sidebarAnimation)
        }
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbarVisibility(library.slideshowActive ? .hidden : .visible, for: .windowToolbar)
        .overlay {
            if let slideshow = library.slideshow {
                SlideshowView(library: library, session: slideshow)
                    .ignoresSafeArea()
            }
        }
        .background {
            WindowAccessor { window = $0 }
        }
        .onChange(of: qualityEnabled ? qualitySelection : 0, initial: true) { _, mask in
            library.configureQualityScan(mask: mask)
        }
        .onChange(of: library.slideshowActive) { _, active in
            syncSlideshowFullScreen(active)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { note in
            guard (note.object as? NSWindow) == window else { return }
            slideshowFullScreen = false
            if library.slideshowActive { library.endSlideshow() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { note in
            guard (note.object as? NSWindow) == window, slideshowFullScreen,
                  !library.slideshowActive, window?.styleMask.contains(.fullScreen) == true else { return }
            window?.toggleFullScreen(nil)
        }
        .task {
            await library.card.refreshDevices()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await library.card.refreshDevices() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await library.card.refreshDevices() }
        }
        .modifier(BrowserDialogsModifier(library: library))
    }
}
