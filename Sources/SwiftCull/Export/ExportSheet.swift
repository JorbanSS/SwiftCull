import SwiftUI

struct ExportSheet: View {
    enum Scope: String, CaseIterable {
        case marked = "已选照片"
        case all = "当前图库全部照片"
        case rated = "按星级筛选"
        case current = "当前照片"
    }

    let library: Library
    @Environment(\.dismiss) private var dismiss
    @ViewState private var scope: Scope
    @ViewState private var stars = 3
    @ViewState private var format = PhotoExporter.Format.originals
    @ViewState private var destination: URL?
    @ViewState private var done = 0
    @ViewState private var total = 0
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var report: PhotoExporter.Report?
    @ViewState private var isAirDrop = false
    @ViewState private var error: String?

    init(library: Library) {
        self.library = library
        _scope = ViewState(initialValue: library.marked.isEmpty ? .all : .marked)
    }

    private var selection: [Photo] {
        switch scope {
        case .all: library.photos
        case .marked: library.photos.filter { library.marked.contains($0.id) }
        case .current: library.selected.map { [$0] } ?? []
        case .rated: library.photos.filter { (library.ratings[$0.id] ?? 0) >= stars }
        }
    }

    private var canExport: Bool {
        let photos = selection
        if photos.isEmpty || (scope == .rated && library.readingRatings) { return false }
        return format != .raw || photos.contains { $0.rawSource != nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("批量导出").font(.title2.bold())
            if let report {
                result(report)
            } else if library.exporting {
                ProgressView(value: Double(done), total: Double(max(1, total))) {
                    Text(isAirDrop ? "正在准备隔空投送 \(done) / \(total) 张" : "正在导出 \(done) / \(total) 张")
                        .monospacedDigit()
                }
            } else {
                options
            }
            HStack {
                Spacer()
                if report != nil {
                    if let destination, !isAirDrop {
                        Button("在访达中显示") { NSWorkspace.shared.open(destination) }
                    }
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                } else if library.exporting {
                    Button("停止导出") { job?.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("隔空投送…", action: startAirDrop)
                        .help("按所选范围和格式导出后打开隔空投送")
                        .disabled(!canExport)
                    Button("选择位置并导出…", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canExport)
                }
            }
        }
        .padding(24).frame(width: 468)
        .interactiveDismissDisabled(library.exporting)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("导出范围", selection: $scope) {
                ForEach(Scope.allCases, id: \.self) { option in
                    Text(option.rawValue).tag(option).disabled(option == .marked && library.marked.isEmpty)
                }
            }
            if scope == .rated {
                Picker("最低星级", selection: $stars) {
                    ForEach(1...5, id: \.self) { value in Text("\(value) 星").tag(value) }
                }
                if library.readingRatings { Text("正在读取星级…").foregroundStyle(.secondary) }
            }
            Picker("文件格式", selection: $format) {
                ForEach(PhotoExporter.Format.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Divider()
            let photos = selection
            let rawCount = photos.count(where: { $0.rawSource != nil })
            Text("共 \(photos.count) 张，含 \(rawCount) 份 RAW 原件").font(.headline)
            Text(format.description + " 同名文件会自动编号。")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if format.requiresRaw && format != .raw && rawCount < photos.count {
                Text("其中 \(photos.count - rawCount) 张没有 RAW，只导出图像文件。")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error { Text(error).foregroundStyle(.red) }
        }
    }

    private func result(_ report: PhotoExporter.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(resultTitle(report)).font(.headline)
            if isAirDrop && report.cancelled {
                Text("已停止导出，没有发送文件。")
            } else if isAirDrop && report.files == 0 {
                Text("没有可隔空投送的文件。")
            } else if isAirDrop {
                Text("已准备 \(report.files) 个文件。")
            } else {
                Text("成功导出 \(report.completed) 张照片，共 \(report.files) 个文件。")
            }
            if let error { Text(error).foregroundStyle(.red) }
            if report.missingRaw > 0 { Text("\(report.missingRaw) 张照片缺少 RAW 原件。").foregroundStyle(.secondary) }
            if !report.failures.isEmpty {
                Text("\(report.failures.count) 张导出失败").foregroundStyle(.red)
                ScrollView { Text(report.failures.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 128)
            }
        }
    }

    private func resultTitle(_ report: PhotoExporter.Report) -> String {
        if report.cancelled {
            return isAirDrop ? "已停止，未打开隔空投送" : "已停止，保留已导出的文件。"
        }
        if isAirDrop {
            if report.files == 0 { return "没有可隔空投送的文件" }
            return "未能打开隔空投送"
        }
        return "导出结束"
    }

    private func start() {
        guard canExport else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        isAirDrop = false
        error = nil
        destination = folder
        let photos = selection
        total = photos.count
        library.exporting = true
        job = Task {
            report = await PhotoExporter.run(photos, format: format, destination: folder) { done = $0 }
            library.exporting = false
            job = nil
        }
    }

    private func startAirDrop() {
        guard canExport else { return }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "SwiftCull-AirDrop-\(UUID().uuidString)",
                                                        directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            self.error = "无法创建临时导出目录：\(error.localizedDescription)"
            return
        }
        isAirDrop = true
        error = nil
        destination = nil
        let photos = selection
        total = photos.count
        done = 0
        library.exporting = true
        job = Task {
            let result = await PhotoExporter.run(photos, format: format, destination: folder) { done = $0 }
            job = nil
            guard !result.cancelled, result.files > 0 else {
                library.exporting = false
                report = result
                try? fm.removeItem(at: folder)
                return
            }
            let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: [.skipsHiddenFiles]))?
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending } ?? []
            guard !files.isEmpty else {
                library.exporting = false
                report = result
                error = "没有可隔空投送的文件。"
                try? fm.removeItem(at: folder)
                return
            }
            dismiss()
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                library.exporting = false
                if AirDropSharer.shared.share(files, cleanup: folder) {
                    if !result.failures.isEmpty {
                        library.issue = "\(result.failures.count) 张照片未能准备隔空投送。\n"
                            + result.failures.prefix(3).joined(separator: "\n")
                    }
                } else {
                    library.issue = "无法打开隔空投送，请确认已开启 Wi-Fi 和蓝牙。"
                }
            }
        }
    }
}
