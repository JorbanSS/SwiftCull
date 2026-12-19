import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @Bindable var studio: CreationStudio
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0
    @AppStorage("folderWidth") private var folderWidth = 272.0
    @Binding var compact: Bool
    @Binding var inspector: Bool
    @ViewState private var hovering = false
    @ViewState private var window: NSWindow?
    @ViewState private var slideshowFullScreen = false
    @AppStorage("showQuickFolders") private var showFolders = true
    @AppStorage("recursive") private var recursive = false
    @AppStorage("stripHeight") private var stripHeight = 74.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LoadKey: Equatable {
        var cache: ObjectIdentifier
        var url: URL?
        var revision: Int
        var single: Bool
        var mode: Library.Mode
    }

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0)
    }

    private var showsFootprintMap: Bool {
        library.showsFootprintMap && library.mode != .dashboard && library.mode != .creation && library.mode != .export
    }

    private var mainContent: some View {
        GeometryReader { bounds in
            page(available: bounds.size.width)
                .frame(width: bounds.size.width, height: bounds.size.height)
                .clipped()
        }
    }

    private var searchPage: some View {
        mainContent
        .safeAreaInset(edge: .top, spacing: 0) {
            if library.visualSearchActive && library.mode != .dashboard && library.mode != .creation && !showsFootprintMap {
                VisualSearchToolbar(library: library)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .frame(minWidth: 680, minHeight: 490)
        .onGeometryChange(for: Bool.self) { [folderWidth] in $0.size.width < min(440, max(220, folderWidth)) + 590 } action: { compact = $0 }
        .navigationTitle(navigationTitle)
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 18).stroke(Color.accentColor, lineWidth: 3).padding(10) }
        }
        .dropDestination(for: URL.self, isEnabled: library.canImport) { urls, _ in
            if library.mode == .creation {
                studio.receive(urls, library: library)
                return
            }
            let tracks = urls.filter {
                $0.isFileURL && ["gpx", "csv", "tsv"].contains($0.pathExtension.lowercased())
            }
            if !tracks.isEmpty {
                library.presentGPXMatch(urls: tracks)
                return
            }
            let folders = urls.filter {
                $0.isFileURL && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if folders.isEmpty { library.issue = "请拖入照片文件夹、.gpx 轨迹或 .csv 足迹文件。" }
            else { library.open(folders, recursive: recursive) }
        }
        .onDropSessionUpdated { session in
            hovering = session.phase == .entering || session.phase == .active
        }
        .navigationSubtitle(compact && !showsFootprintMap ? "" : subtitle)
        .toolbar { tools }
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
        .task(id: LoadKey(cache: ObjectIdentifier(library.cache), url: library.selected?.id,
                          revision: library.previewRevision, single: !library.grid && !library.comparing, mode: library.mode)) {
            await updatePreview()
        }
        .onChange(of: ObjectIdentifier(library.cache)) { preview = nil; previewID = nil }
    }

    var body: some View {
        searchPage
        .alert("操作未完成", isPresented: Binding(
            get: { library.issue != nil }, set: { if !$0 { library.issue = nil } })
        ) { Button("好") { library.issue = nil } } message: { Text(library.issue ?? "") }
        .background {
            Color.clear.alert("将选中的 \(library.deleteCandidates.count) 张照片移到系统回收站？", isPresented: Binding(
                get: { !library.deleteCandidates.isEmpty },
                set: { if !$0 { library.deleteCandidates = [] } }
            ), presenting: library.deleteCandidates) { photos in
                Button("移到系统回收站", role: .destructive) { library.deletePermanently(photos) }
                Button("取消", role: .cancel) {}
            } message: { photos in
                if photos.count == 1, let photo = photos.first {
                    Text("“\(photo.name)”及其配对文件和关联的 XMP 会从原文件夹移到访达废纸篓。可在访达中恢复。")
                } else {
                    Text("所选照片、配对文件和关联的 XMP 会从原文件夹移到访达废纸篓。可在访达中恢复。")
                }
            }
        }
        .alert("删除收藏夹？", isPresented: Binding(
            get: { library.deleteCollectionCandidate != nil },
            set: { if !$0 { library.deleteCollectionCandidate = nil } }
        )) {
            Button("删除收藏夹", role: .destructive) { library.confirmDeleteCollection() }
            Button("取消", role: .cancel) { library.deleteCollectionCandidate = nil }
        } message: {
            Text("只删除收藏夹本身，不会删除或修改原片。")
        }
        .sheet(item: $library.collectionPrompt) { prompt in
            CollectionNameSheet(library: library, prompt: prompt)
        }
        .sheet(isPresented: $library.showCard) { CardPanel(card: library.card, cache: library.cache) }
        .alert("检测到设备", isPresented: Binding(
            get: { library.insertedDevice != nil },
            set: { if !$0 { library.insertedDevice = nil } }
        ), presenting: library.insertedDevice) { device in
            Button("前往拷卡") { library.openCard(for: device) }
            Button("稍后", role: .cancel) { library.insertedDevice = nil }
        } message: { device in
            Text("已连接“\(device.name)”。前往拷卡查看并导入其中的照片？")
        }
        .sheet(item: $library.addressRequest) { request in
            AddressSheet(library: library, targets: request.photos)
        }
        .sheet(item: $library.slideshowPrompt) { request in
            SlideshowStartSheet(library: library, request: request)
        }
        .sheet(item: $library.gpxMatchRequest) { request in
            GPXMatchSheet(library: library, request: request)
        }
        .sheet(isPresented: $library.showExport) {
            ExportSheet(library: library, photos: library.exportTargets, config: library.exportOptions)
                .onDisappear { library.exportTargets = [] }
        }
        .sheet(isPresented: $library.showShortcutReference) {
            ShortcutReferenceSheet(creating: library.mode == .creation)
        }
        .sheet(isPresented: $library.showDuplicateFinder) {
            DuplicateFinderSheet(library: library)
        }
        .sheet(isPresented: $library.showShutterCount) {
            ShutterCountSheet(library: library)
        }
    }

    private var navigationTitle: String {
        if library.mode == .creation { return studio.editing ? studio.project.kind.rawValue : "创作" }
        if library.mode == .dashboard { return "看板" }
        if showsFootprintMap { return "足迹地图" }
        return library.title
    }

    private var showsWorkspace: Bool {
        library.mode != .creation && library.mode != .dashboard && (library.selected != nil || library.filter.active
            || library.searchActive || library.comparing)
    }

    private var frame: Preview? {
        library.selected.flatMap { previewID == $0.id ? preview : library.cache.cached($0.id) }
    }

    private var showsLayoutPicker: Bool { library.mode != .dashboard && library.mode != .creation && !showsFootprintMap }
    private var showsPhotoEditing: Bool {
        library.mode != .dashboard && library.mode != .creation && !library.inBin && !library.comparing && !showsFootprintMap
    }

    private var subtitle: String {
        if showsFootprintMap {
            return "已定位 \(library.footprintLocatedCount) / 共 \(library.allPhotos.count) 张"
        }
        if library.mode == .dashboard { return "" }
        if library.mode == .creation {
            return studio.editing && !studio.project.photos.isEmpty ? "\(studio.project.photos.count) 张" : ""
        }
        if library.inBin && library.selecting { return "已选 \(library.exportPhotos.count) 张" }
        guard library.selected != nil else {
            return library.filter.active || library.searchActive ? "0 张" : ""
        }
        return "\(library.index + 1) / \(library.items.count)"
    }

    @ViewBuilder
    private func page(available: CGFloat) -> some View {
        if library.mode == .creation {
            CreationPage(studio: studio, library: library, width: available)
        } else if library.mode == .dashboard {
            AnalyticsDashboard(library: library)
        } else if !showsFootprintMap && !showsWorkspace && !library.inBin && (!library.browsing || library.folders.isEmpty) {
            Welcome(library: library)
        } else {
            workspace(available: available)
        }
    }

    private func workspace(available: CGFloat) -> some View {
        let foldersVisible = library.browsing && showFolders
        let leftMax = max(220, min(440, available - 360))
        let leftWidth = max(220, min(leftMax, folderWidth))
        let remaining = available - (foldersVisible ? leftWidth + 1 : 0)
        let mapMode = showsFootprintMap
        let showInfo = !mapMode && showsWorkspace && !library.grid && !library.comparing && inspector && remaining >= 589
        let maxWidth = max(310, min(480, remaining - 262))
        let width = min(maxWidth, max(310, inspectorWidth))
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if library.browsing {
                    HStack(spacing: 0) {
                        FolderList(library: library).frame(width: leftWidth)
                        Divider().overlay {
                            ResizeEdge(value: $folderWidth, range: 220...leftMax, initial: 272, leading: true).frame(width: 10)
                        }.zIndex(1)
                    }
                    .frame(width: foldersVisible ? leftWidth + 1 : 0, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .opacity(foldersVisible ? 1 : 0)
                    .allowsHitTesting(foldersVisible)
                    .accessibilityHidden(!foldersVisible)
                }
                ZStack {
                    if mapMode {
                        FootprintView(library: library)
                    } else if !showsWorkspace && !library.inBin {
                        Welcome(library: library)
                    } else if library.inBin && library.discarded.isEmpty {
                        ContentUnavailableView("回收站为空", systemImage: "trash")
                    } else {
                        PhotoCanvas(library: library, frame: frame)
                    }
                }
                .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                if showsWorkspace && !mapMode {
                    HStack(spacing: 0) {
                        Divider().overlay {
                            ResizeEdge(value: $inspectorWidth, range: 310...maxWidth, initial: 354).frame(width: 10)
                        }.zIndex(1)
                        ZStack {
                            if showInfo, let photo = library.selected {
                                Inspector(library: library, photo: photo, preview: frame)
                            } else {
                                Text("无照片信息").foregroundStyle(.secondary)
                            }
                        }
                        .frame(width: width).frame(maxHeight: .infinity)
                        .clipped()
                    }
                    .frame(width: showInfo ? width + 1 : 0, alignment: .trailing)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .opacity(showInfo ? 1 : 0)
                    .allowsHitTesting(showInfo)
                    .accessibilityHidden(!showInfo)
                }
            }
            .clipped()
            .animation(sidebarAnimation, value: showFolders)
            .animation(sidebarAnimation, value: inspector)
            if !mapMode && showsWorkspace && library.comparing {
                if library.comparisonShowsStrip && library.showFilmstrip {
                    Divider()
                    CompareFilmstrip(library: library)
                }
            } else if !mapMode && showsWorkspace && !library.comparing && (library.inBin || library.grid || library.showFilmstrip) {
                Divider()
                Controls(library: library, grid: library.grid, gridWidth: remaining)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) {
                        if !library.grid && library.showFilmstrip {
                            StripHandle().frame(height: 10).offset(y: -5)
                                .transition(.opacity)
                        }
                    }
                Filmstrip(library: library, grid: false, inspectorWidth: showInfo ? width : 0,
                          folderWidth: foldersVisible ? leftWidth : 0)
                    .frame(height: !library.grid && library.showFilmstrip ? stripHeight + 12 : 0, alignment: .bottom)
                    .clipped()
                    .opacity(!library.grid && library.showFilmstrip ? 1 : 0)
                    .allowsHitTesting(!library.grid && library.showFilmstrip)
                    .accessibilityHidden(library.grid || !library.showFilmstrip)
            }
        }
        .animation(sidebarAnimation, value: library.showFilmstrip)
    }

    private var slideshowHelp: String {
        if let reason = library.slideshowUnavailableReason { return reason }
        return "选择起始照片和顺序后，全屏播放当前范围或所选照片…"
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

    private func updatePreview() async {
        guard !library.grid, !library.comparing, library.mode != .dashboard, library.mode != .creation, !library.showsFootprintMap else { preview = nil; previewID = nil; return }
        guard let url = library.selected?.id else {
            previewID = nil
            preview = nil
            return
        }
        let result = await library.cache.load(url)
        guard !Task.isCancelled, library.selected?.id == url else { return }
        preview = result
        previewID = url
    }

    @ToolbarContentBuilder
    private var tools: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if library.mode == .dashboard || library.mode == .creation {
                Button("返回预览", systemImage: "chevron.left") {
                    library.mode = .preview
                }
                .labelStyle(.iconOnly)
                .help("返回预览")
            }
            if showsLayoutPicker {
                PhotoLayoutPicker(library: library)
            }
            if library.browsing {
                Button("文件夹", systemImage: "sidebar.left") {
                    withAnimation(sidebarAnimation) { showFolders.toggle() }
                }
                .help("显示或隐藏文件夹侧栏")
            }
        }
        if library.mode == .creation {
            ToolbarItem(placement: .primaryAction) {
                Button("打开工程…", systemImage: "folder") {
                    studio.open()
                }
                .disabled(library.exporting || studio.loading)
                .help("打开工程…")
            }
        } else if library.mode == .dashboard {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(activity: library.activity)
            }
            .sharedBackgroundVisibility(.visible)
        } else if library.mode != .creation && library.mode != .export {
            if showsPhotoEditing {
                PhotoTransformTools(library: library)
                ToolbarSpacer(.fixed, placement: .primaryAction)
                PhotoRatingTools(library: library)
                ToolbarSpacer(.fixed, placement: .primaryAction)
            }
            if library.comparing {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    if library.comparisonCanAdvance {
                        Button("上一张", systemImage: "chevron.left") {
                            library.advanceComparison(by: -1)
                        }
                        .help("用上一组候选替换对比照片")
                        Text(library.comparisonPositionText)
                            .font(.headline.monospacedDigit())
                            .fixedSize()
                            .accessibilityLabel("当前显示第 \(library.comparisonPositionText) 组候选")
                        Button("下一张", systemImage: "chevron.right") {
                            library.advanceComparison(by: 1)
                        }
                        .help("用下一组候选替换对比照片")
                    }
                    Button("退出对比", systemImage: "xmark") {
                        library.exitComparison()
                    }
                    .help("退出多图对比，返回原视图")
                }
                .sharedBackgroundVisibility(.visible)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if showsPhotoEditing { PhotoMarkingTools(library: library) }
                if library.inBin {
                    ActivityStatus(activity: library.activity)
                    Button("恢复", systemImage: "arrow.uturn.backward") {
                        library.restoreSelection()
                    }.disabled(!library.canDeletePermanently).help("将所选照片恢复到图库")
                    Button("移到系统回收站…", systemImage: "trash", role: .destructive) {
                        library.requestDeletePermanently()
                    }
                    .tint(.red)
                    .disabled(!library.canDeletePermanently).help("移到 macOS 系统回收站，可在访达废纸篓中恢复")
                } else if library.quick {
                    ActivityStatus(activity: library.activity)
                }
                if !library.inBin && showsWorkspace && !library.quick {
                    ActivityStatus(activity: library.activity)
                }
            }
            .sharedBackgroundVisibility(.visible)
            if library.quick && !library.grid && !library.comparing && !showsFootprintMap {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("保留", systemImage: "checkmark") {
                        library.requestDecision(.keep, animate: true)
                    }
                    .tint(.green)
                    .disabled(!library.canMove).help("保留并查看下一张")
                    Button("移入回收站", systemImage: "trash", role: .destructive) {
                        library.requestDecision(.discard, animate: false)
                    }
                    .tint(.red)
                    .disabled(!library.canMove).help("移入回收站")
                }
                .sharedBackgroundVisibility(.visible)
            }
            if !library.inBin && showsWorkspace && !library.grid && !showsFootprintMap {
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItemGroup(placement: .primaryAction) {
                    Button("缩略图", systemImage: "rectangle.bottomthird.inset.filled") {
                        withAnimation(sidebarAnimation) { library.showFilmstrip.toggle() }
                    }
                    .help("切换缩略图")
                    if !library.comparing {
                        Button("照片信息", systemImage: "sidebar.right") {
                            withAnimation(sidebarAnimation) { inspector = !inspector }
                        }
                        .foregroundStyle(.primary)
                        .help("切换照片信息")
                    }
                }
                .sharedBackgroundVisibility(.visible)
            }
            if !library.inBin && !library.comparing && !showsFootprintMap {
                ToolbarItem(placement: .primaryAction) {
                    Button("导出", systemImage: "square.and.arrow.up") {
                        library.presentExport()
                    }
                    .disabled(!library.canExport)
                    .help("导出所选照片…")
                }
            }
            if library.browsing && !library.inBin && !library.comparing && !showsFootprintMap {
                ToolbarItem(placement: .primaryAction) {
                    Button("播放幻灯片", systemImage: "play.rectangle") {
                        library.requestSlideshow()
                    }
                    .disabled(!library.canStartSlideshow)
                    .help(slideshowHelp)
                }
            }
            if !library.comparing && !showsFootprintMap {
                if library.searchActive && !library.visualSearchActive {
                    ToolbarSpacer(.fixed, placement: .primaryAction)
                    ToolbarItem(placement: .primaryAction) {
                        SearchResultStatus(library: library)
                    }
                }
                ToolbarSpacer(.fixed, placement: .primaryAction)
                ToolbarItem(placement: .primaryAction) {
                    SearchToolbarItem(library: library)
                }
            }
        }
    }
}
