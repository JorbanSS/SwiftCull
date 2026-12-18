import SwiftUI

struct Preferences: View {
    let library: Library
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage("recursive") private var recursive = false
    @AppStorage("hiddenSmartFolders") private var hiddenSmartFolders = ""
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(ReviewAssistKeys.sensitivity) private var peakingSensitivity = PeakingSensitivity.medium.rawValue
    @AppStorage(ReviewAssistKeys.peakColor) private var peakingColor = PeakingColor.cyan.rawValue
    @ViewState private var sizes: [DiskCache.Kind: Int64] = [:]
    @ViewState private var searchCount = 0
    @ViewState private var searchBytes: Int64 = 0
    @ViewState private var working = false
    @ViewState private var error: String?
    @ViewState private var confirmDownload = false
    @ViewState private var confirmRemove = false
    @ViewState private var confirmResetLedger = false
    @ViewState private var previewDocument: DocumentPreviewItem?

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
            searchTab
                .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            cacheTab
                .tabItem { Label("缓存", systemImage: "internaldrive") }
            statsTab
                .tabItem { Label("战果", systemImage: "trophy") }
            aboutTab
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 620)
        .sheet(item: $previewDocument) { document in
            VStack(spacing: 0) {
                HStack {
                    Text(document.title).font(.headline)
                    Spacer()
                    Button("关闭") { previewDocument = nil }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                Divider()
                QuickLookDocumentView(url: document.url)
            }
            .frame(minWidth: 720, minHeight: 560)
        }
        .task {
            await update()
            await loadSearchUsage()
        }
        .alert("下载 AI 语义搜索模型？", isPresented: $confirmDownload) {
            Button("下载（约 \(library.semantic.downloadSizeText)）") { library.semantic.download() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型只需下载一次，保存在本机「应用程序支持」目录，之后完全离线运行。下载不会上传照片、图库记录或搜索内容。")
        }
        .alert("重置清理战果账本？", isPresented: $confirmResetLedger) {
            Button("重置", role: .destructive) { library.resetStatsLedger() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("会清零累计释放空间、废片清理张数和导出压缩节省记录，无法撤销。已经删除的文件不受影响。")
        }
        .alert("移除 AI 语义搜索模型？", isPresented: $confirmRemove) {
            Button("移除", role: .destructive) {
                Task { await library.semantic.remove() }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除本机约 \(installedSizeText) 的模型文件并关闭 AI 语义搜索，已生成的搜索索引会保留。之后可以随时重新下载。")
        }
    }

    // MARK: - Tabs

    private var generalTab: some View {
        Form {
            Section("外观") {
                Picker("颜色模式", selection: $appearance) {
                    ForEach(AppAppearance.allCases) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section("审片辅助") {
                Picker("对焦峰值灵敏度", selection: $peakingSensitivity) {
                    ForEach(PeakingSensitivity.allCases, id: \.self) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
                Picker("对焦峰值颜色", selection: $peakingColor) {
                    ForEach(PeakingColor.allCases, id: \.self) { option in
                        Text(option.title).tag(option.rawValue)
                    }
                }
            }
            Section("浏览") {
                Toggle("导入时默认包含子文件夹", isOn: $recursive)
                Toggle("显示叠加信息", isOn: $showOverlay)
                Toggle("自动折叠连拍组", isOn: Binding(get: { library.collapseBursts },
                                                 set: { library.collapseBursts = $0 }))
                HStack(spacing: 10) {
                    Button("重新计算连拍分组", systemImage: "arrow.clockwise") {
                        library.recomputeBursts()
                    }
                    .disabled(!library.canRecomputeBursts)
                    .help("从缩略图重新提取视觉特征，并按最新的锚点聚类算法重新分组")
                    if library.burstProgress != nil {
                        ProgressView().controlSize(.small)
                        Text(library.burstProgress?.detail ?? "正在计算…")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                Text("同一机身、镜头和焦距在短时间内连续拍摄且画面相近的照片会自动折叠成一组。点击「重新计算连拍分组」会忽略旧的分组特征缓存，按当前算法重新提取并计算。回收站位于照片原目录下的 .SwiftCull-Trash 文件夹。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("侧栏智能文件夹") {
                Text("勾选要在左侧栏显示的项目。列表中的数量按跨目录去重后实时计算，并排除回收站照片。")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(SmartFolderGroup.allCases) { group in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(group.title).font(.callout.weight(.medium)).foregroundStyle(.secondary)
                        ForEach(SmartFolderID.allCases.filter { $0.group == group }) { id in
                            Toggle(id.title, isOn: smartFolderVisibilityBinding(id))
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            Section("元数据") {
                Toggle("与 Lightroom Classic 双向同步", isOn: Binding(
                    get: { library.lightroomEnabled }, set: { library.lightroomEnabled = $0 }))
                if library.lightroomEnabled {
                    HStack(spacing: 8) {
                        Image(systemName: library.lightroomStatus.hasPrefix("已连接") ? "checkmark.circle.fill" : "circle.dashed")
                            .foregroundStyle(library.lightroomStatus.hasPrefix("已连接") ? .green : .secondary)
                            .accessibilityLabel(library.lightroomStatus.hasPrefix("已连接") ? "已连接" : "未连接")
                        Text(library.lightroomStatus).foregroundStyle(.secondary)
                        Spacer()
                        Button("显示插件位置…") {
                            if let url = Bundle.main.url(forResource: "SwiftCull", withExtension: "lrplugin") {
                                NSWorkspace.shared.activateFileViewerSelecting([url])
                            }
                        }
                    }
                    Text("在 Lightroom Classic 的「工具 → 增效工具管理器」中查看 SwiftCull 插件，确认已启用。若列表中还没有该插件，点「显示插件位置…」，在管理器中点「添加」，选择 SwiftCull.lrplugin。")
                        .font(.callout).foregroundStyle(.secondary)
                    Toggle("同步 Lightroom 中的文件夹", isOn: Binding(
                        get: { library.lightroomFoldersEnabled }, set: { library.lightroomFoldersEnabled = $0 }))
                    Text("自动把 Lightroom 目录中新增的文件夹加入 SwiftCull，不改变已在 SwiftCull 中手动移除的文件夹，也不会删除磁盘上的目录。")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("两款应用同时运行时，同步同路径照片的星级、旗标、颜色标签、文字地址、GPS 和海拔。修改 Lightroom 目录后会自动带回 SwiftCull，无需导出或重新导入。")
                        .font(.callout).foregroundStyle(.secondary)
                    Text("删除不会跨应用执行：Lightroom 删除原片后，SwiftCull 重新读取时才会移除缺失照片；SwiftCull 删除只移入自己的回收站，Lightroom 中的对应照片会显示为缺失。")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Text("编辑保存在本机图库中。SwiftCull 不修改原片，也不生成 XMP。")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var searchTab: some View {
        Form {
            Section {
                Toggle("AI 语义搜索", isOn: Binding(
                    get: { library.semantic.enabled },
                    set: { value in
                        if value {
                            if library.semantic.hasInstalledFiles {
                                library.semantic.enable()
                            } else {
                                confirmDownload = true
                            }
                        } else {
                            library.semantic.disable()
                        }
                    }
                ))
                .disabled(semanticBusy)
                semanticStatus
            } header: {
                Text("AI 语义搜索")
            } footer: {
                Text("使用 SigLIP 2 Base 多语言模型理解「穿红衣服在雨中撑伞的人」这类任意中文长句，与原有的场景标签、OCR 文字、文件名、地址和日期匹配叠加使用，不会替换原有搜索。模型约 \(library.semantic.downloadSizeText)，仅在首次开启时从 Hugging Face 下载并校验 SHA-256，保存在本机「应用程序支持」目录，之后完全离线运行；照片和搜索内容不会上传。")
            }
            Section {
                HStack {
                    Text("搜索索引")
                    Spacer()
                    Text(searchCount == 0 ? "0 KB"
                         : "\(searchCount) 张 · \(searchBytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                    Button("清理") { Task { await clearSearch() } }
                        .accessibilityLabel("清理搜索索引")
                        .disabled(working || searchCount == 0)
                }
                HStack {
                    Button("刷新用量", systemImage: "arrow.clockwise") { Task { await loadSearchUsage() } }
                        .buttonStyle(.borderless).disabled(working)
                    if working { ProgressView().controlSize(.small) }
                }
            } header: {
                Text("搜索索引")
            } footer: {
                Text("搜索索引保存本机离线生成的场景标签、画面文字、构图特征与可选 AI 语义向量，用于自然语言搜索与连拍分组，清理后在重新读取文件夹时重建。")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    private var cacheTab: some View {
        Form {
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
                    Button("刷新用量", systemImage: "arrow.clockwise") {
                        Task {
                            await update()
                            await loadSearchUsage()
                        }
                    }
                    .buttonStyle(.borderless).disabled(working)
                    if working { ProgressView().controlSize(.small) }
                    Spacer()
                    Button("清理缩略图与预览") { Task { await update(Set(DiskCache.Kind.allCases)) } }
                        .disabled(working || sizes.values.allSatisfy { $0 == 0 })
                }
            } header: {
                Text("本地缓存")
            } footer: {
                Text("清理会保留照片、星级、回收站和浏览位置，缩略图和预览会在再次浏览时按需重建。搜索索引请在「搜索」中管理。")
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    private var statsTab: some View {
        let summary = library.ledger.summary
        let recent = library.ledger.recentEntries
        return Form {
            Section("清理战果账本") {
                LabeledContent("累计释放空间") {
                    Text("\(gb(summary.totalFreedBytes)) GB")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.orange)
                }
                LabeledContent("废片移入系统回收站") {
                    Text("\(summary.deletedCount) 张 · \(summary.deletedBytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent("导出压缩节省") {
                    Text("\(summary.exportCount) 次 · \(summary.exportSavedBytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                LabeledContent("当前回收站待清理") {
                    Text("\(library.storage.bin.count) 张 · \(library.storage.bin.bytes.formatted(.byteCount(style: .file)))")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Section {
                Button("重置账本…", role: .destructive) { confirmResetLedger = true }
            } footer: {
                Text("「累计释放空间」= 移入系统回收站释放 + 导出压缩节省。账本保存在 Application Support/SwiftCull/StatsLedger.json。")
            }
            Section("最近记录") {
                if recent.isEmpty {
                    Text("还没有记录。在回收站将照片移到系统回收站，或导出压缩尺寸后，这里会自动累积战果。")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    ForEach(recent.prefix(10)) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: entry.kind == .deletion ? "trash.slash" : "arrow.down.right.and.arrow.up.left")
                                .foregroundStyle(entry.kind == .deletion ? .orange : .blue)
                                .frame(width: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.kind == .deletion
                                     ? "移到系统回收站 \(entry.count) 张 · 释放 \(entry.bytes.formatted(.byteCount(style: .file)))"
                                     : "导出 \(entry.count) 张 · 节省 \(entry.bytes.formatted(.byteCount(style: .file)))")
                                    .font(.callout)
                                Text("\(entry.date.formatted(date: .abbreviated, time: .shortened))\(entry.location.isEmpty ? "" : " · \(entry.location)")")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func gb(_ bytes: Int64) -> String {
        let value = Double(bytes) / 1_000_000_000
        return String(format: value >= 100 ? "%.0f" : value >= 1 ? "%.1f" : "%.2f", value)
    }

    private var aboutTab: some View {
        Form {
            Section("关于 SwiftCull") {
                VStack(alignment: .leading, spacing: 4) {
                    Text("SwiftCull — 让筛选更快，让摄影更有迹可循。")
                        .font(.headline)
                    Text("Less culling. More photography.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                LabeledContent("版本") {
                    Text(versionText)
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                externalRow("个人仓库", subtitle: "github.com/JorbanSS/SwiftCull") {
                    NSWorkspace.shared.open(URL(string: "https://github.com/JorbanSS/SwiftCull")!)
                }
            }
            Section("文档") {
                externalRow("版本更新") { openDocument("版本更新", resource: "CHANGELOG", ext: "md", fallback: "CHANGELOG.md") }
                externalRow("隐私政策") { openDocument("隐私政策", resource: "PRIVACY", ext: "md", fallback: "PRIVACY.md") }
                externalRow("第三方组件") { openDocument("第三方组件", resource: "THIRD_PARTY_NOTICES", ext: "md", fallback: "THIRD_PARTY_NOTICES.md") }
                externalRow("MIT 许可") { openDocument("MIT 许可", resource: "LICENSE", ext: "md", fallback: "LICENSE") }
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private func smartFolderVisibilityBinding(_ id: SmartFolderID) -> Binding<Bool> {
        Binding {
            !hiddenSmartFolderSet.contains(id.rawValue)
        } set: { visible in
            var hidden = hiddenSmartFolderSet
            if visible { hidden.remove(id.rawValue) } else { hidden.insert(id.rawValue) }
            hiddenSmartFolders = hidden.sorted().joined(separator: ",")
        }
    }

    private var hiddenSmartFolderSet: Set<String> {
        Set(hiddenSmartFolders.split(separator: ",").map(String.init))
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return build.isEmpty ? version : "\(version)（\(build)）"
    }

    private var semanticBusy: Bool {
        switch library.semantic.state {
        case .downloading, .preparing: true
        default: false
        }
    }

    private var installedSizeText: String {
        library.semantic.installedBytes.formatted(.byteCount(style: .file))
    }

    @ViewBuilder
    private var semanticStatus: some View {
        switch library.semantic.state {
        case .notInstalled:
            HStack {
                Text("模型尚未下载").foregroundStyle(.secondary)
                Spacer()
                Button("下载模型…") { confirmDownload = true }
            }
        case .downloading(let fraction):
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("正在下载 SigLIP 2 模型")
                    Spacer()
                    Text("\(Int((fraction * 100).rounded()))%")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
                ProgressView(value: min(max(fraction, 0), 1))
                HStack {
                    Text("共约 \(library.semantic.downloadSizeText)")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("取消下载") { library.semantic.cancelDownload() }
                }
            }
        case .preparing:
            HStack {
                ProgressView().controlSize(.small)
                Text("正在准备模型…").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { library.semantic.cancelDownload() }
            }
        case .installed, .ready:
            HStack {
                Text("模型")
                Spacer()
                Text(library.semantic.state == .ready
                     ? "已下载并在本机运行 · \(installedSizeText)"
                     : "已下载 · \(installedSizeText)")
                    .monospacedDigit().foregroundStyle(.secondary)
                Button("移除", role: .destructive) { confirmRemove = true }
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                HStack {
                    Spacer()
                    if library.semantic.hasInstalledFiles {
                        Button("移除", role: .destructive) { confirmRemove = true }
                        Button("重试") { library.semantic.enable() }
                    } else {
                        Button("重新下载…") { confirmDownload = true }
                    }
                }
            }
        }
    }

    private func externalRow(_ title: String, subtitle: String? = nil,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right.square")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func openDocument(_ title: String, resource: String, ext: String, fallback: String? = nil) {
        let fallbackName = fallback ?? "\(resource).\(ext)"
        let file = Bundle.main.url(forResource: resource, withExtension: ext)
            ?? URL(filePath: FileManager.default.currentDirectoryPath).appending(path: fallbackName)
        guard FileManager.default.fileExists(atPath: file.path) else {
            error = "找不到\(title)"
            return
        }
        previewDocument = DocumentPreviewItem(title: title, url: file)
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

    private func loadSearchUsage() async {
        let usage = await library.searchIndexUsage()
        searchCount = usage.count
        searchBytes = usage.bytes
    }

    private func clearSearch() async {
        guard !working else { return }
        working = true
        defer { working = false }
        do {
            try await library.clearSearchIndex()
            await loadSearchUsage()
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
