import SwiftUI

struct FolderList: View {
    let library: Library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var expanded: Set<URL> = []
    @ViewState private var hoveredCollection: String?
    @ViewState private var hoveredSmartHeader = false
    @ViewState private var showSmartProgress = false
    @AppStorage("folderSortField") private var sortField = FolderSortField.name.rawValue
    @AppStorage("folderSortDescending") private var sortDescending = false
    @AppStorage("sidebarSmartFoldersExpanded") private var smartExpanded = true
    @AppStorage("hiddenSmartFolders") private var hiddenSmartFolders = ""

    private var sortOrder: FolderSortOrder {
        FolderSortOrder(field: FolderSortField(rawValue: sortField) ?? .name, descending: sortDescending)
    }

    private var visibleSmartFolders: [SmartFolderID] {
        let hidden = Set(hiddenSmartFolders.split(separator: ",").map(String.init))
        return library.allSmartFolderIDs.filter { !hidden.contains($0.rawValue) }
    }

    var body: some View {
        List {
            Section("图库") {
                collection("全部照片", icon: "photo.stack", usage: library.storage.total,
                           selected: library.currentSource == .allPhotos) { library.browse(nil) }
                collection("回收站", icon: "trash", usage: library.storage.bin,
                           selected: library.currentSource == .trash,
                           action: library.browseBin)
            }
            if !visibleSmartFolders.isEmpty {
                Section {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                            smartExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 3.5) {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .rotationEffect(.degrees(smartExpanded ? 90 : 0))
                                .accessibilityHidden(true)
                            SidebarRowLabel("智能文件夹", icon: "folder.badge.gearshape")
                            Spacer(minLength: 0)
                            if showSmartProgress && library.smartFolderRefreshing {
                                ProgressView()
                                    .controlSize(.small)
                                    .help("正在计算智能文件夹")
                                    .accessibilityLabel("正在计算智能文件夹")
                            }
                        }
                        .padding(.leading, -10.5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredSmartHeader = $0 }
                    .listRowSeparator(.hidden)
                    .listRowBackground(selectionBackground(false, hovered: hoveredSmartHeader))
                    .accessibilityLabel("智能文件夹")
                    .accessibilityValue(smartExpanded ? "已展开" : "已收起")
                    if smartExpanded {
                        ForEach(SmartFolderGroup.allCases) { group in
                            let ids = visibleSmartFolders.filter { $0.group == group }
                            if !ids.isEmpty {
                                Text(group.title)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .padding(.leading, 4)
                                    .listRowSeparator(.hidden)
                                    .listRowBackground(Color.clear)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(ids) { id in
                                    smartFolderRow(id)
                                }
                            }
                        }
                    }
                }
            }
            Section {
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
            } header: {
                HStack(spacing: 8) {
                    Text("收藏夹")
                    Spacer()
                    Button("新建收藏夹", systemImage: "plus") {
                        library.requestNewCollection()
                    }
                    .help("新建收藏夹")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .font(.system(size: 13, weight: .medium))
                .padding(.trailing, 12)
                .padding(.vertical, 4)
            }
            Section {
                Button {
                    library.showCard = true
                } label: { SidebarRowLabel("拷卡…", icon: "sdcard") }
                ForEach(library.card.devices) { device in
                    Button {
                        if !library.card.copying { library.card.scan(device) }
                        library.showCard = true
                    } label: {
                        SidebarRowLabel(device.name,
                                        icon: device.kind == .camera ? "camera" : "externaldrive")
                            .lineLimit(1)
                    }.help(device.kind == .camera ? "USB 相机" : device.volume?.path ?? "")
                }
            } header: { Text("设备") }
            Section {
                ForEach(library.storage.children(of: nil, sortedBy: sortOrder), id: \.self) { url in
                    FolderBranch(library: library, url: url, expanded: $expanded, sortOrder: sortOrder)
                }
            } header: {
                HStack(spacing: 8) {
                    Text("文件夹")
                    Spacer()
                    sortMenu
                    Button("重新读取", systemImage: "arrow.clockwise", action: library.refresh)
                        .help("重新读取文件夹")
                    Button("添加文件夹", systemImage: "folder.badge.plus") {
                        Task {
                            while library.moving { try? await Task.sleep(for: .milliseconds(40)) }
                            library.chooseFolder()
                        }
                    }.help("添加文件夹")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .font(.system(size: 13, weight: .medium))
                .padding(.trailing, 12)
                .padding(.vertical, 4)
            }
        }
        .listStyle(.sidebar).scrollContentBackground(.hidden)
        .buttonStyle(.plain)
        .task(id: library.smartFolderRefreshing) {
            guard library.smartFolderRefreshing else { showSmartProgress = false; return }
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, library.smartFolderRefreshing else { return }
            showSmartProgress = true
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

    private var sortMenu: some View {
        Menu {
            ForEach(FolderSortField.allCases) { field in
                Button {
                    sortField = field.rawValue
                } label: {
                    if sortField == field.rawValue {
                        Label(field.title, systemImage: "checkmark")
                    } else {
                        Text(field.title)
                    }
                }
            }
            Divider()
            Button {
                sortDescending = false
            } label: {
                if !sortDescending {
                    Label("升序", systemImage: "checkmark")
                } else {
                    Text("升序")
                }
            }
            Button {
                sortDescending = true
            } label: {
                if sortDescending {
                    Label("倒序", systemImage: "checkmark")
                } else {
                    Text("倒序")
                }
            }
        } label: {
            Label("文件夹排序", systemImage: "arrow.up.arrow.down")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("按名称或最后修改时间排序文件夹")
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

    private func smartFolderRow(_ id: SmartFolderID) -> some View {
        let selected = library.currentSource == .smartFolder(id)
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

private struct CollectionSidebarRow: View {
    let library: Library
    let collection: PhotoCollection
    @ViewState private var hovered = false
    @ViewState private var dropTargeted = false
    @ViewState private var showIconPicker = false

    var body: some View {
        let selected = library.currentSource == .collection(collection.id)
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
            Button("更换图标…", systemImage: "square.grid.2x2") {
                showIconPicker = true
            }
            Button("重命名…", systemImage: "pencil") {
                library.requestRenameCollection(collection.id)
            }
            Button("删除收藏夹（不删除照片）…", systemImage: "trash", role: .destructive) {
                library.requestDeleteCollection(collection.id)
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

private struct FolderBranch: View {
    let library: Library
    let url: URL
    @Binding var expanded: Set<URL>
    let sortOrder: FolderSortOrder
    @ViewState private var hovered = false

    var body: some View {
        let children = library.storage.children(of: url, sortedBy: sortOrder)
        let selected = library.currentSource == .folder(url)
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
        let selected = library.currentSource == .folder(url)
        let offline = library.unavailable.contains(url)
        let imported = library.folders.first { $0.id == url }
        let folder = imported ?? Workspace.Folder(url: url, recursive: true)
        let usage = library.storage.folders[url] ?? .init()
        return Button { library.browse(folder) } label: {
            HStack {
                SidebarRowLabel(url.lastPathComponent, icon: offline ? "exclamationmark.triangle" : "folder")
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                if library.importing && selected {
                    ProgressView().controlSize(.small)
                } else {
                    Text(offline ? "不可用" : usage.count.formatted()).foregroundStyle(.secondary).monospacedDigit()
                }
            }.contentShape(.rect)
        }.help("\(url.path)\n\(usage.summary)")
        .onHover { hovered = $0 }
        .listRowSeparator(.hidden)
        .contextMenu {
            if let imported {
                Button(imported.recursive ? "仅显示本层" : "包括子文件夹") {
                    library.open(url, recursive: !imported.recursive)
                }
            }
            Button("在访达中打开", systemImage: "folder") {
                NSWorkspace.shared.open(url)
            }
            Divider()
            Button("从列表移除（保留原件）", systemImage: "minus.circle") { library.remove(folder) }
                .disabled(!library.canImport)
        }
    }
}
