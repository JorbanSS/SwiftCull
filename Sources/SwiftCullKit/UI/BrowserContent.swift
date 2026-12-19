import Observation
import SwiftUI

@MainActor private func browserShowsFootprintMap(_ library: Library) -> Bool {
    library.showsFootprintMap && library.mode != .dashboard && library.mode != .creation && library.mode != .export
}

struct BrowserContent: View {
    let library: Library
    let studio: CreationStudio
    @Binding var compact: Bool
    let inspector: Binding<Bool>
    @AppStorage("folderWidth") private var folderWidth = 272.0

    var body: some View {
        GeometryReader { bounds in
            BrowserPage(library: library, studio: studio, available: bounds.size.width, inspector: inspector)
                .frame(width: bounds.size.width, height: bounds.size.height)
                .clipped()
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if library.visualSearchActive && library.mode != .dashboard && library.mode != .creation && !browserShowsFootprintMap(library) {
                VisualSearchToolbar(library: library)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
        .onGeometryChange(for: Bool.self) { [folderWidth] in
            $0.size.width < min(440, max(220, folderWidth)) + 590
        } action: { compact = $0 }
        .modifier(BrowserSubtitleModifier(library: library, compact: $compact))
    }
}

private struct BrowserPage: View {
    let library: Library
    let studio: CreationStudio
    let available: CGFloat
    let inspector: Binding<Bool>

    var body: some View {
        if library.mode == .creation {
            CreationPage(studio: studio, library: library, width: available)
        } else if library.mode == .dashboard {
            AnalyticsDashboard(library: library)
        } else {
            BrowserWorkspaceShell(library: library, available: available, inspector: inspector)
        }
    }
}

private struct BrowserSubtitleModifier: ViewModifier {
    let library: Library
    @Binding var compact: Bool

    private var showsFootprintMap: Bool { browserShowsFootprintMap(library) }

    private var subtitle: String {
        if library.showsPeople { return "" }
        if showsFootprintMap {
            return "已定位 \(library.footprintLocatedCount) / 共 \(library.allPhotos.count) 张"
        }
        if library.mode == .dashboard { return "" }
        if library.mode == .creation {
            return ""
        }
        if library.inBin && library.selecting { return "已选 \(library.exportPhotos.count) 张" }
        guard library.selected != nil else {
            return library.filter.active || library.searchActive ? "0 张" : ""
        }
        return "\(library.index + 1) / \(library.items.count)"
    }

    func body(content: Content) -> some View {
        content.navigationSubtitle(compact && !showsFootprintMap ? "" : subtitle)
    }
}

@Observable @MainActor
final class BrowserPreviewPresenter {
    var preview: Preview?
    var previewID: URL?

    func reset() {
        preview = nil
        previewID = nil
    }

    func update(_ library: Library) async {
        guard !library.grid, !library.comparing, library.mode != .dashboard,
              library.mode != .creation, !library.showsFootprintMap else {
            reset()
            return
        }
        guard let url = library.selected?.id else {
            reset()
            return
        }
        let result = await library.cache.load(url)
        guard !Task.isCancelled, library.selected?.id == url else { return }
        preview = result
        previewID = url
    }

    func frame(for library: Library) -> Preview? {
        library.selected.flatMap { previewID == $0.id ? preview : library.cache.cached($0.id) }
    }
}

private struct BrowserPreviewLoader: View {
    let library: Library
    let presenter: BrowserPreviewPresenter

    private struct LoadKey: Equatable {
        var cache: ObjectIdentifier
        var url: URL?
        var revision: Int
        var single: Bool
        var mode: Library.Mode
    }

    var body: some View {
        Color.clear
            .task(id: LoadKey(cache: ObjectIdentifier(library.cache), url: library.selected?.id,
                              revision: library.previewRevision,
                              single: !library.grid && !library.comparing, mode: library.mode)) {
                await presenter.update(library)
            }
            .onChange(of: ObjectIdentifier(library.cache)) { presenter.reset() }
    }
}

private struct BrowserWorkspaceShell: View {
    let library: Library
    let available: CGFloat
    let inspector: Binding<Bool>
    @ViewState private var presenter = BrowserPreviewPresenter()
    @AppStorage("showQuickFolders") private var showFolders = true
    @AppStorage("folderWidth") private var folderWidth = 272.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0)
    }

