import SwiftUI

struct FolderList: View {
    let library: Library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var expanded: Set<URL> = []
    @ViewState private var hoveredCollection: String?
    @ViewState private var showSmartProgress = false
    @AppStorage("folderSortField") private var sortField = FolderSortField.name.rawValue
    @AppStorage("folderSortDescending") private var sortDescending = false
    @AppStorage("sidebarPinnedExpanded") private var pinnedExpanded = true
    @AppStorage("sidebarSmartFolderCommonExpanded") private var smartCommonExpanded = true
    @AppStorage("sidebarSmartFolderCategoryExpanded") private var smartCategoryExpanded = true
    @AppStorage("sidebarSmartFolderQualityExpanded") private var smartQualityExpanded = true
    @AppStorage("sidebarFavoritesExpanded") private var favoritesExpanded = true
    @AppStorage("sidebarDevicesExpanded") private var devicesExpanded = true
    @AppStorage("sidebarFoldersExpanded") private var foldersExpanded = true
    @AppStorage("hiddenSmartFolders") private var hiddenSmartFolders = ""

    private var sortOrder: FolderSortOrder {
        FolderSortOrder(field: FolderSortField(rawValue: sortField) ?? .name, descending: sortDescending)
    }

    private var visibleSmartFolders: [SmartFolderID] {
        let hidden = Set(hiddenSmartFolders.split(separator: ",").map(String.init))
        return library.allSmartFolderIDs.filter { !hidden.contains($0.rawValue) }
    }

    private var pinnedItems: [SidebarPin] {
        library.pinnedSidebar.filter { pin in
            switch pin {
            case .folder:
                return true
            case .collection(let id):
                return library.collections.contains { $0.id == id }
            case .smartFolder(let id):
                return visibleSmartFolders.contains(id)
            case .device:
                return true
            }
        }
    }

    private var expansionMask: Int {
        (pinnedExpanded ? 1 : 0) | (smartCommonExpanded ? 2 : 0) | (smartCategoryExpanded ? 4 : 0)
            | (favoritesExpanded ? 8 : 0) | (devicesExpanded ? 16 : 0) | (foldersExpanded ? 32 : 0)
            | (smartQualityExpanded ? 64 : 0)
    }

    private func isSmartGroupExpanded(_ group: SmartFolderGroup) -> Bool {
        switch group {
        case .common: smartCommonExpanded
        case .category: smartCategoryExpanded
        case .quality: smartQualityExpanded
        }
    }

    private func smartGroupBinding(_ group: SmartFolderGroup) -> Binding<Bool> {
        switch group {
        case .common: $smartCommonExpanded
        case .category: $smartCategoryExpanded
        case .quality: $smartQualityExpanded
        }
    }

