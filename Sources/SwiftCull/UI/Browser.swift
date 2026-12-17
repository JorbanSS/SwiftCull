import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @ViewState private var studio = CreationStudio()
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0
    @AppStorage("folderWidth") private var folderWidth = 272.0
    @Binding var compact: Bool
    @Binding var inspector: Bool
    @ViewState private var hovering = false
    @ViewState private var searchExpanded = false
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

    private var mainContent: some View {
        GeometryReader { bounds in
            page(available: bounds.size.width)
                .frame(width: bounds.size.width, height: bounds.size.height)
                .clipped()
        }
    }

    var body: some View {
        Group {
            if library.mode == .dashboard || library.comparing || library.mode == .creation {
                mainContent
            } else {
                mainContent
                    .searchable(text: $library.searchQuery, isPresented: $searchExpanded,
                                placement: .toolbar, prompt: "搜索照片、地点或日期")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if library.visualSearchActive && library.mode != .dashboard && library.mode != .creation {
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
            let folders = urls.filter {
                $0.isFileURL && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            }
            if folders.isEmpty { library.issue = "请拖入照片文件夹。" }
            else { library.open(folders, recursive: recursive) }
        }
        .onDropSessionUpdated { session in
            hovering = session.phase == .entering || session.phase == .active
        }
        .navigationSubtitle(compact ? "" : subtitle)
        .toolbar { tools }
        .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .task {
            await library.card.refreshDevices()
        }
        .task(id: LoadKey(cache: ObjectIdentifier(library.cache), url: library.selected?.id,
                          revision: library.previewRevision, single: !library.grid && !library.comparing, mode: library.mode)) {
            await updatePreview()
        }
        .onChange(of: ObjectIdentifier(library.cache)) { preview = nil; previewID = nil }
        .onChange(of: library.searchQuery) { _, value in
            if !value.isEmpty { searchExpanded = true }
        }
        .onChange(of: library.searchActive) { _, active in
            if !active && library.searchQuery.isEmpty { searchExpanded = false }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { library.issue != nil }, set: { if !$0 { library.issue = nil } })
        ) { Button("好") { library.issue = nil } } message: { Text(library.issue ?? "") }
        .background {
            Color.clear.alert("彻底删除选中的 \(library.deleteCandidates.count) 张照片？", isPresented: Binding(
                get: { !library.deleteCandidates.isEmpty },
                set: { if !$0 { library.deleteCandidates = [] } }
            ), presenting: library.deleteCandidates) { photos in
                Button("彻底删除", role: .destructive) { library.deletePermanently(photos) }
                Button("取消", role: .cancel) {}
            } message: { photos in
                if photos.count == 1, let photo = photos.first {
                    Text("“\(photo.name)”及其配对文件将从磁盘永久删除，且无法恢复。")
                } else {
                    Text("所选照片、配对文件和关联的 XMP 文件将从磁盘永久删除，且无法恢复。")
                }
            }
        }
        .sheet(isPresented: $library.showCard) { CardPanel(card: library.card, cache: library.cache) }
        .sheet(item: $library.addressRequest) { request in
            AddressSheet(library: library, targets: request.photos)
        }
    }

    private var showsWorkspace: Bool {
        library.mode != .creation && library.mode != .dashboard && (library.selected != nil || library.filter.active
            || library.searchActive || library.comparing)
    }

    private var frame: Preview? {
        library.selected.flatMap { previewID == $0.id ? preview : library.cache.cached($0.id) }
    }

    private var exportPage: Bool { library.mode == .export && !library.inBin && !library.folders.isEmpty }
    private var showsLayoutPicker: Bool { library.mode != .dashboard && library.mode != .creation && !library.quick }
    private var showsPhotoEditing: Bool { library.mode != .dashboard && library.mode != .creation && !library.inBin && !library.comparing }

    private var showsPhotoMap: Bool {
        library.mode == .dashboard && library.showPhotoMap && library.analyticsSnapshot != nil
    }

    private var navigationTitle: String {
        if showsPhotoMap { return "拍摄足迹" }
        if library.mode == .creation {
            return studio.editing ? studio.project.kind.rawValue : "创作"
        }
        return library.title
    }

    private var subtitle: String {
        if showsPhotoMap, let snapshot = library.analyticsSnapshot {
            return "\(snapshot.geoPoints.count) 个地点 · \(snapshot.locatedCount) 张照片"
        }
        if library.mode == .creation {
            return studio.editing && !studio.project.photos.isEmpty ? "\(studio.project.photos.count) 张" : ""
        }
        if !library.pending.isEmpty { return "正在写入 \(library.pending.count) 组星级…" }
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
            if showsPhotoMap, let snapshot = library.analyticsSnapshot {
                PhotoMapPage(library: library, snapshot: snapshot)
            } else {
                AnalyticsDashboard(library: library)
            }
        } else if exportPage {
            ExportPage(library: library, available: available, config: library.exportOptions, frame: frame)
        } else if !showsWorkspace && library.mode != .quick && !library.inBin {
            Welcome(library: library)
        } else {
            workspace(available: available)
        }
    }

    private func workspace(available: CGFloat) -> some View {
        let foldersVisible = library.mode == .quick && showFolders
        let leftMax = max(220, min(440, available - 360))
        let leftWidth = max(220, min(leftMax, folderWidth))
        let remaining = available - (foldersVisible ? leftWidth + 1 : 0)
        let showInfo = showsWorkspace && !library.grid && !library.comparing && inspector && remaining >= 589
        let maxWidth = max(310, min(480, remaining - 262))
        let width = min(maxWidth, max(310, inspectorWidth))
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if library.mode == .quick {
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
                    if !showsWorkspace && !library.inBin {
                        Welcome(library: library)
                    } else if library.inBin && library.discarded.isEmpty {
                        ContentUnavailableView("回收站为空", systemImage: "trash")
                    } else {
                        PhotoCanvas(library: library, frame: frame)
                    }
                }
                .frame(minWidth: 260, maxWidth: .infinity, maxHeight: .infinity)
                .layoutPriority(1)
                if showsWorkspace {
                    HStack(spacing: 0) {
                        Divider().overlay {
                            ResizeEdge(value: $inspectorWidth, range: 310...maxWidth, initial: 354).frame(width: 10)
                        }.zIndex(1)
                        ZStack {
                            if let photo = library.selected {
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
            if showsWorkspace && !library.comparing {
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

    private func updatePreview() async {
        guard !library.grid, !library.comparing, library.mode != .dashboard, library.mode != .creation else { preview = nil; previewID = nil; return }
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
            Picker("视图", selection: $library.mode) {
                Text("快筛").tag(Library.Mode.quick)
                Text("预览").tag(Library.Mode.preview)
                Text("导出").tag(Library.Mode.export)
                Text("创作").tag(Library.Mode.creation)
                Text("看板").tag(Library.Mode.dashboard)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(library.exporting)
            if showsLayoutPicker {
                PhotoLayoutPicker(library: library)
            }
            if library.mode == .quick {
                Button("文件夹", systemImage: "sidebar.left") {
                    withAnimation(sidebarAnimation) { showFolders.toggle() }
                }
                .help("显示或隐藏文件夹侧栏")
            }
        }
        if showsPhotoEditing {
            PhotoEditingToolbar(library: library)
        }
        if showsPhotoMap {
            ToolbarItem(placement: .navigation) {
                Button("返回看板", systemImage: "chevron.left") {
                    library.showPhotoMap = false
                }
                .labelStyle(.iconOnly)
                .help("返回看板")
            }
        }
        if library.comparing {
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
        }
        if library.mode == .dashboard {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(library: library)
                if !showsPhotoMap {
                    Button {
                        library.showReport = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "doc.richtext")
                            Text("导出报告长图")
                        }
                        .fixedSize()
                    }
                    .disabled(library.analyticsSnapshot == nil)
                    .help("导出摄影复盘长图（PNG / 隔空投送）")
                }
            }
        }
        if library.mode == .creation {
            CreationTools(studio: studio, library: library, compact: compact)
        } else if library.inBin && library.mode != .dashboard {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(library: library)
                Button("恢复", systemImage: "arrow.uturn.backward") {
                    library.restoreSelection()
                }.disabled(!library.canDeletePermanently).help("将所选照片恢复到原文件夹")
                Button("彻底删除…", systemImage: "trash", role: .destructive) {
                    library.requestDeletePermanently()
                }.disabled(!library.canDeletePermanently).help("从磁盘永久删除，无法恢复")
            }
        } else if library.quick {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(library: library)
                Button("保留", systemImage: "checkmark") {
                    library.requestDecision(.keep, animate: true)
                }.disabled(!library.canMove).help("保留并查看下一张")
                Button("移入回收站", systemImage: "trash") {
                    library.requestDecision(.discard, animate: false)
                }.disabled(!library.canMove).help("移入回收站")
            }
        }
        if !exportPage && showsWorkspace {
            ToolbarItemGroup(placement: .primaryAction) {
                if !library.quick && !library.inBin { ActivityStatus(library: library) }
                if !library.grid {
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
            }
        }
        if library.mode == .export && !library.inBin && library.folders.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) { ActivityStatus(library: library) }
        }
        if !exportPage && library.mode != .creation {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityMoreMenu(library: library)
            }
        }
    }
}
