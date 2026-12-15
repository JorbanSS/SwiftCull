import SwiftUI

struct FolderList: View {
    let library: Library
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("文件夹").font(.title3.bold())
                Spacer()
                Button("重新读取", systemImage: "arrow.clockwise") {
                    dismiss()
                    library.refresh()
                }.buttonStyle(.borderless).help("重新读取当前视图")
            }
            Button {
                dismiss()
                library.browse(nil)
            } label: {
                HStack {
                    Label("全部照片", systemImage: "photo.stack")
                    Spacer()
                    Text(library.storage.total.summary).font(.callout).foregroundStyle(.secondary)
                    if library.workspace.active == nil { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }.contentShape(.rect)
            }.buttonStyle(.plain).padding(.vertical, 5)
            Divider()
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(library.folders) { folder in
                        row(folder)
                    }
                }
            }
            .frame(height: min(CGFloat(library.folders.count) * 74, 370))
            if library.storage.bin.count > 0 {
                LabeledContent("回收站另占", value: library.storage.bin.summary)
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            Button("添加文件夹…", systemImage: "folder.badge.plus") {
                dismiss()
                library.chooseFolder()
            }.buttonStyle(.borderless)
        }
        .disabled(!library.canImport)
        .padding(16).frame(width: 388)
    }

    private func row(_ folder: Workspace.Folder) -> some View {
        let offline = library.unavailable.contains(folder.id)
        return HStack {
            Button {
                dismiss()
                library.browse(folder)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: offline ? "exclamationmark.triangle" : "folder")
                        .foregroundStyle(offline ? Color.orange : Color.accentColor)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(folder.url.lastPathComponent).font(.headline).lineLimit(1)
                            if offline { Text("不可用").foregroundStyle(.orange).font(.caption) }
                            else if folder.recursive { Text("含子文件夹").font(.caption).foregroundStyle(.secondary) }
                        }
                        if !offline {
                            Text((library.storage.folders[folder.id] ?? .init()).summary)
                                .font(.callout).monospacedDigit()
                        }
                        Text(folder.url.path).font(.caption).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Spacer()
                    if library.workspace.active == folder.id { Image(systemName: "checkmark").foregroundStyle(.tint) }
                }.contentShape(.rect)
            }.buttonStyle(.plain).help(folder.url.path)
            Menu("文件夹选项", systemImage: "ellipsis.circle") {
                Button("在访达中显示", systemImage: "folder") {
                    NSWorkspace.shared.activateFileViewerSelecting([folder.url])
                }
                Divider()
                Button("从列表移除（保留原件）", systemImage: "minus.circle") {
                    dismiss()
                    library.remove(folder)
                }
            }.labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }.frame(height: 68)
    }
}