    var body: some View {
        List {
            libraryRows
            pinnedSection
            favoritesSection
            smartFolderSections
            deviceSection
            folderSection
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden)
        .contentMargins(.top, 0, for: .scrollContent)
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .smooth(duration: 0.22), value: expansionMask)
        .task(id: library.smartFolderRefreshing) {
            guard library.smartFolderRefreshing else { showSmartProgress = false; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, library.smartFolderRefreshing else { return }
            showSmartProgress = true
        }
        .confirmationDialog("取消备份？", isPresented: Binding(
            get: { library.backup.cancelCandidate != nil },
            set: { if !$0 { library.backup.cancelCandidate = nil } }
        ), titleVisibility: .visible, presenting: library.backup.cancelCandidate) { folder in
            Button("保留云端备份，仅取消") {
                library.backup.cancelBackup(folder: folder, deleteRemote: false)
            }
            Button("删除云端备份并取消", role: .destructive) {
                library.backup.cancelBackup(folder: folder, deleteRemote: true)
            }
            Button("返回", role: .cancel) { library.backup.cancelCandidate = nil }
        } message: { folder in
            let directory = library.backup.backedUpDirectory(for: folder)?.path ?? ""
            Text("取消后不再跟踪「\(folder.lastPathComponent)」的备份，并移除 Finder 标签。删除云端备份会移除备份位置中的全部副本：\(directory)。原片文件夹不会被修改。")
        }
        .task { await library.card.refreshDevices() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            Task { await library.card.refreshDevices() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            Task { await library.card.refreshDevices() }
        }
        .onChange(of: library.workspace.active, initial: true) {
            guard var url = library.workspace.active else { return }
            while url.path != "/" {
                url = url.deletingLastPathComponent()
                expanded.insert(url)
            }
        }
    }

    @ViewBuilder
    private var libraryRows: some View {
        collection("全部照片", icon: "photo.stack", usage: library.storage.total,
                   selected: library.currentSource == .allPhotos && !library.showsFootprintMap) { library.browse(nil) }
        if library.includeICloudPhotos {
            libraryRow("本机照片", icon: "photo.on.rectangle", count: library.localPhotoCount,
                       help: "本机文件夹中的 \(library.localPhotoCount) 张照片",
                       selected: library.currentSource == .localPhotos && !library.showsFootprintMap) {
                library.selectSource(.localPhotos)
            }
            libraryRow("iCloud 照片", icon: "icloud.and.arrow.down", count: library.photoLibraryCount,
                       help: "系统照片图库 · \(library.photoLibraryCount) 张",
                       selected: library.currentSource == .photoLibrary && !library.showsFootprintMap) {
                library.selectSource(.photoLibrary)
            }
        }
        footprintRow
        libraryRow("人物与宠物", icon: "person.2", count: library.people.visibleSubjects.count,
                   help: "查看人物、宠物和合照", selected: library.currentSource.isPeople && !library.showsFootprintMap) {
            library.browsePeople()
        }
        collection("回收站", icon: "trash", usage: library.storage.bin,
                   selected: library.currentSource == .trash && !library.showsFootprintMap,
                   action: library.browseBin)
    }

    private func libraryRow(_ title: String, icon: String, count: Int, help: String,
                            selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                SidebarRowLabel(title, icon: icon)
                Spacer()
                if library.photoLibraryStatus == .loading && library.includeICloudPhotos && title == "iCloud 照片" {
                    ProgressView().controlSize(.small)
                } else {
                    Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }
            }.contentShape(.rect)
        }
        .help(help)
        .onHover { hovering in
            if hovering { hoveredCollection = title }
            else if hoveredCollection == title { hoveredCollection = nil }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(selectionBackground(selected, hovered: hoveredCollection == title))
    }

    @ViewBuilder
    private var pinnedSection: some View {
        SidebarSectionHeader(title: "固定", expanded: $pinnedExpanded)
            .sidebarSectionRow()
        if pinnedExpanded {
            if pinnedItems.isEmpty {
                Text("右键左侧项目可固定到顶部。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                ForEach(pinnedItems) { pin in
                    pinnedRow(pin)
                }
            }
        }
    }

    @ViewBuilder
    private var favoritesSection: some View {
        SidebarSectionHeader(title: "收藏夹", expanded: $favoritesExpanded) {
            SidebarHeaderIconButton(title: "新建收藏夹", systemImage: "plus", help: "新建收藏夹") {
                library.requestNewCollection()
            }
        }
        .sidebarSectionRow()
        if favoritesExpanded {
            if library.collections.isEmpty {
                Text("拖拽缩略图到此处，或选中照片后右键添加到收藏夹。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                ForEach(library.collections) { item in
                    CollectionSidebarRow(library: library, collection: item)
                }
            }
        }
    }

    @ViewBuilder
    private var deviceSection: some View {
        SidebarSectionHeader(title: "设备", expanded: $devicesExpanded)
            .sidebarSectionRow()
        if devicesExpanded {
            Button {
                library.showCard = true
            } label: { SidebarRowLabel("拷卡…", icon: "sdcard") }
            ForEach(library.card.devices) { device in
                deviceRow(device)
            }
        }
    }

    @ViewBuilder
    private func deviceRow(_ device: CardTransfer.Device) -> some View {
        let pin = SidebarPin.Device(device)
        Button {
            if !library.card.copying { library.card.scan(device) }
            library.showCard = true
        } label: {
            SidebarRowLabel(device.name,
                            icon: device.kind == .camera ? "camera" : "externaldrive")
                .lineLimit(1)
        }
        .help(device.kind == .camera ? "USB 相机" : device.volume?.path ?? "")
        .contextMenu {
            if library.isPinned(.device(pin)) {
                Button("取消固定", systemImage: "pin.slash") { library.unpin(.device(pin)) }
            } else {
                Button("固定到顶部", systemImage: "pin") { library.togglePinned(.device(pin)) }
            }
        }
    }

