import SwiftUI

struct FolderList: View {
    let library: Library
    @ViewState private var expanded: Set<URL> = []
    @ViewState private var hoveredCollection: String?
    @AppStorage("folderSortField") private var sortField = FolderSortField.name.rawValue
    @AppStorage("folderSortDescending") private var sortDescending = false

    private var sortOrder: FolderSortOrder {
        FolderSortOrder(field: FolderSortField(rawValue: sortField) ?? .name, descending: sortDescending)
    }

    var body: some View {
        List {
            Section("图库") {
                collection("全部照片", icon: "photo.stack", usage: library.storage.total,
                           selected: !library.inBin && library.workspace.active == nil) { library.browse(nil) }
                collection("回收站", icon: "trash", usage: library.storage.bin, selected: library.inBin,
                           action: library.browseBin)
            }
            Section {
                Button {
                    library.showCard = true
                } label: { Label("拷卡…", systemImage: "sdcard") }
                ForEach(library.card.devices) { device in
                    Button {
                        if !library.card.copying { library.card.scan(device) }
                        library.showCard = true
                    } label: {
                        Label(device.name, systemImage: device.kind == .camera ? "camera" : "externaldrive").lineLimit(1)
                    }.help(device.kind == .camera ? "USB 相机" : device.volume?.path ?? "")
                }
            } header: { Text("设备") }
            Section {
                ForEach(sortOrder.sorted(library.storage.children[nil] ?? []), id: \.self) { url in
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
                    }.help("添加文件夹 ⌘O")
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
            Picker("排序依据", selection: $sortField) {
                ForEach(FolderSortField.allCases) { field in
                    Text(field.title).tag(field.rawValue)
                }
            }
            Divider()
            Picker("排列顺序", selection: $sortDescending) {
                Text("升序").tag(false)
                Text("倒序").tag(true)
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
                Label(title, systemImage: icon)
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

    private func selectionBackground(_ selected: Bool, hovered: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(selected ? Color.accentColor.opacity(0.32)
                  : (hovered ? Color.primary.opacity(0.08) : Color.clear))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
    }
}

private struct FolderBranch: View {
    let library: Library
    let url: URL
    @Binding var expanded: Set<URL>
    let sortOrder: FolderSortOrder
    @ViewState private var hovered = false

    var body: some View {
        let children = sortOrder.sorted(library.storage.children[url] ?? [])
        let selected = !library.inBin && library.workspace.active == url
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
                .fill(selected ? Color.accentColor.opacity(0.32)
                      : (hovered ? Color.primary.opacity(0.08) : Color.clear))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
        )
    }

    private var row: some View {
        let selected = !library.inBin && library.workspace.active == url
        let offline = library.unavailable.contains(url)
        let imported = library.folders.first { $0.id == url }
        let folder = imported ?? Workspace.Folder(url: url, recursive: true)
        let usage = library.storage.folders[url] ?? .init()
        return Button { library.browse(folder) } label: {
            HStack {
                Label(url.lastPathComponent, systemImage: offline ? "exclamationmark.triangle" : "folder")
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
            Button("从列表移除（保留原件）", systemImage: "minus.circle") { library.remove(folder) }
                .disabled(!library.canImport)
        }
    }
}
