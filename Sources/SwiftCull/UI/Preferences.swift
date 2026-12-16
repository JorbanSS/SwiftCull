import SwiftUI

struct Preferences: View {
    let library: Library
    @AppStorage("animateDeletion") private var animate = true
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage("recursive") private var recursive = false
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
    @ViewState private var sizes: [DiskCache.Kind: Int64] = [:]
    @ViewState private var working = false
    @ViewState private var error: String?

    var body: some View {
        Form {
            Section("外观") {
                Picker("颜色模式", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("浏览") {
                Toggle("导入时默认包含子文件夹", isOn: $recursive)
                Toggle("网格移入回收站时播放动效", isOn: $animate)
                Toggle("显示叠加信息", isOn: $showOverlay)
                Text("回收站位于照片原目录下的 .SwiftCull-Trash 文件夹。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                ForEach(DiskCache.Kind.allCases, id: \.self) { kind in
                    HStack {
                        Text(kind.title)
                        Spacer()
                        if let size = sizes[kind] {
                            Text(size == 0 ? "0 KB" : size.formatted(.byteCount(style: .file)))
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        Button("清理") { Task { await update([kind]) } }
                            .accessibilityLabel("清理\(kind.title)")
                            .disabled(working || sizes[kind] == 0)
                    }
                }
                HStack {
                    Button("刷新用量", systemImage: "arrow.clockwise") { Task { await update() } }
                        .buttonStyle(.borderless).disabled(working)
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("清理全部缓存") { Task { await update(Set(DiskCache.Kind.allCases)) } }
                        .disabled(working || sizes.values.allSatisfy { $0 == 0 })
                }
            } header: {
                Text("本地缓存")
            } footer: {
                Text("清理会保留照片、星级、回收站和浏览位置。再次浏览时会按需生成缓存。")
            }
            Section("关于 SwiftCull") {
                HStack {
                    policy("隐私政策", "PRIVACY")
                    policy("第三方组件", "THIRD_PARTY_NOTICES")
                    policy("MIT 许可", "LICENSE")
                }
                HStack {
                    Text("个人仓库")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Link("github.com/JorbanSS/SwiftCull", destination: URL(string: "https://github.com/JorbanSS/SwiftCull")!)
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 540)
        .task { await update() }
    }

    private func policy(_ title: String, _ name: String) -> some View {
        Button(title) {
            let file = Bundle.main.url(forResource: name, withExtension: "txt")
                ?? URL(filePath: FileManager.default.currentDirectoryPath)
                    .appending(path: name == "LICENSE" ? name : name + ".md")
            if !NSWorkspace.shared.open(file) { error = "无法打开" + title }
        }
    }

    private func update(_ kinds: Set<DiskCache.Kind> = []) async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            sizes = try await library.cache.clear(kinds)
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