    @ViewBuilder
    private var folderSection: some View {
        SidebarSectionHeader(title: "文件夹", expanded: $foldersExpanded) {
            HStack(spacing: 2) {
                sortMenu
                SidebarHeaderIconButton(title: "重新读取", systemImage: "arrow.clockwise",
                                        help: "重新读取文件夹", action: library.refresh)
                SidebarHeaderIconButton(title: "添加文件夹", systemImage: "folder.badge.plus",
                                        help: "添加文件夹") {
                    Task {
                        while library.moving { try? await Task.sleep(for: .milliseconds(40)) }
                        library.chooseFolder()
                    }
                }
            }
        }
        .sidebarSectionRow()
        if foldersExpanded {
            ForEach(library.storage.children(of: nil, sortedBy: sortOrder), id: \.self) { url in
                FolderBranch(library: library, url: url, expanded: $expanded, sortOrder: sortOrder)
            }
        }
    }

    @ViewBuilder
    private var smartFolderSections: some View {
        ForEach(SmartFolderGroup.allCases) { group in
            let ids = visibleSmartFolders.filter { $0.group == group }
            if !ids.isEmpty {
                SidebarSectionHeader(title: group.title, expanded: smartGroupBinding(group)) {
                    if group == .quality, let progress = library.activity.progress(for: .quality) {
                        ProgressView(value: progress.fraction).controlSize(.small).progressViewStyle(.circular)
                            .help(progress.detail).accessibilityLabel("正在检查照片质量")
                    } else if group == .quality, library.qualityPaused {
                        Button("继续质量检查", systemImage: "play.fill") { library.resumeQualityScan() }
                            .labelStyle(.iconOnly).help("继续质量检查")
                    } else if showSmartProgress && library.smartFolderRefreshing {
                        ProgressView()
                            .controlSize(.small)
                            .help("正在计算智能文件夹")
                            .accessibilityLabel("正在计算智能文件夹")
                    }
                }
                .sidebarSectionRow()
                if isSmartGroupExpanded(group) {
                    ForEach(ids) { id in
                        SmartFolderGroupRow(library: library, id: id)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedRow(_ pin: SidebarPin) -> some View {
        switch pin {
        case .folder(let url):
            PinnedFolderRow(library: library, url: url)
        case .collection(let id):
            if let collection = library.collections.first(where: { $0.id == id }) {
                CollectionSidebarRow(library: library, collection: collection, pinned: true)
            }
        case .smartFolder(let id):
            if visibleSmartFolders.contains(id) {
                smartFolderRow(id, pinned: true)
            }
        case .device(let device):
            PinnedDeviceRow(library: library, pin: device)
        }
    }

    private var footprintRow: some View {
        let selected = library.showsFootprintMap
        let key = "照片地图"
        return Button(action: library.browseFootprintMap) {
            HStack {
                SidebarRowLabel("照片地图", icon: "map")
                Spacer()
                Text(library.footprintLocatedCount.formatted())
                    .monospacedDigit().foregroundStyle(.secondary)
            }.contentShape(.rect)
        }
        .help("在地图上查看已定位的 \(library.footprintLocatedCount) 张照片与轨迹")
        .onHover { hovering in
            if hovering { hoveredCollection = key }
            else if hoveredCollection == key { hoveredCollection = nil }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(selectionBackground(selected, hovered: hoveredCollection == key))
    }

    private var sortMenu: some View {
        Menu {
            ForEach(FolderSortField.allCases) { field in
                Toggle(field.title, isOn: Binding(
                    get: { sortField == field.rawValue },
                    set: { selected in
                        if selected { sortField = field.rawValue }
                    }
                ))
            }
            Divider()
            Toggle("升序", isOn: Binding(
                get: { !sortDescending },
                set: { selected in
                    if selected { sortDescending = false }
                }
            ))
            Toggle("倒序", isOn: Binding(
                get: { sortDescending },
                set: { selected in
                    if selected { sortDescending = true }
                }
            ))
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .tint(Color(nsColor: .secondaryLabelColor))
        .help("按名称或最后修改时间排序文件夹")
        .accessibilityLabel("文件夹排序")
    }

    private func collection(_ title: String, icon: String, usage: StorageIndex.Usage,
                            selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                SidebarRowLabel(title, icon: icon)
                Spacer()
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text(usage.count.formatted()).monospacedDigit().foregroundStyle(.secondary)
                }
            }.contentShape(.rect)
        }.help(usage.summary)
        .onHover { hovering in
            if hovering { hoveredCollection = title }
            else if hoveredCollection == title { hoveredCollection = nil }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(selectionBackground(selected, hovered: hoveredCollection == title))
    }

    private func smartFolderRow(_ id: SmartFolderID, pinned: Bool = false) -> some View {
        let selected = library.currentSource == .smartFolder(id) && !library.showsFootprintMap
        let title = library.smartFolderTitle(id)
        let key = "smart:\(id.rawValue)"
        return Button {
            library.browseSmartFolder(id)
        } label: {
            HStack {
                SidebarRowLabel(title, icon: library.smartFolderIcon(id))
                Spacer()
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text((library.smartFolderCounts[id] ?? 0).formatted())
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }.contentShape(.rect)
        }
        .help("\(title) · \(library.smartFolderCounts[id] ?? 0) 张")
        .onHover { hovering in
            if hovering { hoveredCollection = key }
            else if hoveredCollection == key { hoveredCollection = nil }
        }
        .contextMenu {
            if pinned || library.isPinned(.smartFolder(id)) {
                Button("取消固定", systemImage: "pin.slash") {
                    library.unpin(.smartFolder(id))
                }
            } else {
                Button("固定到顶部", systemImage: "pin") {
                    library.togglePinned(.smartFolder(id))
                }
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(selectionBackground(selected, hovered: hoveredCollection == key))
    }

    private func selectionBackground(_ selected: Bool, hovered: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                  : (hovered ? Color.primary.opacity(0.06) : Color.clear))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
    }
}

private extension View {
    func sidebarSectionRow() -> some View {
        self
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

private struct SidebarSectionHeader<Actions: View>: View {
    let title: String
    @Binding var expanded: Bool
    @ViewBuilder let actions: () -> Actions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(title: String, expanded: Binding<Bool>, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title
        self._expanded = expanded
        self.actions = actions
    }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: toggle) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(expanded ? "已展开" : "已收起")

            actions()

            Button(action: toggle) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                    .rotationEffect(.degrees(expanded ? 90 : 0))
                    .frame(width: 18, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
    }

    private func toggle() {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.22)) {
            expanded.toggle()
        }
    }
}

extension SidebarSectionHeader where Actions == EmptyView {
    init(title: String, expanded: Binding<Bool>) {
        self.init(title: title, expanded: expanded) { EmptyView() }
    }
}

private struct SidebarHeaderIconButton: View {
    let title: String
    let systemImage: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Color(nsColor: .secondaryLabelColor))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(title)
    }
}

private struct SmartFolderGroupRow: View {
    let library: Library
    let id: SmartFolderID
    @ViewState private var hovered = false

    var body: some View {
        let selected = library.currentSource == .smartFolder(id) && !library.showsFootprintMap
        let title = library.smartFolderTitle(id)
        Button {
            library.browseSmartFolder(id)
        } label: {
            HStack {
                SidebarRowLabel(title, icon: library.smartFolderIcon(id))
                Spacer()
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text((library.smartFolderCounts[id] ?? 0).formatted())
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }.contentShape(.rect)
        }
        .help("\(title) · \(library.smartFolderCounts[id] ?? 0) 张")
        .onHover { hovered = $0 }
        .contextMenu {
            if library.isPinned(.smartFolder(id)) {
                Button("取消固定", systemImage: "pin.slash") { library.unpin(.smartFolder(id)) }
            } else {
                Button("固定到顶部", systemImage: "pin") { library.togglePinned(.smartFolder(id)) }
            }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                      : (hovered ? Color.primary.opacity(0.06) : Color.clear))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }
}

private struct CollectionSidebarRow: View {
    let library: Library
    let collection: PhotoCollection
    var pinned = false
    @ViewState private var hovered = false
    @ViewState private var dropTargeted = false
    @ViewState private var showIconPicker = false

    var body: some View {
        let selected = library.currentSource == .collection(collection.id) && !library.showsFootprintMap
        Button {
            library.browseCollection(collection.id)
        } label: {
            HStack {
                SidebarRowLabel(collection.name, icon: collection.icon)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(library.collectionCount(collection.id).formatted())
                    .monospacedDigit().foregroundStyle(.secondary)
            }.contentShape(.rect)
        }
        .help("\(collection.name) · \(library.collectionCount(collection.id)) 张")
        .onHover { hovered = $0 }
        .contextMenu {
            if pinned {
                Button("取消固定", systemImage: "pin.slash") {
                    library.unpin(.collection(collection.id))
                }
            } else {
                Button("更换图标…", systemImage: "square.grid.2x2") {
                    showIconPicker = true
                }
                Button("重命名…", systemImage: "pencil") {
                    library.requestRenameCollection(collection.id)
                }
                Button("删除收藏夹（不删除照片）…", systemImage: "trash", role: .destructive) {
                    library.requestDeleteCollection(collection.id)
                }
                Divider()
                if library.isPinned(.collection(collection.id)) {
                    Button("取消固定", systemImage: "pin.slash") {
                        library.unpin(.collection(collection.id))
                    }
                } else {
                    Button("固定到顶部", systemImage: "pin") {
                        library.togglePinned(.collection(collection.id))
                    }
                }
            }
        }
        .sheet(isPresented: $showIconPicker) {
            AppIconPicker(title: "选择收藏夹图标",
                          subtitle: collection.name,
                          initialIcon: collection.icon,
                          defaultIcon: PhotoCollection.defaultIcon) { value in
                library.setCollectionIcon(collection.id, symbol: value)
            }
        }
        .dropDestination(for: PhotoDragPayload.self) { payloads, _ in
            let paths = payloads.flatMap(\.paths)
            guard !paths.isEmpty else { return false }
            library.addPaths(paths, toCollection: collection.id)
            return true
        } isTargeted: { targeted in
            dropTargeted = targeted
        }
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(dropTargeted ? Color.accentColor.opacity(0.22)
                      : (selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                         : (hovered ? Color.primary.opacity(0.06) : Color.clear)))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }
}

private struct SidebarRowLabel: View {
    let title: String
    let icon: String

    init(_ title: String, icon: String) {
        self.title = title
        self.icon = icon
    }

    var body: some View {
        HStack(spacing: 6) {
            AppIconView(icon: icon, size: 16)
            Text(title)
        }
    }
}

private struct PinnedFolderRow: View {
    let library: Library
    let url: URL
    @ViewState private var hovered = false

    var body: some View {
        let selected = library.currentSource == .folder(url) && !library.showsFootprintMap
        let offline = library.unavailable.contains(url)
        let imported = library.folders.first { $0.id == url }
        let usage = library.storage.folders[url] ?? .init()
        Button {
            let folder = imported ?? Workspace.Folder(url: url, recursive: true)
            library.browse(folder)
        } label: {
            HStack {
                SidebarRowLabel(url.lastPathComponent, icon: offline ? "exclamationmark.triangle" : "folder")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                FolderBackupBadge(library: library, url: url)
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text(offline ? "不可用" : usage.count.formatted())
                        .foregroundStyle(.secondary).monospacedDigit()
                }
            }.contentShape(.rect)
        }
        .help("\(url.path)\n\(usage.summary)\n\(library.backup.statusText(for: url))")
        .onHover { hovered = $0 }
        .contextMenu {
            Button("取消固定", systemImage: "pin.slash") { library.unpin(.folder(url)) }
            FolderBackupMenuItems(library: library, url: url)
        }
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                      : (hovered ? Color.primary.opacity(0.06) : Color.clear))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }
}

private struct PinnedDeviceRow: View {
    let library: Library
    let pin: SidebarPin.Device
    @ViewState private var hovered = false

