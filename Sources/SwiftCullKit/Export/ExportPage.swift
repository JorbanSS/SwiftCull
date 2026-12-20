import SwiftUI

struct ExportSheet: View {
    let library: Library
    let photos: [Photo]
    @Bindable var config: ExportOptions
    @Environment(\.dismiss) private var dismiss
    @FocusState private var editing: Bool
    @ViewState private var compareMark = false
    @AppStorage("exportFormat") private var format = PhotoExporter.Format.jpeg
    @AppStorage("redactExport") private var redact = false
    @ViewState private var destination: URL?
    @ViewState private var done = 0
    @ViewState private var total = 0
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var report: PhotoExporter.Report?
    @ViewState private var isShare = false
    @ViewState private var error: String?

    private struct Request: Equatable {
        let id: URL
        let format: PhotoExporter.Format
        let options: ImageEncoder.Options
        let transform: PhotoTransform
        let metadata: WatermarkContext?
    }

    private struct Batch: Equatable {
        let photos: [Photo]
        let sizes: [URL: Int64]
        let needsRAW: Bool
    }
    @ViewState private var pair: ImageEncoder.Comparison?
    @ViewState private var previewPhotoID: URL?
    @ViewState private var rendered: Request?
    @ViewState private var original: CGImage?
    @ViewState private var previewError: String?
    @ViewState private var rawBytes: Int64?
    @ViewState private var sourceSize: Int64 = 0
    @ViewState private var bytes: Int64 = 0
    @ViewState private var rawCount = 0
    @ViewState private var namingDate: (url: URL, date: Date?)?

    private var settings: ImageEncoder.Options {
        ImageEncoder.Options(quality: Int(config.quality), limitKB: config.bySize && format.lossy ? config.limit : nil,
                             watermark: format.converts ? config.watermark : Watermark(), redact: redact)
    }

    private var canExport: Bool {
        guard !library.busy, !photos.isEmpty,
              (!redact || format.supportsRedaction), settings.watermark.valid else { return false }
        if format.lossy && config.bySize && !(1...1_000_000).contains(config.limit) { return false }
        return format != .raw || photos.contains { $0.rawSource != nil }
    }

