import SwiftUI

struct Browser: View {
    @Bindable var library: Library
    @ViewState private var preview: Preview?
    @ViewState private var previewID: URL?
    @ViewState private var hovering = false
    @ViewState private var showFolders = false
    @AppStorage("recursive") private var recursive = false
    @AppStorage("animateDeletion") private var animate = true
    @AppStorage("showOverlay") private var showOverlay = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct LoadKey: Equatable {
        var cache: ObjectIdentifier
        var url: URL?
        var revision: Int
    }

    var body: some View {
        Group {
            if library.importing {
                ProgressView("正在读取文件夹…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let photo = library.selected {
                workspace(photo)
            } else {
                Welcome(library: library)
            }
        }
        .frame(minWidth: 680, minHeight: 490)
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
        .navigationSubtitle(subtitle)
        .toolbar { tools }
        .task(id: LoadKey(cache: ObjectIdentifier(library.cache), url: library.selected?.id,
                          revision: library.previewRevision)) {
            await updatePreview()
        }
        .onChange(of: ObjectIdentifier(library.cache)) { preview = nil; previewID = nil }
        .alert("操作未完成", isPresented: Binding(
            get: { library.issue != nil }, set: { if !$0 { library.issue = nil } })
        ) { Button("好") { library.issue = nil } } message: { Text(library.issue ?? "") }
        .background {
            Color.clear.alert("彻底删除这张照片？", isPresented: Binding(
                get: { library.deleteCandidate != nil },
                set: { if !$0 { library.deleteCandidate = nil } }
            ), presenting: library.deleteCandidate) { photo in
                Button("彻底删除", role: .destructive) { library.deletePermanently(photo) }
                Button("取消", role: .cancel) {}
            } message: { photo in
                let subject = photo.files.count > 1 ? "“\(photo.name)”及配对文件" : "“\(photo.name)”"
                Text("\(subject)将从磁盘永久删除，且无法恢复。")
            }
        }
        .sheet(isPresented: $library.showExport) { ExportSheet(library: library) }
        .sheet(item: $library.addressRequest) { request in
            AddressSheet(library: library, targets: request.photos)
        }
    }

    private var subtitle: String {
        if !library.pending.isEmpty { return "正在写入 \(library.pending.count) 组星级…" }
        guard library.selected != nil else { return "" }
        return "\(library.index + 1) / \(library.items.count)"
    }

    private func workspace(_ photo: Photo) -> some View {
        let frame = previewID == photo.id ? preview : library.cache.cached(photo.id)
        return VStack(spacing: 0) {
            Stage(photo: photo, preview: frame, cache: library.cache,
                  deletion: library.deletion, showOverlay: showOverlay)
                .contextMenu {
                    Button("在访达中显示", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting(photo.files)
                    }
                }
            if library.showFilmstrip { StripHandle() } else { Divider() }
            Controls(library: library, photo: photo)
            if library.showFilmstrip {
                Filmstrip(library: library)
            }
        }
        .background(PhotoWheel(library: library))
        .inspector(isPresented: $library.showInspector) {
            Inspector(library: library, photo: photo, preview: frame)
                .inspectorColumnWidth(min: 310, ideal: 354, max: 480)
        }
    }

    private func updatePreview() async {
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
        ToolbarItem(placement: .navigation) {
            Button("导入文件夹", systemImage: "folder.badge.plus", action: library.chooseFolder)
                .help("导入文件夹 ⌘O").disabled(!library.canImport)
        }
        if !library.folders.isEmpty {
            ToolbarItem(placement: .navigation) {
                Button("文件夹", systemImage: library.currentOffline ? "folder.badge.questionmark" : "folder") {
                    showFolders.toggle()
                }
                .help("查看和切换已导入的文件夹")
                .popover(isPresented: $showFolders) { FolderList(library: library) }
            }
            ToolbarItemGroup {
                Button(library.inBin ? "返回照片" : "回收站（\(library.discarded.count)）",
                       systemImage: library.inBin ? "photo.stack" : "arrow.uturn.backward.circle",
                       action: library.toggleBin)
                    .labelStyle(.titleAndIcon)
                    .disabled(library.moving)
                    .help(library.inBin ? "返回照片 ⌘B" : "查看回收站 ⌘B")
            }
            if library.selected != nil {
                ToolbarSpacer(.fixed)
                ToolbarItemGroup {
                    if library.inBin {
                        Button("恢复", systemImage: "arrow.uturn.backward") {
                            if let photo = library.selected { library.restore(photo) }
                        }.disabled(!library.canMove).help("恢复到原文件夹")
                        Button("彻底删除", systemImage: "trash", role: .destructive) {
                            library.requestDeletePermanently()
                        }.disabled(!library.canDeletePermanently).help("从磁盘永久删除，无法恢复")
                    } else {
                        Button("批量导出", systemImage: "square.and.arrow.up") { library.showExport = true }
                            .disabled(!library.canExport).help("批量导出 ⌘E")
                        Button("移入回收站", systemImage: "trash") {
                            library.discard(animate: animate && !reduceMotion)
                        }.disabled(!library.canMove).help("移入回收站 ⌫")
                    }
                }
                ToolbarSpacer(.fixed)
                ToolbarItemGroup {
                    Button("缩略图", systemImage: "rectangle.split.3x1") { library.showFilmstrip.toggle() }
                        .help("切换缩略图 ⌘T")
                    Button("照片信息", systemImage: "sidebar.right") { library.showInspector.toggle() }
                        .help("切换照片信息 ⌘I")
                }
            }
        }
        ToolbarItem {
            Menu("更多", systemImage: "ellipsis.circle") {
                Toggle("显示叠加信息", isOn: $showOverlay)
                Toggle("删除动效", isOn: $animate)
                Button("在访达中显示", systemImage: "folder", action: library.reveal)
                    .disabled(library.selected == nil)
                Divider()
                SettingsLink { Text("设置…") }
            }.help("更多选项")
        }
    }
}