    private var device: CardTransfer.Device? {
        library.card.devices.first { $0.id == pin.id }
    }

    var body: some View {
        let connected = device != nil
        Button {
            guard let device else { return }
            if !library.card.copying { library.card.scan(device) }
            library.showCard = true
        } label: {
            SidebarRowLabel(pin.name, icon: pin.isCamera ? "camera" : "externaldrive")
                .lineLimit(1)
                .opacity(connected ? 1 : 0.45)
        }
        .help(connected ? (pin.isCamera ? "USB 相机" : device?.volume?.path ?? "") : "设备未连接")
        .onHover { hovered = $0 }
        .contextMenu {
            Button("取消固定", systemImage: "pin.slash") { library.unpin(.device(pin)) }
        }
        .listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(hovered ? Color.primary.opacity(0.06) : Color.clear)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }
}

private struct FolderBranch: View {
    let library: Library
    let url: URL
    @Binding var expanded: Set<URL>
    let sortOrder: FolderSortOrder
    @ViewState private var hovered = false

    var body: some View {
        let children = library.storage.children(of: url, sortedBy: sortOrder)
        let selected = library.currentSource == .folder(url) && !library.showsFootprintMap
        Group {
            if children.isEmpty { row } else {
                DisclosureGroup(isExpanded: Binding(get: { expanded.contains(url) }, set: { open in
                    if open { expanded.insert(url) } else { expanded.remove(url) }
                })) {
                    ForEach(children, id: \.self) { child in
                        FolderBranch(library: library, url: child, expanded: $expanded, sortOrder: sortOrder)
                    }
                } label: { row }
            }
        }.listRowSeparator(.hidden)
        .listRowBackground(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(selected ? Color(nsColor: .unemphasizedSelectedContentBackgroundColor)
                      : (hovered ? Color.primary.opacity(0.06) : Color.clear))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }

    private var row: some View {
        let selected = library.currentSource == .folder(url) && !library.showsFootprintMap
        let offline = library.unavailable.contains(url)
        let imported = library.folders.first { $0.id == url }
        let folder = imported ?? Workspace.Folder(url: url, recursive: true)
        let usage = library.storage.folders[url] ?? .init()
        return Button { library.browse(folder) } label: {
            HStack {
                SidebarRowLabel(url.lastPathComponent, icon: offline ? "exclamationmark.triangle" : "folder")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                FolderBackupBadge(library: library, url: url)
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text(offline ? "不可用" : usage.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                }
            }.contentShape(.rect)
        }.help("\(url.path)\n\(usage.summary)\n\(library.backup.statusText(for: url))")
        .onHover { hovered = $0 }
        .listRowSeparator(.hidden)
        .contextMenu {
            if let imported {
                if imported.lightroomFiles != nil {
                    Button("停止跟随 Lightroom，显示全部本地照片") { library.open(url, recursive: false) }
                        .disabled(!library.canImport)
                } else if !imported.recursive, library.lightroomMembers[PhotoPath.canonical(url)] != nil {
                    Button("跟随 Lightroom，隐藏其中移除的照片") { library.followLightroom(url) }
                        .disabled(!library.canImport)
                }
                Button(imported.recursive ? "仅显示本层" : "包括子文件夹") {
                    library.open(url, recursive: !imported.recursive)
                }
                if library.hasLightroomRemoved(under: url) {
                    Button("重新加入 Lightroom") { library.retryLightroom(url) }
                        .disabled(!library.canImport)
                }
            }
            Button("在访达中打开", systemImage: "folder") {
                NSWorkspace.shared.open(url)
            }
            FolderBackupMenuItems(library: library, url: url)
            Divider()
            if library.isPinned(.folder(url)) {
                Button("取消固定", systemImage: "pin.slash") { library.unpin(.folder(url)) }
            } else {
                Button("固定到顶部", systemImage: "pin") { library.togglePinned(.folder(url)) }
            }
            Divider()
            Button("从列表移除（保留原件）", systemImage: "minus.circle") { library.remove(folder) }
                .disabled(!library.canImport)
        }
    }
}

private struct FolderBackupBadge: View {
    let library: Library
    let url: URL

