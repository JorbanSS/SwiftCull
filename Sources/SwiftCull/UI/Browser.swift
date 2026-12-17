import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @AppStorage("inspectorWidth") private var inspectorWidth = 354.0
    @AppStorage("folderWidth") private var folderWidth = 272.0
    @ViewState private var compact = false
    @ViewState private var hovering = false
    @ViewState private var searchExpanded = false
    @AppStorage("showQuickFolders") private var showFolders = true
    @AppStorage("recursive") private var recursive = false
    @AppStorage("animateDeletion") private var animate = true
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage("stripHeight") private var stripHeight = 74.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LoadKey: Equatable {
        var cache: ObjectIdentifier
        var url: URL?
        var revision: Int
        var grid: Bool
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
            if library.mode == .dashboard {
                mainContent
            } else {
                mainContent
                    .searchable(text: $library.searchQuery, isPresented: $searchExpanded,
                                placement: .toolbar, prompt: "描述画面、场景、文字或日期")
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
                          revision: library.previewRevision, grid: library.grid, mode: library.mode)) {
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
            Color.clear.alert("彻底删除这张照片？", isPresented: Binding(
                get: { library.deleteCandidate != nil },
                set: { if !$0 { library.deleteCandidate = nil } }
            ), presenting: library.deleteCandidate) { photo in
                Button("彻底删除", role: .destructive) { library.deletePermanently(photo, animate: library.grid && animate && !reduceMotion) }
                Button("取消", role: .cancel) {}
            } message: { photo in
                let subject = photo.files.count > 1 ? "“\(photo.name)”及配对文件" : "“\(photo.name)”"
                Text("\(subject)将从磁盘永久删除，且无法恢复。")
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

    private var emptyResults: some View {
        VStack(spacing: 10) {
            if library.searchActive && (library.searchIndexing || library.visualSearching) {
                ProgressView().controlSize(.small)
                Text(library.visualSearchActive ? "正在查找视觉相似照片…" : "正在分析照片…")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Text(library.visualSearchActive
                 ? "没有找到视觉相似的照片"
                 : (library.searchActive ? "没有找到照片" : "没有符合条件的照片"))
                .font(.headline)
            if library.searchActive && !library.searchIndexing && !library.visualSearching {
                if library.visualSearchActive {
                    Text("本机索引中的 SigLIP 2 向量尚未覆盖全部照片时，可等待后台索引完成后再试。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text(library.semantic.isReady
                         ? "试试「穿红衣服在雨中撑伞的人」或「去年秋天 厦门 海边」这样的描述。"
                         : "试试「去年秋天 厦门 海边」或「五星 日落」这样的描述。")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 10) {
                if library.searchActive {
                    Button("清除搜索") { library.clearSearch() }
                }
                if library.filter.active {
                    Button("清除筛选") { library.filter = PhotoFilter() }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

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
        } else if library.grid && !library.inBin && !library.folders.isEmpty {
            ExportPage(library: library, available: available, config: library.exportOptions)
        } else if !showsWorkspace && library.mode != .quick {
            Welcome(library: library)
        } else if library.grid {
            VStack(spacing: 0) {
                Controls(library: library, gridWidth: available)
                Filmstrip(library: library, grid: true)
                    .overlay { if library.items.isEmpty { emptyResults } }
            }
        } else {
            workspace(available: available)
        }
    }

    private func workspace(available: CGFloat) -> some View {
        let foldersVisible = library.mode == .quick && showFolders
        let leftMax = max(220, min(440, available - 360))
        let leftWidth = max(220, min(leftMax, folderWidth))
        let remaining = available - (foldersVisible ? leftWidth + 1 : 0)
        let showInfo = showsWorkspace && library.showInspector && remaining >= 589
        let maxWidth = max(310, min(480, remaining - 262))
        let width = min(maxWidth, max(310, inspectorWidth))
        let frame = library.selected.flatMap { previewID == $0.id ? preview : library.cache.cached($0.id) }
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
                    if library.comparing {
                        CompareStage(library: library, showOverlay: showOverlay)
                    } else if !showsWorkspace {
                        Welcome(library: library)
                    } else if let photo = library.selected {
                        Group {
                            if library.quick {
                                QuickStage(library: library, photo: photo, preview: frame, showOverlay: showOverlay)
                                    .id(photo.id)
                            } else {
                                stage(photo, frame: frame)
                            }
                        }
                    } else {
                        emptyResults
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
            .animation(sidebarAnimation, value: library.showInspector)
            if showsWorkspace {
                Divider()
                Controls(library: library, grid: false)
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .top) {
                        if library.showFilmstrip {
                            StripHandle().frame(height: 10).offset(y: -5)
                                .transition(.opacity)
                        }
                    }
                Filmstrip(library: library, grid: false, inspectorWidth: showInfo ? width : 0,
                          folderWidth: foldersVisible ? leftWidth : 0)
                    .frame(height: library.showFilmstrip ? stripHeight + 12 : 0, alignment: .bottom)
                    .clipped()
                    .opacity(library.showFilmstrip ? 1 : 0)
                    .allowsHitTesting(library.showFilmstrip)
                    .accessibilityHidden(!library.showFilmstrip)
            }
        }
        .animation(sidebarAnimation, value: library.showFilmstrip)
    }

    private func stage(_ photo: Photo, frame: Preview?) -> some View {
        let group = library.burstGroup(for: photo)
        let toggle: (() -> Void)? = library.burstCollapseApplies && group != nil ? {
            if let group { library.toggleBurst(group.id) }
        } : nil
        let compare: (() -> Void)? = (group?.count ?? 0) > 1 ? {
            library.startBurstComparison(for: photo)
        } : nil
        return Stage(photo: photo, preview: frame, cache: library.cache, active: !library.grid,
                     transform: library.transform(for: photo), showOverlay: showOverlay,
                     burstCount: group?.count ?? 0,
                     burstExpanded: group.map { library.isBurstExpanded($0.id) } ?? false,
                     onToggleBurst: toggle, onCompareBurst: compare)
    }

    private func updatePreview() async {
        guard !library.grid, library.mode != .dashboard else { return }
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
                Text("导出").tag(Library.Mode.grid)
                Text("看板").tag(Library.Mode.dashboard)
            }.pickerStyle(.segmented).labelsHidden().fixedSize().disabled(library.exporting)
        }.sharedBackgroundVisibility(.visible)
        if library.mode == .quick && !compact {
            ToolbarItem(placement: .navigation) {
                Button("文件夹", systemImage: "sidebar.left") {
                    withAnimation(sidebarAnimation) { showFolders.toggle() }
                }
                .help("显示或隐藏文件夹侧栏")
            }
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
                    if let photo = library.selected { library.restore(photo) }
                }.disabled(!library.canMove).help("恢复到原文件夹")
                if library.mode == .quick {
                    Button("彻底删除", systemImage: "trash", role: .destructive) {
                        library.requestDeletePermanently()
                    }.disabled(!library.canDeletePermanently).help("从磁盘永久删除，无法恢复")
                }
            }
        } else if library.quick {
            ToolbarItemGroup(placement: .primaryAction) {
                ActivityStatus(library: library)
                Button("保留", systemImage: "checkmark") {
                    library.requestDecision(.keep, animate: true)
                }.disabled(!library.canMove).help("保留并查看下一张 ␣")
                Button("移入回收站", systemImage: "trash") {
                    library.requestDecision(.discard, animate: animate && !reduceMotion)
                }.disabled(!library.canMove).help("移入回收站 ⌫")
            }
        }
        if !library.grid && showsWorkspace {
            if library.quick || library.inBin { ToolbarSpacer(.fixed, placement: .primaryAction) }
            ToolbarItemGroup(placement: .primaryAction) {
                if !library.quick && !library.inBin { ActivityStatus(library: library) }
                Button("缩略图", systemImage: "rectangle.bottomthird.inset.filled") {
                    withAnimation(sidebarAnimation) { library.showFilmstrip.toggle() }
                }
                .help("切换缩略图 ⌘T")
                Button("照片信息", systemImage: "sidebar.right") {
                    withAnimation(sidebarAnimation) {
                        if compact && library.mode == .quick && showFolders {
                            showFolders = false
                            library.showInspector = true
                        } else {
                            library.showInspector.toggle()
                        }
                    }
                }
                .foregroundStyle(.primary)
                .help("切换照片信息 ⌘I")
            }
        }
        if library.grid && !library.inBin && library.folders.isEmpty {
            ToolbarItemGroup(placement: .primaryAction) { ActivityStatus(library: library) }
        }
        if !library.grid || library.inBin || library.folders.isEmpty {
            ToolbarSpacer(.fixed, placement: .primaryAction)
            ActivityTools(library: library)
        }
    }
}
