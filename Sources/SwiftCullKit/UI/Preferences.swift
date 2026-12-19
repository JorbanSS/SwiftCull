import SwiftUI

struct Preferences: View {
    let library: Library
    @AppStorage("showOverlay") private var showOverlay = true
    @AppStorage(SlideshowPreferences.intervalKey) private var slideshowInterval = SlideshowPreferences.defaultInterval
    @AppStorage(SlideshowPreferences.shuffleKey) private var slideshowShuffle = false
    @AppStorage("recursive") private var recursive = false
    @AppStorage("hiddenSmartFolders") private var hiddenSmartFolders = ""
    @AppStorage(SmartFolderPreferences.longExposureKey) private var longExposureSeconds = 1.0
    @AppStorage(SmartFolderPreferences.wideApertureKey) private var wideApertureMax = 2.0
    @AppStorage(AppAppearance.storageKey) private var appearance = AppAppearance.system.rawValue
    @AppStorage(ReviewAssistKeys.sensitivity) private var peakingSensitivity = PeakingSensitivity.medium.rawValue
    @AppStorage(ReviewAssistKeys.peakColor) private var peakingColor = PeakingColor.cyan.rawValue
    @ViewState private var error: String?
    @ViewState private var confirmDownload = false
    @ViewState private var previewDocument: DocumentPreviewItem?
    @ViewState private var categoryDraft: CustomSmartCategoryDraft?
    @ViewState private var categoryToDelete: CustomSmartCategory?
    @ViewState private var infoCategory: SmartFolderID?
    @ViewState private var restoreCandidate: DataBackup.Snapshot?
    @ViewState private var restoreCompleted = false
    @ViewState private var backupError: String?
    @ViewState private var deleteBackupCandidate: URL?

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("通用", systemImage: "gearshape") }
            smartFolderTab
                .tabItem { Label("智能文件夹", systemImage: "folder.badge.gearshape") }
            StorageOverview(library: library)
                .tabItem { Label("存储", systemImage: "internaldrive") }
            backupTab
                .tabItem { Label("备份", systemImage: "icloud.and.arrow.up") }
            AgentPreferencesView(supportDirectory: library.sessionFile.deletingLastPathComponent())
                .tabItem { Label("自动化", systemImage: "terminal") }
            aboutTab
                .tabItem { Label("关于", systemImage: "info.circle") }
        }
        .frame(width: 600, height: 680)
        .sheet(item: $categoryDraft) { draft in
            CustomSmartCategoryEditor(library: library, draft: draft)
        }
        .alert("删除自定义类别？", isPresented: Binding(
            get: { categoryToDelete != nil },
            set: { if !$0 { categoryToDelete = nil } }
        )) {
            Button("删除", role: .destructive) {
                if let category = categoryToDelete { library.deleteCustomSmartCategory(category.id) }
                categoryToDelete = nil
            }
            Button("取消", role: .cancel) { categoryToDelete = nil }
        } message: {
            Text("只会删除这个类别及其规则，不会删除或修改照片。")
        }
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
        .alert("下载 AI 语义搜索模型？", isPresented: $confirmDownload) {
            Button("下载（约 \(library.semantic.downloadSizeText)）") { library.semantic.download() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("模型只需下载一次，保存在本机「应用程序支持」目录，之后完全离线运行。下载不会上传照片、图库记录或搜索内容。")
        }
        .alert("从备份恢复？", isPresented: Binding(
            get: { restoreCandidate != nil },
            set: { if !$0 { restoreCandidate = nil } }
        ), presenting: restoreCandidate) { snapshot in
            Button("恢复", role: .destructive) {
                restoreCandidate = nil
                do {
                    try library.restoreDataBackup(from: snapshot.url)
                    restoreCompleted = true
                } catch {
                    backupError = "无法恢复备份。\n\(error.localizedDescription)"
                }
            }
            Button("取消", role: .cancel) { restoreCandidate = nil }
        } message: { _ in
            Text("将用这份备份替换当前图库记录（星级、标签、收藏夹、地址、回收站和浏览位置等）。当前数据库会先另存到本机 Backups 目录，恢复后需要重新打开 SwiftCull。")
        }
        .alert("恢复完成", isPresented: $restoreCompleted) {
            Button("退出应用") { NSApp.terminate(nil) }
        } message: {
            Text("图库数据已从备份恢复。请重新打开 SwiftCull；退出前应用不会保存新的修改。")
        }
        .alert("备份失败", isPresented: Binding(
            get: { backupError != nil },
            set: { if !$0 { backupError = nil } }
        )) {
            Button("好") { backupError = nil }
        } message: {
            Text(backupError ?? "")
        }
        .alert("删除云端备份？", isPresented: Binding(
            get: { deleteBackupCandidate != nil },
            set: { if !$0 { deleteBackupCandidate = nil } }
        ), presenting: deleteBackupCandidate) { folder in
            if isKeptOnlyBackup(folder) {
                Button("删除云端副本", role: .destructive) {
                    deleteBackupCandidate = nil
                    library.backup.cancelBackup(folder: folder, deleteRemote: true)
                }
                Button("取消", role: .cancel) { deleteBackupCandidate = nil }
            } else {
                Button("删除云端备份并取消", role: .destructive) {
                    deleteBackupCandidate = nil
                    library.backup.cancelBackup(folder: folder, deleteRemote: true)
                }
                Button("保留云端，仅取消备份") {
                    deleteBackupCandidate = nil
                    library.backup.cancelBackup(folder: folder, deleteRemote: false)
                }
                Button("取消", role: .cancel) { deleteBackupCandidate = nil }
            }
        } message: { folder in
            let directory = library.backup.backedUpDirectory(for: folder)?.path ?? ""
            Text(isKeptOnlyBackup(folder)
                 ? "将移除备份位置中「\(folder.lastPathComponent)」的全部云端副本（\(directory)）。原片文件夹不会被修改。"
                 : "将移除备份位置中「\(folder.lastPathComponent)」的全部副本（\(directory)）并停止跟踪该文件夹；原片文件夹不会被修改（Finder 标签除外）。")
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
            Section {
                QualityControls()
            } header: {
                Text("质量检查")
            } footer: {
                Text("在本机自动检查照片。右上角优先显示最严重的疑似问题，悬停可展开其余问题。")
            }
            Section {
                Toggle("导入时默认包含子文件夹", isOn: $recursive)
                Toggle("显示叠加信息", isOn: $showOverlay)
                Picker("幻灯片间隔", selection: slideshowIntervalBinding) {
                    ForEach(SlideshowPreferences.intervals, id: \.self) { seconds in
                        Text("\(Int(seconds)) 秒").tag(seconds)
                    }
                }
                Toggle("幻灯片默认随机顺序", isOn: $slideshowShuffle)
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
            } header: {
                Text("浏览")
            } footer: {
                Text("同一机身、镜头和焦距在短时间内连续拍摄且画面相近的照片会自动折叠成一组；重新计算会忽略旧缓存并按当前算法提取特征。移入 SwiftCull 回收站后，原片仍在原文件夹中，访达和其他应用仍可访问。只有确认移到系统回收站才会移动文件。")
            }
            Section {
                Toggle("包含 iCloud 照片", isOn: Binding(
                    get: { library.includeICloudPhotos }, set: { library.includeICloudPhotos = $0 }))
                if library.includeICloudPhotos {
                    HStack(spacing: 8) {
                        if library.photoLibraryStatus == .loading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: library.photoLibraryStatus == .ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                                .foregroundStyle(library.photoLibraryStatus == .ready ? .green : .orange)
                                .accessibilityHidden(true)
                        }
                        Text(library.photoLibraryStatus.title).foregroundStyle(.secondary)
                        Spacer()
                        Button("重新读取") { library.loadPhotoLibrary() }
                            .disabled(library.photoLibraryStatus == .loading)
                    }
                    if library.photoLibraryStatus == .denied || library.photoLibraryStatus == .restricted {
                        Button("打开系统设置") { library.openPhotoLibrarySettings() }
                    }
                }
            } header: {
                Text("照片图库")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("开启后，系统「照片」图库会并入全部照片，并新增「iCloud 照片」数据源。浏览、评分、旗标、颜色标签、收藏夹、智能文件夹、搜索和导出均可像本机照片一样使用。")
                    Text("SwiftCull 只读取照片图库；编辑保存在本机，不写回照片.app。需要原件的操作（导出、分享、创建工坊等）会按需下载并缓存原片，可在「缓存」中清除。")
                    Text("关闭后不读取照片图库，全部照片只包含本机文件夹；「彻底删除」照片图库资产会同时从照片.app 和 iCloud 设备中删除。")
                }
            }
            Section {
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
                    Toggle("双向同步文件夹和照片", isOn: Binding(
                        get: { library.lightroomFoldersEnabled }, set: { library.lightroomFoldersEnabled = $0 }))
                }
            } header: {
                Text("Lightroom Classic")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("编辑保存在本机图库中，SwiftCull 不修改原片，也不生成 XMP。")
                    if library.lightroomEnabled {
                        Text("插件在 Lightroom Classic 的「工具 → 增效工具管理器」中启用；点「显示插件位置…」可定位 SwiftCull.lrplugin。")
                        Text("同路径照片双向同步星级、旗标、标准颜色标签、地址、GPS 和海拔。")
                        Text("开启文件夹和照片同步后，Lightroom 新增的文件夹和照片会加入 SwiftCull；SwiftCull 导入目录中的现有照片会以「添加而不移动」加入 Lightroom。")
                        Text("Lightroom 中移除的照片在跟随 Lightroom 的文件夹中隐藏，不会自动重新加入；它们不会进入 SwiftCull 回收站。可在文件夹右键选择「重新加入 Lightroom」恢复推送。")
                        Text("Lightroom 从磁盘删除的照片不会自动从系统废纸篓找回。SwiftCull 中移除或移入回收站不会移除 Lightroom 目录条目；移到系统回收站后，Lightroom 可能提示原片丢失。")
                        Text("切换 Lightroom 目录时，SwiftCull 不会分别记录各目录的同步清单。")
                    }
                }
            }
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
                semanticDownloadStatus
            } header: {
                Text("AI 语义搜索")
            } footer: {
                Text("使用 SigLIP 2 Base 多语言模型理解任意中文长句，与场景标签、OCR 文字、文件名、地址和日期匹配叠加使用。模型约 \(library.semantic.downloadSizeText)，仅在本机运行；模型移除与搜索索引请在「存储」页管理。")
            }
        }
        .formStyle(.grouped)
    }

    private var slideshowIntervalBinding: Binding<Double> {
        Binding {
            SlideshowPreferences.normalizedInterval(slideshowInterval)
        } set: { value in
            slideshowInterval = SlideshowPreferences.normalizedInterval(value)
        }
    }

    private var currentThresholds: SmartFolderThresholds {
        SmartFolderThresholds(longExposureSeconds: longExposureSeconds, wideApertureMax: wideApertureMax)
    }

    private var longExposureBinding: Binding<Double> {
        Binding {
            longExposureSeconds
        } set: { value in
            longExposureSeconds = SmartFolderThresholds.clampLongExposure(value)
            library.smartFolderPreferencesChanged()
        }
    }

    private var wideApertureBinding: Binding<Double> {
        Binding {
            wideApertureMax
        } set: { value in
            wideApertureMax = SmartFolderThresholds.clampAperture(value)
            library.smartFolderPreferencesChanged()
        }
    }

    private var smartFolderTab: some View {
        Form {
            Section {
                if library.customSmartCategories.isEmpty {
                    Text("尚无自定义类别")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(library.customSmartCategories) { category in
                        HStack(alignment: .center, spacing: 8) {
                            AppIconView(icon: category.icon, size: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(category.name)
                                Text(category.ruleSummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer(minLength: 8)
                            Button {
                                categoryDraft = CustomSmartCategoryDraft(category: category)
                            } label: {
                                Image(systemName: "pencil")
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("编辑类别")
                            .accessibilityLabel("编辑\(category.name)")
                            Button {
                                categoryToDelete = category
                            } label: {
                                Image(systemName: "trash")
                                    .frame(width: 22, height: 22)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                            .help("删除类别")
                            .accessibilityLabel("删除\(category.name)")
                            smartFolderSwitch(.custom(category.id))
                        }
                        .padding(.vertical, 1)
                    }
                }
                Button("新增类别…", systemImage: "plus") {
                    categoryDraft = CustomSmartCategoryDraft(category: nil)
                }
            } header: {
                HStack(spacing: 6) {
                    Text("自定义类别")
                    Spacer(minLength: 8)
                    if library.smartFolderRefreshing {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在计算…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("类别显示在左侧栏「类别」分组。包含词满足任意一个即命中；排除词满足任意一个即排除，排除优先。关键词匹配文件名、文件夹名、OCR 文字、场景标签、相机镜头和地址；启用 AI 语义搜索后同时使用 SigLIP 2 语义相似度补充匹配。")
            }
            Section {
                ForEach(library.smartFolderIDs(in: .common)) { id in
                    if id == .longExposure || id == .wideAperture {
                        thresholdSmartFolderRow(id)
                    } else {
                        HStack(spacing: 8) {
                            AppIconView(icon: library.smartFolderIcon(id), size: 16)
                            Text(library.smartFolderTitle(id))
                            Spacer(minLength: 8)
                            smartFolderSwitch(id)
                        }
                    }
                }
                if currentThresholds != .default {
                    Button("恢复默认阈值（1 秒 / f/2.0）") {
                        longExposureSeconds = SmartFolderThresholds.defaultLongExposureSeconds
                        wideApertureMax = SmartFolderThresholds.defaultWideApertureMax
                        library.smartFolderPreferencesChanged()
                    }
                }
            } header: {
                Text("常用")
            } footer: {
                Text("打开右侧开关可在左侧栏显示。慢门按 EXIF 快门时间 ≥ 阈值判定；大光圈按光圈 ≥ f/阈值判定（f/2 就是 1/2，所以 f/1.8 大于 f/2）。")
            }
            Section {
                ForEach(SmartFolderID.allCases.filter { $0.group == .category }) { id in
                    HStack(spacing: 6) {
                        AppIconView(icon: library.smartFolderIcon(id), size: 16)
                        Text(library.smartFolderTitle(id))
                        ruleInfoButton(id)
                        Spacer(minLength: 8)
                        smartFolderSwitch(id)
                    }
                }
            } header: {
                Text("类别")
            } footer: {
                Text("打开右侧开关可在左侧栏显示；点名称右侧 ⓘ 查看类别判定规则。")
            }
            Section("质量检查") {
                ForEach(library.smartFolderIDs(in: .quality)) { id in
                    HStack(spacing: 8) {
                        AppIconView(icon: library.smartFolderIcon(id), size: 16)
                        Text(library.smartFolderTitle(id))
                        Spacer(minLength: 8)
                        smartFolderSwitch(id)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func smartFolderSwitch(_ id: SmartFolderID) -> some View {
        Toggle("", isOn: smartFolderVisibilityBinding(id))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .accessibilityLabel("在侧栏显示\(library.smartFolderTitle(id))")
    }

    private func thresholdSmartFolderRow(_ id: SmartFolderID) -> some View {
        HStack(spacing: 6) {
            AppIconView(icon: library.smartFolderIcon(id), size: 16)
            Text(library.smartFolderTitle(id))
            Spacer(minLength: 8)
            if id == .longExposure {
                HStack(spacing: 5) {
                    Text("快门 ≥")
                        .foregroundStyle(.secondary)
                    TextField("秒", value: longExposureBinding,
                              format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                    Text("秒")
                        .foregroundStyle(.secondary)
                }
            } else if id == .wideAperture {
                HStack(spacing: 5) {
                    Text("光圈 ≥")
                        .foregroundStyle(.secondary)
                    Text("f/")
                        .foregroundStyle(.secondary)
                    TextField("阈值", value: wideApertureBinding,
                              format: .number.precision(.fractionLength(0...2)))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 56)
                }
            }
            smartFolderSwitch(id)
                .padding(.leading, 4)
        }
    }

    private func ruleInfoButton(_ id: SmartFolderID) -> some View {
        Button {
            infoCategory = infoCategory == id ? nil : id
        } label: {
            Image(systemName: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .help("查看\(id.title)的判定规则")
        .accessibilityLabel("\(id.title)判定规则")
        .popover(isPresented: Binding(
            get: { infoCategory == id },
            set: { presented in
                if !presented, infoCategory == id { infoCategory = nil }
            }
        )) {
            VStack(alignment: .leading, spacing: 8) {
                Text(id.title)
                    .font(.headline)
                Text(SmartFolderEngine.ruleDescription(for: id, thresholds: currentThresholds))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 300)
        }
    }

    private var backupTab: some View {
        Form {
            Section {
                LabeledContent("备份位置") {
                    HStack(spacing: 6) {
                        if let destination = library.backup.destination {
                            Text(destination.path)
                                .lineLimit(1).truncationMode(.middle)
                                .foregroundStyle(.secondary)
                                .help(destination.path)
                            if BackupDestination.isICloudDrive(destination) {
                                Label("iCloud Drive", systemImage: "checkmark.icloud")
                                    .font(.caption).foregroundStyle(.secondary)
                            } else {
                                Label("不在 iCloud Drive 中", systemImage: "exclamationmark.triangle")
                                    .font(.caption)
                            }
                        } else {
                            Text("未选择").foregroundStyle(.secondary)
                        }
                    }
                }
                HStack(spacing: 10) {
                    Button(library.backup.destination == nil ? "选择备份位置…" : "更改备份位置…") {
                        _ = library.backup.chooseDestination()
                    }
                    if library.backup.destination != nil {
                        Button("清除位置") { library.backup.clearDestination() }
                    }
                    Spacer()
                }
            } header: {
                Text("备份位置")
            } footer: {
                Text("备份写入所选位置的「\(DataBackup.containerName)」文件夹。建议选择 iCloud Drive 中的文件夹，由 macOS 负责上传和下载；SwiftCull 不包含 iCloud 登录或同步代码。图片备份在侧栏右键文件夹选择「备份到 iCloud」，备份状态也显示在侧栏对应文件夹旁。备份不会修改原片，也不会删除备份中已有的文件：源文件夹中删除或移动的照片会保留在备份中。若所选位置不在 iCloud Drive 中，文件仅保存在本机。")
            }
            Section {
                Toggle("每天自动备份应用数据", isOn: Binding(
                    get: { library.backup.autoBackupData },
                    set: { library.backup.autoBackupData = $0 }
                ))
                HStack {
                    Text("上次备份")
                    Spacer()
                    Text(lastDataBackupText).foregroundStyle(.secondary)
                    Button("立即备份", systemImage: "arrow.clockwise") {
                        library.backup.backupData()
                    }
                    .disabled(library.backup.destination == nil || library.backup.isWorking)
                    if library.activity[.backup] != nil {
                        ProgressView().controlSize(.small)
                    }
                }
                if library.backup.dataSnapshots.isEmpty {
                    Text("还没有应用数据备份。").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(library.backup.dataSnapshots.prefix(DataBackup.keep)) { snapshot in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(snapshot.date.formatted(date: .abbreviated, time: .shortened))
                                    .monospacedDigit()
                                Text("\(snapshot.fileCount) 个文件 · \(snapshot.bytes.formatted(.byteCount(style: .file)))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("恢复…") { restoreCandidate = snapshot }
                                .disabled(library.backup.isWorking || !snapshot.hasDatabase)
                                .help(snapshot.hasDatabase ? "用这份备份替换当前图库记录" : "这份备份缺少图库数据库")
                        }
                    }
                }
            } header: {
                Text("应用数据")
            } footer: {
                Text("备份图库编辑（星级、标签、收藏夹、地址、回收站和浏览位置等）及拷卡、足迹、战果等附属记录，不包含缩略图缓存和 AI 模型。保留最近 \(DataBackup.keep) 份；恢复会替换当前记录，替换前先将当前数据库另存到本机 Application Support 的 Backups 目录，恢复后需要重新打开 SwiftCull。")
            }
            Section {
                if library.backup.cloudFolders.isEmpty {
                    Text("还没有云端备份的文件夹。在侧栏右键文件夹选择「备份到 iCloud」。")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(library.backup.cloudFolders, id: \.folder) { record in
                        cloudFolderRow(record)
                    }
                }
            } header: {
                Text("云端文件夹")
            } footer: {
                Text("显示所有已建立备份的文件夹及其状态。删除会移除该文件夹在备份位置中的全部副本和备份记录；也可以选择保留云端文件仅取消跟踪。原片文件夹不会被修改。")
            }
            if let message = library.backup.message {
                Section {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }

    private func cloudFolderRow(_ record: FolderBackupRecord) -> some View {
        let folder = URL(filePath: record.folder, directoryHint: .isDirectory)
        let backup = library.backup
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(folder.lastPathComponent)
                    .lineLimit(1).truncationMode(.middle)
                    .help(record.folder)
                Text(backup.displayStatus(for: record))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(record.photosDirectory)
            }
            Spacer(minLength: 8)
            if let directory = backup.backedUpDirectory(for: folder),
               FileManager.default.fileExists(atPath: directory.path) {
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([directory])
                }
            }
            Button("删除…", role: .destructive) {
                deleteBackupCandidate = folder
            }
        }
    }

    private func isKeptOnlyBackup(_ folder: URL) -> Bool {
        library.backup.cloudFolders.first { $0.folder == folder.standardizedFileURL.path }?.keptOnly == true
    }

    private var lastDataBackupText: String {
        guard let latest = library.backup.dataSnapshots.first else { return "还没有备份" }
        return latest.date.formatted(date: .abbreviated, time: .shortened)
    }

    private var aboutTab: some View {
        Form {
            Section("关于 SwiftCull") {
                HStack(alignment: .center, spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 72, height: 72)
                        .accessibilityLabel("SwiftCull 应用图标")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("SwiftCull — 让筛选更快，让摄影更有迹可循。")
                            .font(.headline)
                        Text("Less culling. More photography.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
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
    private var semanticDownloadStatus: some View {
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
                Text(library.semantic.state == .ready
                     ? "模型已下载并在本机运行"
                     : "模型已下载")
                    .foregroundStyle(.secondary)
                Spacer()
                Text(installedSizeText)
                    .monospacedDigit().foregroundStyle(.secondary)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
                HStack {
                    Spacer()
                    if library.semantic.hasInstalledFiles {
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
                Image(systemName: "arrow.up.right")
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


}