    var body: some View {
        let foldersVisible = library.browsing && showFolders
        let hasFolders = !library.folders.isEmpty
        let leftMax = max(220, min(440, available - 360))
        let leftWidth = max(220, min(leftMax, folderWidth))
        let remaining = available - ((foldersVisible && hasFolders) ? leftWidth + 1 : 0)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if library.browsing && hasFolders {
                    HStack(spacing: 0) {
                        FolderList(library: library).frame(width: leftWidth)
                        Divider().overlay {
                            ResizeEdge(value: $folderWidth, range: 220...leftMax, initial: 272, leading: true)
                                .frame(width: 10)
                        }.zIndex(1)
                    }
                    .frame(width: foldersVisible ? leftWidth + 1 : 0, alignment: .leading)
                    .frame(maxHeight: .infinity)
                    .clipped()
                    .opacity(foldersVisible ? 1 : 0)
                    .allowsHitTesting(foldersVisible)
                    .accessibilityHidden(!foldersVisible)
                }
                BrowserCenterPane(library: library, presenter: presenter)
                    .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                BrowserInspectorPane(library: library, presenter: presenter,
                                     remaining: remaining, inspector: inspector)
            }
            .clipped()
            .animation(sidebarAnimation, value: showFolders)
            .animation(sidebarAnimation, value: inspector.wrappedValue)
            BrowserBottomPane(library: library, remaining: remaining,
                              leftWidth: leftWidth, foldersVisible: foldersVisible && hasFolders,
                              inspector: inspector)
        }
        .background {
            BrowserPreviewLoader(library: library, presenter: presenter)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct BrowserCenterPane: View {
    let library: Library
    let presenter: BrowserPreviewPresenter

    private var showsWorkspace: Bool {
        library.selected != nil || library.filter.active || library.searchActive || library.comparing
    }

    var body: some View {
        ZStack {
            if library.showsPeople {
                PeopleView(library: library)
            } else if browserShowsFootprintMap(library) {
                FootprintView(library: library)
            } else if !showsWorkspace && !library.inBin && (!library.browsing || library.folders.isEmpty) {
                Welcome(library: library)
            } else if library.inBin && library.discarded.isEmpty {
                ContentUnavailableView("回收站为空", systemImage: "trash")
            } else {
                PhotoCanvas(library: library, frame: presenter.frame(for: library))
            }
        }
    }
}

private struct BrowserInspectorPane: View {
    let library: Library
    let presenter: BrowserPreviewPresenter
    let remaining: CGFloat
    let inspector: Binding<Bool>
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0

    private var showsWorkspace: Bool {
        library.selected != nil || library.filter.active || library.searchActive || library.comparing
    }

    var body: some View {
        let mapMode = browserShowsFootprintMap(library)
        let showInfo = !mapMode && showsWorkspace && !library.grid && !library.comparing
            && inspector.wrappedValue && remaining >= 589
        let maxWidth = max(310, min(480, remaining - 262))
        let width = min(maxWidth, max(310, inspectorWidth))
        return HStack(spacing: 0) {
            Divider().overlay {
                ResizeEdge(value: $inspectorWidth, range: 310...maxWidth, initial: 354).frame(width: 10)
            }.zIndex(1)
            ZStack {
                if showInfo, let photo = library.selected {
                    Inspector(library: library, photo: photo, preview: presenter.frame(for: library))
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

private struct BrowserBottomPane: View {
    let library: Library
    let remaining: CGFloat
    let leftWidth: CGFloat
    let foldersVisible: Bool
    let inspector: Binding<Bool>
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0
    @AppStorage("stripHeight") private var stripHeight = 74.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var sidebarAnimation: Animation? {
        reduceMotion ? nil : .smooth(duration: 0.28, extraBounce: 0)
    }

    private var showsWorkspace: Bool {
        library.selected != nil || library.filter.active || library.searchActive || library.comparing
    }

    private var showInfo: Bool {
        !browserShowsFootprintMap(library) && showsWorkspace && !library.grid && !library.comparing
            && inspector.wrappedValue && remaining >= 589
    }

    private var inspectorBoxWidth: CGFloat {
        let maxWidth = max(310, min(480, remaining - 262))
        return min(maxWidth, max(310, inspectorWidth))
    }

    var body: some View {
        let mapMode = browserShowsFootprintMap(library)
        VStack(spacing: 0) {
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
                Filmstrip(library: library, grid: false, inspectorWidth: showInfo ? inspectorBoxWidth : 0,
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
}

struct BrowserDropTarget: ViewModifier {
    let library: Library
    let studio: CreationStudio
    let recursive: Bool

    func body(content: Content) -> some View {
        content.dropDestination(for: URL.self, isEnabled: library.canImport) { urls, _ in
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
    }
}

struct BrowserDialogsModifier: ViewModifier {
    @Bindable var library: Library

    func body(content: Content) -> some View {
        @Bindable var people = library.people
        content
            .sheet(item: $people.prompt) { prompt in
                PeopleDialog(library: library, prompt: prompt)
            }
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
            .sheet(item: $library.dateTimeRequest) { request in
                DateTimeSheet(library: library, targets: request.photos)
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
}

struct BrowserToolbar: ToolbarContent {
    let library: Library
    let studio: CreationStudio
    let showFolders: Binding<Bool>
    let inspector: Binding<Bool>
    let sidebarAnimation: Animation?

    private var showsFootprintMap: Bool { browserShowsFootprintMap(library) }
    private var showsWorkspace: Bool {
        library.mode != .creation && library.mode != .dashboard && (library.selected != nil || library.filter.active
            || library.searchActive || library.comparing)
    }
    private var showsLayoutPicker: Bool {
        library.mode != .dashboard && library.mode != .creation && !showsFootprintMap && !library.showsPeople
    }
    private var showsPhotoEditing: Bool {
        library.mode != .dashboard && library.mode != .creation && !library.inBin && !library.comparing && !showsFootprintMap
    }

    var body: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            if library.mode == .dashboard || library.mode == .creation {
                Button("返回预览", systemImage: "chevron.left") {
                    library.mode = .preview
                }
                .labelStyle(.iconOnly)
                .help("返回预览")
            }
            if library.showsPeople {
                Button("返回全部照片", systemImage: "chevron.left") { library.browse(nil) }
                    .help("返回全部照片")
            } else if library.browsing && library.currentSource.isPeople && !showsFootprintMap {
                Button("返回人物与宠物", systemImage: "chevron.left") { library.browsePeople() }
                    .help("返回人物与宠物")
            }
            if showsLayoutPicker {
                PhotoLayoutPicker(library: library)
            }
            if library.browsing {
                Button("文件夹", systemImage: "sidebar.left") {
                    withAnimation(sidebarAnimation) { showFolders.wrappedValue.toggle() }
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
                Button("更新看板", systemImage: "arrow.clockwise") {
                    library.refreshAnalytics()
                }
                .disabled(library.analyticsProgress != nil || library.slideshowActive)
                .help("重新统计全图库看板数据")
                Button("导出报告长图…", systemImage: "square.and.arrow.up") {
                    library.showReport = true
                }
                .disabled(library.analyticsSnapshot == nil || library.slideshowActive)
                .help("生成并导出复盘报告长图")
                Button("相机快门次数…", systemImage: "camera.aperture") {
                    library.showShutterCount = true
                }
                .disabled(library.slideshowActive)
                .help("查看相机机身快门次数")
                ActivityStatus(activity: library.activity)
            }
            .sharedBackgroundVisibility(.visible)
        } else if library.showsPeople {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(activity: library.activity)
                if library.people.installed { PeopleToolbarMenu(library: library) }
            }
        } else if library.mode != .creation && library.mode != .export {
            if library.currentSource.isPeople && !showsFootprintMap && !library.comparing {
                ToolbarItem(placement: .primaryAction) { PeopleToolbarMenu(library: library) }
            }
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
                    BinRestoreToolbarButton(library: library)
                    BinDeleteToolbarButton(library: library)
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
                    QuickKeepToolbarButton(library: library)
                    QuickDiscardToolbarButton(library: library)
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
                            withAnimation(sidebarAnimation) { inspector.wrappedValue.toggle() }
                        }
                        .foregroundStyle(.primary)
                        .help("切换照片信息")
                    }
                }
                .sharedBackgroundVisibility(.visible)
            }
            if !library.inBin && !library.comparing && !showsFootprintMap {
                ToolbarItem(placement: .primaryAction) {
                    ExportToolbarButton(library: library)
                }
            }
            if library.browsing && !library.inBin && !library.comparing && !showsFootprintMap {
                ToolbarItem(placement: .primaryAction) {
                    SlideshowToolbarButton(library: library)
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


private struct BinRestoreToolbarButton: View {
    let library: Library
    var body: some View {
        Button("恢复", systemImage: "arrow.uturn.backward") {
            library.restoreSelection()
        }
        .disabled(!library.canDeletePermanently)
        .help("将所选照片恢复到图库")
    }
}

private struct BinDeleteToolbarButton: View {
    let library: Library
    var body: some View {
        Button("移到系统回收站…", systemImage: "trash", role: .destructive) {
            library.requestDeletePermanently()
        }
        .tint(.red)
        .disabled(!library.canDeletePermanently)
        .help("移到 macOS 系统回收站，可在访达废纸篓中恢复")
    }
}

private struct QuickKeepToolbarButton: View {
    let library: Library
    var body: some View {
        Button("保留", systemImage: "checkmark") {
            library.requestDecision(.keep, animate: true)
        }
        .tint(.green)
        .disabled(!library.canDecideQuick)
        .help("保留并查看下一张")
    }
}

private struct QuickDiscardToolbarButton: View {
    let library: Library
    var body: some View {
        Button("移入回收站", systemImage: "trash", role: .destructive) {
            library.requestDecision(.discard, animate: false)
        }
        .tint(.red)
        .disabled(!library.canDecideQuick)
        .help("移入回收站")
    }
}

private struct ExportToolbarButton: View {
    let library: Library
    var body: some View {
        Button("导出", systemImage: "square.and.arrow.up") {
            library.presentExport()
        }
        .disabled(!library.canExport)
        .help("导出所选照片…")
    }
}

private struct SlideshowToolbarButton: View {
    let library: Library
    private var help: String {
        if let reason = library.slideshowUnavailableReason { return reason }
        return "选择起始照片和顺序后，全屏播放当前范围或所选照片…"
    }
    var body: some View {
        Button("播放幻灯片", systemImage: "play.rectangle") {
            library.requestSlideshow()
        }
        .disabled(!library.canStartSlideshow)
        .help(help)
    }
}
