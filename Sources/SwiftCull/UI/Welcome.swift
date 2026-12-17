import SwiftUI

struct Welcome: View {
    let library: Library
    @AppStorage("recursive") private var recursive = false

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            if library.folders.isEmpty {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable().frame(width: 124, height: 124).accessibilityHidden(true)
            } else {
                Image(systemName: library.inBin ? "trash" : "photo.on.rectangle.angled")
                    .font(.system(size: 58)).foregroundStyle(.secondary).padding()
            }
            Text(title).font(.largeTitle.bold())
            if library.folders.isEmpty && !library.inBin {
                VStack(spacing: 4) {
                    Text("让筛选更快，让摄影更有迹可循。")
                        .font(.title3.weight(.medium))
                    Text("Less culling. More photography.")
                        .font(.callout)
                        .foregroundStyle(.tertiary)
                }
                .multilineTextAlignment(.center)
            }
            Text(message).font(.title3).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if library.inBin {
                Button("返回照片", action: library.toggleBin).buttonStyle(.glassProminent).controlSize(.large)
            } else {
                Button("选择文件夹…", systemImage: "folder", action: library.chooseFolder)
                    .buttonStyle(.glassProminent).controlSize(.large).padding(.top, 6)
                Toggle("包括子文件夹", isOn: $recursive).toggleStyle(.checkbox)
                if !library.discarded.isEmpty {
                    Button("查看回收站（\(library.discarded.count)）", action: library.toggleBin)
                }
            }
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(shortcuts, id: \.title) { item in
                    ShortcutRow(title: item.title, keys: item.keys)
                }
            }
            .frame(width: 190, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.trailing, 24)
            .padding(.bottom, 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var shortcuts: [(title: String, keys: String)] {
        [("切换照片", "← →"), ("评星", "1 – 5"), ("取消星级", "0"), ("移入回收站", "⌫")]
    }

    private var title: String {
        if library.inBin { return "回收站为空" }
        if library.currentOffline { return "文件夹暂时不可用" }
        if library.folders.isEmpty { return "SwiftCull" }
        return library.discarded.isEmpty ? "没有找到照片" : "已筛完这个文件夹"
    }

    private var message: String {
        if library.inBin { return "移入这里的照片可以恢复到原文件夹。" }
        if library.currentOffline { return "检查硬盘连接与访问权限，在「文件夹」中点「重新读取」。" }
        if !library.folders.isEmpty { return "添加其他文件夹，或勾选「包括子文件夹」后重新导入。" }
        return "拖入一个或多个文件夹。同名的 RAW 与 JPEG 会自动配对。"
    }
}
