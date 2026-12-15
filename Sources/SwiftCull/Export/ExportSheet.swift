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

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("批量导出").font(.title2.bold())
            if let report {
                result(report)
            } else if library.exporting {
                ProgressView(value: Double(done), total: Double(max(1, total))) {
                    Text("正在导出 \(done) / \(total) 张").monospacedDigit()
                }
            } else {
                options
            }
            HStack {
                Spacer()
                if report != nil {
                    Button("在访达中显示") { if let destination { NSWorkspace.shared.open(destination) } }
                    Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
                } else if library.exporting {
                    Button("停止导出") { job?.cancel() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("选择位置并导出…", action: start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection.isEmpty || (scope == .rated && library.readingRatings) ||
                                  (format == .raw && !selection.contains { $0.rawSource != nil }))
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
        }
    }

    private func result(_ report: PhotoExporter.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(report.cancelled ? "已停止，保留已导出的文件。" : "导出结束").font(.headline)
            Text("成功导出 \(report.completed) 张照片，共 \(report.files) 个文件。")
            if report.missingRaw > 0 { Text("\(report.missingRaw) 张照片缺少 RAW 原件。").foregroundStyle(.secondary) }
            if !report.failures.isEmpty {
                Text("\(report.failures.count) 张导出失败").foregroundStyle(.red)
                ScrollView { Text(report.failures.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 128)
            }
        }
    }

    private func start() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "导出"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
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
}