    var body: some View {
        VStack(spacing: 0) {
            if let report {
                result(report).padding(24).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else if library.exporting {
                JobStatus(job: JobProgress(title: isShare ? "准备分享" : "导出照片", done: done, total: total),
                          progressText: "\(done.formatted()) / \(total.formatted()) 张") {
                    Button("停止导出", systemImage: "stop.fill") { job?.cancel() }
                        .labelStyle(.iconOnly)
                        .help("停止导出")
                        .keyboardShortcut(.cancelAction)
                }
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                editor
            }
            Divider()
            footer.padding(14)
        }
        .frame(width: 1080, height: 740)
        .interactiveDismissDisabled(library.exporting)
        .onChange(of: library.exporting) { _, exporting in if exporting { editing = false } }
        .onChange(of: editing) { _, active in library.editingExport = active }
        .onDisappear { library.editingExport = false }
    }

    private var editor: some View {
        let sample = photos.first { $0.id == previewPhotoID }
            ?? photos.first { $0.id == library.selected?.id }
            ?? photos.first
        let request = sample.map { photo in
            let capture = library.captures[photo.id] ?? library.captures[photo.preview]
            let metadata = capture.map { WatermarkContext(capture: $0, filename: photo.name) }
            return Request(id: photo.id, format: format, options: settings,
                           transform: library.transform(for: photo), metadata: metadata)
        }
        let namingExample: String? = {
            guard config.naming.enabled, let sample else { return nil }
            let date = namingDate?.url == sample.preview ? namingDate?.date : nil
            let metadata = FileNaming.Metadata(capture: library.captures[sample.id], fallbackDate: date)
            return config.naming.filename(for: sample.preview, metadata: metadata, sequence: 1)
        }()
        let batch = Batch(photos: photos, sizes: library.storage.sizes, needsRAW: format.requiresRaw)
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                previewPane(request, sample: sample)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !photos.isEmpty {
                    Divider()
                    ExportThumbnailStrip(library: library, photos: photos, selectedID: sample?.id) { photo in
                        previewPhotoID = photo.id
                    }
                }
            }
            .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
            .clipped()
            Divider()
            ExportSettingsView(format: $format, redact: $redact, config: config, editing: $editing,
                               photosCount: photos.count, rawCount: rawCount, totalBytes: bytes,
                               estimateText: estimate(request, count: photos.count),
                               namingExample: namingExample, pair: pair, prepared: rendered == request,
                               sourceSize: sourceSize, error: error)
                .frame(width: 340)
                .frame(maxHeight: .infinity)
        }
        .task(id: config.naming.enabled ? sample?.preview : nil) {
            guard config.naming.enabled, let url = sample?.preview else { return }
            let date = await BackgroundTask.perform(priority: .utility) {
                try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            }
            guard !Task.isCancelled else { return }
            namingDate = (url, date)
        }
        .task(id: request) {
            guard let sample, let request else { pair = nil; original = nil; rendered = nil; return }
            await update(sample, request)
        }
        .onChange(of: previewPhotoID) {
            compareMark = false
        }
        .task(id: batch) {
            rawBytes = nil
            do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
            let totals = await Self.totals(batch)
            guard !Task.isCancelled else { return }
            bytes = totals.bytes
            rawCount = totals.count
            rawBytes = totals.raw
        }
    }

    @concurrent
    private static func totals(_ batch: Batch) async -> (bytes: Int64, count: Int, raw: Int64?) {
        var bytes: Int64 = 0, rawBytes: Int64 = 0
        var count = 0
        for photo in batch.photos {
            if Task.isCancelled { break }
            bytes += batch.sizes[photo.id] ?? 0
            if let raw = photo.rawSource {
                count += 1
                if batch.needsRAW { rawBytes += StorageIndex.size(of: Photo(preview: raw)) }
            }
        }
        return (bytes, count, batch.needsRAW ? rawBytes : nil)
    }

    private func update(_ photo: Photo, _ request: Request) async {
        previewError = nil
        if rendered == request && (pair != nil || original != nil) { return }
        if rendered?.id != photo.id { pair = nil; original = nil }
        do {
            try await Task.sleep(for: .milliseconds(160))
            if let limit = request.options.limitKB, !(1...1_000_000).contains(limit) {
                throw FileIssue("请输入 1 到 1,000,000 KB 的上限。")
            }
            if request.format.converts {
                let result = try await ImageEncoder.compare(photo, transform: request.transform,
                                                            format: request.format,
                                                            options: previewOptions(request.options),
                                                            metadata: request.metadata)
                try Task.checkCancellation()
                pair = result
                original = nil
            } else {
                let url = request.format == .raw ? photo.rawSource : photo.preview
                guard let url else { throw FileIssue("这张照片没有 RAW 原件") }
                let frame = await library.cache.preview(url)
                try Task.checkCancellation()
                guard let image = frame?.image else { throw FileIssue("无法显示此原件") }
                original = image
                pair = nil
            }
            sourceSize = StorageIndex.size(of: Photo(preview: photo.preview))
            rendered = request
        } catch {
            if !Task.isCancelled { previewError = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func previewPane(_ request: Request?, sample: Photo?) -> some View {
        Group {
            if let request {
                preview(request, sample: sample)
            } else {
                ContentUnavailableView("没有可导出的照片", systemImage: "photo")
            }
        }
        .overlay(alignment: .topLeading) {
            if let sample {
                Text(sample.name)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .shadow(color: .black.opacity(0.85), radius: 2, x: 0, y: 1)
                    .shadow(color: .black.opacity(0.45), radius: 7, x: 0, y: 2)
                    .padding(16)
                    .allowsHitTesting(false)
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if let sample, !usesComparison {
                previewBar(sample)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 10)
            }
        }
    }

    /// True when the preview shows ComparisonView, which hosts the counter/compare controls in its own glass row.
    private var usesComparison: Bool {
        format.converts && pair != nil && !(settings.watermark.kind != .off && !compareMark)
    }

    private func previewBar(_ sample: Photo) -> some View {
        let position = (photos.firstIndex { $0.id == sample.id } ?? 0) + 1
        return HStack(alignment: .center, spacing: 10) {
            GlassBarSurface {
                Text("第 \(position) / \(photos.count) 张")
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .frame(minHeight: 32)
                    .accessibilityLabel("第 \(position) 张，共 \(photos.count) 张")
            }
            if settings.watermark.kind != .off && settings.watermark.valid {
                GlassBarSurface {
                    GlassBarTextButton(title: compareMark ? "看水印" : "对比",
                                       systemImage: "rectangle.split.2x1",
                                       isActive: compareMark) {
                        compareMark.toggle()
                    }
                    .help("对比原图与导出效果")
                }
            }
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .contain)
    }

    private func preview(_ request: Request, sample: Photo?) -> some View {
        ZStack {
            Color(white: 0.095)
            if let previewError {
                Text(previewError).foregroundStyle(.white).padding()
            } else {
                if format.converts, let pair {
                    if request.options.watermark.kind != .off && !compareMark {
                        Image(decorative: pair.after, scale: 1).resizable().scaledToFit()
                    } else {
                        ComparisonView(pair: pair,
                                       accessory: sample.map { AnyView(previewBar($0)) })
                            .id(request.id)
                    }
                } else if let original {
                    Image(decorative: original, scale: 1).resizable().scaledToFit()
                }
                if rendered != request {
                    ProgressView().padding().background(.regularMaterial, in: .rect(cornerRadius: 10))
                }
            }
        }
    }

    private func previewOptions(_ options: ImageEncoder.Options) -> ImageEncoder.Options {
        var value = options
        if value.watermark.kind != .off && !value.watermark.valid { value.watermark = Watermark() }
        return value
    }

    private func size(_ value: Int64) -> String {
        value.formatted(.byteCount(style: .file))
    }

    private func estimate(_ request: Request?, count: Int) -> String {
        guard let request else { return "—" }
        if format == .originals { return size(bytes) }
        if format == .raw { return rawBytes.map(size) ?? "计算中" }
        guard rendered == request, let pair, !format.requiresRaw || rawBytes != nil else { return "—" }
        let estimate = Int64(pair.bytes) * Int64(count) + (format.requiresRaw ? rawBytes ?? 0 : 0)
        return (count > 1 ? "约 " : "") + size(estimate)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let error, report == nil {
                Text(error).font(.caption).foregroundStyle(.red).lineLimit(2)
            }
            Spacer()
            if let report {
                if let destination, !isShare, !report.cancelled, report.files > 0 {
                    Button("打开输出文件夹") { NSWorkspace.shared.open(destination) }
                }
                Button("完成") { dismiss() }.keyboardShortcut(.defaultAction)
            } else if !library.exporting {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("分享…", systemImage: "square.and.arrow.up", action: startShare)
                    .help("按当前设置分享").disabled(!canExport)
                Button("下载 \(photos.count) 张…", systemImage: "arrow.down.circle", action: start)
                    .help("选择文件夹并下载 \(photos.count) 张照片").disabled(!canExport)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func result(_ report: PhotoExporter.Report) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(resultTitle(report)).font(.headline)
            if isShare && report.cancelled {
                Text("已停止导出，没有发送文件。")
            } else if isShare && report.files == 0 {
                Text("没有可分享的文件。")
            } else if isShare {
                Text("已准备 \(report.files) 个文件。")
            } else {
                Text("成功导出 \(report.completed) 张照片，共 \(report.files) 个文件。")
            }
            if let error { Text(error).foregroundStyle(.red) }
            if report.files > 0 {
                Text("导出总大小 \(report.bytes.formatted(.byteCount(style: .file)))")
            }
            if report.missingRaw > 0 { Text("\(report.missingRaw) 张照片缺少 RAW 原件。").foregroundStyle(.secondary) }
            if !report.failures.isEmpty {
                Text("\(report.failures.count) 张导出失败").foregroundStyle(.red)
                ScrollView { Text(report.failures.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 128)
            }
        }
    }

    private func resultTitle(_ report: PhotoExporter.Report) -> String {
        if report.cancelled {
            return isShare ? "已停止，未打开分享面板" : "已停止，保留已导出的文件。"
        }
        if isShare {
            if report.files == 0 { return "没有可分享的文件" }
            return "未能打开分享面板"
        }
        return "导出结束"
    }

    private func start() {
        guard canExport else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "下载"
        FolderPanelMemory.configure(panel)
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        FolderPanelMemory.remember(folder)
        isShare = false
        error = nil
        destination = folder
        total = photos.count
        done = 0
        pair = nil
        original = nil
        library.exporting = true
        job = Task {
            let result = await PhotoExporter.run(photos, format: format, destination: folder,
                                              transforms: library.workspace.transforms ?? [:], options: settings,
                                              naming: config.naming, captures: library.captures) { done = $0 }
            if !result.cancelled, result.completed > 0 {
                library.recordExport(originalBytes: result.sourceBytes, exportedBytes: result.bytes,
                                     photos: result.completed, destination: folder.path)
                library.recordExported(result.completedPhotos)
            }
            library.exporting = false
            report = result
            job = nil
        }
    }

    private func startShare() {
        guard canExport else { return }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: "SwiftCull-Share-\(UUID().uuidString)",
                                                        directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            self.error = "无法创建临时导出目录：\(error.localizedDescription)"
            return
        }
        isShare = true
        error = nil
        destination = nil
        total = photos.count
        done = 0
        pair = nil
        original = nil
        library.exporting = true
        job = Task {
            let result = await PhotoExporter.run(photos, format: format, destination: folder,
                                              transforms: library.workspace.transforms ?? [:], options: settings,
                                              naming: config.naming, captures: library.captures) { done = $0 }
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
                error = "没有可分享的文件。"
                try? fm.removeItem(at: folder)
                return
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(120))
                library.exporting = false
                let started = ShareService.shared.present(files, cleanup: folder) { [weak library = self.library] in
                    library?.recordExport(originalBytes: result.sourceBytes, exportedBytes: result.bytes,
                                          photos: result.completed, destination: "分享")
                    library?.recordExported(result.completedPhotos)
                }
                if started {
                    if !result.failures.isEmpty {
                        library.issue = "\(result.failures.count) 张照片未能准备分享。\n"
                            + result.failures.prefix(3).joined(separator: "\n")
                    }
                } else {
                    library.issue = "无法打开分享面板。"
                }
            }
        }
    }

}
