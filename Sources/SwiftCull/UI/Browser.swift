import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0
    @AppStorage("folderWidth") private var folderWidth = 272.0
    @ViewState private var compact = false
    @ViewState private var hovering = false
    @AppStorage("showQuickFolders") private var showFolders = true
    @AppStorage("recursive") private var recursive = false

    private struct LoadKey: Equatable {
        var cache: ObjectIdentifier
        var url: URL?
        var revision: Int
        var single: Bool
        var mode: Library.Mode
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
            if library.mode == .dashboard {
                mainContent
            } else {
                mainContent
                    .searchable(text: $library.searchQuery, placement: .toolbar,
                                prompt: "描述画面、场景、文字或日期")
            }
        }
        .frame(minWidth: 680, minHeight: 490)
        .onGeometryChange(for: Bool.self) { [folderWidth] in $0.size.width < folderWidth + 590 } action: { compact = $0 }
        .navigationTitle(library.title)
        .overlay {
            if hovering { RoundedRectangle(cornerRadius: 18).stroke(Color.accentColor, lineWidth: 3).padding(10) }
        }
        .dropDestination(for: URL.self, isEnabled: library.canImport) { urls, _ in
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
        library.mode != .dashboard && (library.selected != nil || library.filter.active
            || library.searchActive || library.comparing)
    }

    private var frame: Preview? {
        library.selected.flatMap { previewID == $0.id ? preview : library.cache.cached($0.id) }
    }

    private var exportPage: Bool { library.mode == .export && !library.inBin && !library.folders.isEmpty }
    private var showsLayoutPicker: Bool { library.mode != .dashboard && !library.quick }
    private var showsPhotoEditing: Bool { library.mode != .dashboard && !library.inBin && !library.comparing }

    private var subtitle: String {
        if !library.pending.isEmpty { return "正在写入 \(library.pending.count) 组星级…" }
        guard library.selected != nil else {
            return library.filter.active || library.searchActive ? "0 张" : ""
        }
        return "\(library.index + 1) / \(library.items.count)"
    }

    @ViewBuilder
    private func page(available: CGFloat) -> some View {
        if library.mode == .dashboard {
            AnalyticsDashboard(library: library)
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
        let showInfo = showsWorkspace && !library.grid && library.showInspector && remaining >= 589
        let maxWidth = max(310, min(480, remaining - 262))
        let width = min(maxWidth, max(310, inspectorWidth))
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                if foldersVisible {
                    FolderList(library: library).frame(width: leftWidth)
                    Divider().overlay {
                        ResizeEdge(value: $folderWidth, range: 220...leftMax, initial: 272, leading: true).frame(width: 10)
                    }.zIndex(1)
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
                if showInfo {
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
            }
            .clipped()
            if showsWorkspace {
                Divider()
                Controls(library: library, grid: library.grid, gridWidth: remaining)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) {
                        if !library.grid && library.showFilmstrip { StripHandle().frame(height: 10).offset(y: -5) }
                    }
            }
            if showsWorkspace && !library.grid && library.showFilmstrip {
                Filmstrip(library: library, grid: false, inspectorWidth: showInfo ? width : 0, folderWidth: foldersVisible ? leftWidth : 0)
            }
        }
    }

    private func updatePreview() async {
        guard !library.grid, !library.comparing, library.mode != .dashboard else { preview = nil; previewID = nil; return }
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
        if library.visualSearchActive {
            ToolbarItem(placement: .principal) {
                VisualSearchToolbar(library: library)
            }.sharedBackgroundVisibility(.visible)
        }
        ToolbarItem(placement: .navigation) {
            Picker("视图", selection: $library.mode) {
                Text("快筛").tag(Library.Mode.quick)
                Text("预览").tag(Library.Mode.preview)
                Text("导出").tag(Library.Mode.export)
                Text("看板").tag(Library.Mode.dashboard)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(library.exporting)
        }.sharedBackgroundVisibility(.visible)
        if showsLayoutPicker {
            ToolbarItem(placement: .navigation) {
                PhotoLayoutPicker(library: library)
            }.sharedBackgroundVisibility(.visible)
        }
        if showsPhotoEditing {
            PhotoEditingToolbar(library: library)
        }
        if library.mode == .dashboard {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(library: library)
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
        if library.inBin && library.mode != .dashboard {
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
            if library.quick || library.inBin { ToolbarSpacer(.fixed, placement: .primaryAction) }
            ToolbarItemGroup(placement: .primaryAction) {
                if !library.quick && !library.inBin { ActivityStatus(library: library) }
                if !library.grid {
                    Button("缩略图", systemImage: "rectangle.split.3x1") { library.showFilmstrip.toggle() }
                        .help("切换缩略图")
                    Button("照片信息", systemImage: "sidebar.right") {
                        if compact && library.mode == .quick && showFolders {
                            showFolders = false
                            library.showInspector = true
                        } else { library.showInspector.toggle() }
                    }
                    .help("切换照片信息")
                }
            }
        }
        if library.mode == .export && !library.inBin && library.folders.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) { ActivityStatus(library: library) }
        }
        if !exportPage {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ActivityTools(library: library)
        }
    }
}