    var body: some View {
        if let status = library.backup.status(for: url) {
            switch status {
            case .running:
                ProgressView()
                    .controlSize(.small)
                    .help(library.backup.statusText(for: url))
                    .accessibilityLabel("正在备份到 iCloud")
            case .notBackedUp:
                EmptyView()
            default:
                if let symbol = library.backup.symbol(for: url) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(statusColor(status))
                        .help(library.backup.statusText(for: url))
                        .accessibilityLabel("备份状态")
                        .accessibilityValue(library.backup.statusText(for: url))
                }
            }
        }
    }

    private func statusColor(_ status: FolderBackupStatus) -> Color {
        switch status {
        case .synced: .secondary
        case .failed: .red
        default: .orange
        }
    }
}

private struct FolderBackupMenuItems: View {
    let library: Library
    let url: URL

    var body: some View {
        let backup = library.backup
        if let status = backup.status(for: url), case .running = status {
            Divider()
            Button("停止备份", systemImage: "stop.circle") { backup.cancel(folder: url) }
        } else {
            Divider()
            Button(backup.destination == nil ? "备份到 iCloud…" : "备份到 iCloud",
                   systemImage: "icloud.and.arrow.up") {
                library.requestBackup(url)
            }
        }
        if let directory = backup.backedUpDirectory(for: url),
           FileManager.default.fileExists(atPath: directory.path) {
            Button("在访达中显示备份", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([directory])
            }
        }
        if backup.hasBackupRecord(for: url) {
            Button("取消备份…", systemImage: "xmark.icloud") {
                backup.requestCancelBackup(folder: url)
            }
        }
    }
}
