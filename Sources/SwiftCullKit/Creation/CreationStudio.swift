import AppKit
import Observation
import UniformTypeIdentifiers

actor StudioPreview {
    private var cache: [URL: (PhotoTransform, Int, StudioAsset)] = [:]
    private var renderer: WallRenderer?

    func prepare(_ p: CreationProject) throws -> [URL: StudioAsset] {
        let urls = Set(p.photos.map(\.url))
        cache = cache.filter { urls.contains($0.key) }
        let edge = max(240, min(1680, Int(3100 / sqrt(Double(max(p.photos.count, 1))))))
        var assets: [StudioAsset] = []
        for (i, item) in p.photos.enumerated() {
            try Task.checkCancellation()
            let size = i == 0 && (p.kind == .postcard || p.grid == .feature) ? 1440 : p.kind == .postcard ? 240 : edge
            if let (transform, pixels, asset) = cache[item.url], transform == item.transform, pixels >= size, pixels <= size * 2 {
                assets.append(asset)
            } else {
                let asset = try autoreleasepool { try StudioAsset.read(item, edge: size) }
                cache[item.url] = (item.transform, size, asset)
                assets.append(asset)
            }
        }
        try Task.checkCancellation()
        if assets.isEmpty { assets = StudioSamples.images }
        if p.kind == .postcard { assets = Array(assets.prefix(1)) }
        renderer = WallRenderer(p, assets: assets)
        return cache.mapValues { $0.2 }
    }

    func frame(_ time: Double, playing: Bool) throws -> CGImage? {
        try renderer?.image(longEdge: playing ? 960 : 1680, progress: time)
    }

    @concurrent static func collect(_ urls: [URL]) async throws -> [URL] {
        var files: [URL] = [], result: [URL] = []
        for url in urls where url.isFileURL {
            if try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                result += try Catalog.scan(url, recursive: true).photos.map(\.id)
            } else { files.append(url) }
        }
        for folder in Set(files.map { $0.deletingLastPathComponent() }).sorted(by: { $0.path < $1.path }) {
            result += Photo.grouped(files.filter { $0.deletingLastPathComponent() == folder }).map(\.id)
        }
        guard !result.isEmpty else { throw FileIssue("没有找到支持的照片。") }
        return result
    }
}

@MainActor @Observable
final class CreationStudio {
    enum Section: String, CaseIterable { case layout = "版式", style = "风格", motion = "动效" }
    enum Sort: String, CaseIterable {
        case random = "随机排列", date = "拍摄时间", seasons = "四季流转", month = "月份", hour = "昼夜交替",
             cold = "冷色到暖色", warm = "暖色到冷色", light = "明亮到暗沉", dark = "暗沉到明亮", hue = "彩虹渐变"
    }
    var editing = false
    var section = Section.layout
    var inspector = true
    var project = CreationProject(.year) {
        didSet {
            guard oldValue != project else { return }
            if !restoring {
                let now = ContinuousClock.now
                if oldValue.photos.map(\.id) != project.photos.map(\.id) || now - lastChange > .milliseconds(350) || undoStack.isEmpty {
                    undoStack.append(oldValue)
                    if undoStack.count > 60 { undoStack.removeFirst() }
                }
                lastChange = now
                redoStack.removeAll()
            }
            playing = false
            time = 1
            ready = false
            result = nil
        }
    }
    private var lastChange = ContinuousClock.now
    private var restoring = false
    private var drafts: [CreationKind: CreationProject] = [:]
    private var undoStack: [CreationProject] = []
    private var redoStack: [CreationProject] = []
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }
    var selection: URL?
    var thumbnails: [URL: StudioAsset] = [:]
    var layout: WallLayout?
    var image: CGImage?
    var time = 1.0
    var playing = false
    var ready = false
    var loading = false
    var issue: String?
    var result: URL?
    var savedToPhotos = false
    var exportTask: Task<Void, Never>?
    let preview = StudioPreview()

    func enter(_ kind: CreationKind, library: Library, includeLibrary: Bool = true) {
        if editing { leave() }
        restoring = true
        project = drafts[kind] ?? CreationProject(kind)
        restoring = false
        undoStack.removeAll(); redoStack.removeAll()
        if includeLibrary, drafts[kind] == nil, !library.inBin {
            let items = library.exportPhotos
            if !items.isEmpty && items.count <= StudioAsset.limit {
                add(items, library: library)
                if kind == .postcard, let focus = library.selected?.id { promote(focus) }
            } else if let photo = library.selected, kind == .postcard { add([photo], library: library) }
        }
        selection = nil
        section = .layout
        image = nil
        time = 1
        editing = true
    }

    func leave() {
        drafts[project.kind] = project
        playing = false
        editing = false
    }

    func hasDraft(_ kind: CreationKind) -> Bool { drafts[kind]?.photos.isEmpty == false }

    func undo() {
        guard let value = undoStack.popLast() else { return }
        redoStack.append(project)
        restoring = true; project = value; restoring = false
    }
    func redo() {
        guard let value = redoStack.popLast() else { return }
        undoStack.append(project)
        restoring = true; project = value; restoring = false
    }

    func refresh() async {
        let snapshot = project
        ready = false
        do {
            try await Task.sleep(for: .milliseconds(45))
            let assets = try await preview.prepare(snapshot)
            let frame = try await preview.frame(1, playing: false)
            try Task.checkCancellation()
            layout = assets.isEmpty ? nil : WallLayout(snapshot, assets: snapshot.photos.compactMap { assets[$0.url] })
            thumbnails = assets
            image = frame
            ready = true
        } catch {
            if !Task.isCancelled { image = nil; thumbnails = [:]; issue = error.localizedDescription }
        }
    }

    func play() async {
        guard ready else { return }
        let start = ContinuousClock.now
        if playing && time >= 1 { time = 0 }
        let initial = time
        repeat {
            if playing {
                let duration = (ContinuousClock.now - start).components
                let elapsed = Double(duration.attoseconds) / 1e18 + Double(duration.seconds)
                time = min(1, initial + elapsed / Double(project.seconds))
            }
            do {
                let frame = try await preview.frame(time, playing: playing && time < 1)
                try Task.checkCancellation()
                image = frame
                if time == 1 { playing = false }
                if playing { try await Task.sleep(for: .milliseconds(24)) }
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription; playing = false }
                return
            }
        } while playing && !Task.isCancelled
    }

    func choosePhotos(library: Library, replacing: URL? = nil) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseDirectories = replacing == nil
        panel.allowsMultipleSelection = replacing == nil
        guard panel.runModal() == .OK else { return }
        receive(panel.urls, library: library, replacing: replacing)
    }

    func receive(_ urls: [URL], library: Library, replacing: URL? = nil) {
        guard !loading, exportTask == nil else { return }
        if !editing { enter(.year, library: library, includeLibrary: false) }
        loading = true
        Task {
            defer { loading = false }
            do {
                let files = try await StudioPreview.collect(urls)
                if let replacing, let i = project.photos.firstIndex(where: { $0.url == replacing }), let url = files.first {
                    guard !project.photos.contains(where: { $0.url == url }) else { throw FileIssue("这张照片已在作品中。") }
                    let photo = Photo(preview: url)
                    project.photos[i] = WallPhoto(url: url, transform: library.transform(for: photo))
                    selection = url
                } else { add(files.map { Photo(preview: $0) }, library: library) }
            } catch { issue = error.localizedDescription }
        }
    }

    func add(_ items: [Photo], library: Library) {
        if items.contains(where: \.isPhotoLibraryAsset) {
            Task { @MainActor [weak self] in
                guard let self else { return }
                let files = await library.materialize(items)
                guard !Task.isCancelled else { return }
                self.addResolved(files.map { Photo(preview: $0) }, library: library)
            }
            return
        }
        addResolved(items, library: library)
    }

    private func addResolved(_ items: [Photo], library: Library) {
        var ids = Set(project.photos.map(\.url))
        let added = items.filter { ids.insert($0.id).inserted }
        guard ids.count <= StudioAsset.limit else { issue = "每个作品最多使用 \(StudioAsset.limit) 张照片。可在导出页多选或筛选后再加入。"; return }
        project.photos += added.map { WallPhoto(url: $0.id, transform: library.transform(for: $0)) }
    }

    func exchange(_ a: URL, _ b: URL) {
        guard let i = project.photos.firstIndex(where: { $0.url == a }), let j = project.photos.firstIndex(where: { $0.url == b }),
              !project.photos[i].locked, !project.photos[j].locked else { return }
        project.photos.swapAt(i, j)
    }

    func promote(_ url: URL) {
        guard let first = project.photos.first?.url else { return }
        exchange(first, url)
    }

    func sort(_ mode: Sort) {
        let calendar = Calendar.current
        func key(_ photo: WallPhoto) -> Double {
            guard let item = thumbnails[photo.url] else { return 0 }
            let date = item.date ?? .distantPast
            return switch mode {
            case .random: 0
            case .date: date.timeIntervalSinceReferenceDate
            case .seasons: Double((calendar.component(.month, from: date) + 9) % 12)
            case .month: Double(calendar.component(.month, from: date))
            case .hour: Double((calendar.component(.hour, from: date) + 19) % 24)
            case .cold: Double(item.warmth)
            case .warm: Double(-item.warmth)
            case .light: Double(-item.brightness)
            case .dark: Double(item.brightness)
            case .hue: Double(NSColor(cgColor: .studio(item.color))?.usingColorSpace(.deviceRGB)?.hueComponent ?? 0)
            }
        }
        let movable = project.photos.filter { !$0.locked }
        var items = (mode == .random ? movable.shuffled() : movable.sorted { key($0) < key($1) }).makeIterator()
        project.photos = project.photos.map { $0.locked ? $0 : items.next() ?? $0 }
    }

    func chooseMusic() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK { project.music = panel.url }
    }

    func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = project.kind.rawValue + ".swiftcull.json"
        panel.message = "工程引用本机照片和音乐，请保留原文件。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try JSONEncoder().encode(project).write(to: url, options: .atomic) }
        catch { issue = error.localizedDescription }
    }

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let value = try JSONDecoder().decode(CreationProject.self, from: Data(contentsOf: url))
            try value.validate()
            if editing { leave() }
            undoStack = drafts[value.kind].map { [$0] } ?? []
            redoStack.removeAll()
            restoring = true; project = value; restoring = false
            image = nil; selection = nil; section = .layout; editing = true
        } catch { issue = error.localizedDescription }
    }

    enum Destination { case disk, photos, share }

    func export(_ format: CreationExport.Format, library: Library, batch: Bool = false, target: Destination = .disk) {
        guard exportTask == nil, ready, !project.photos.isEmpty else { return }
        let url: URL
        let temporary: URL?
        if target != .disk {
            let prefix = target == .share ? "SwiftCull-Share-" : "SwiftCull-Live-"
            let folder = FileManager.default.temporaryDirectory.appending(path: prefix + UUID().uuidString, directoryHint: .isDirectory)
            temporary = folder
            let name = project.kind.rawValue
            url = format == .live ? folder.appending(path: name, directoryHint: .isDirectory)
                : folder.appending(path: name + "." + (format.type.preferredFilenameExtension ?? ""))
        } else if batch || format == .live {
            temporary = nil
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = batch ? "导出三套排版" : "导出实况照片"
            if !batch { panel.message = "将创建包含配对 JPEG 和 MOV 的文件夹，请保留两个文件。" }
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            url = folder.appending(path: "\(project.kind.rawValue)-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
        } else {
            temporary = nil
            let panel = NSSavePanel()
            panel.allowedContentTypes = [format.type]
            panel.nameFieldStringValue = project.kind.rawValue + "." + (format.type.preferredFilenameExtension ?? "")
            guard panel.runModal() == .OK, let file = panel.url else { return }
            url = file
        }
        playing = false
        result = nil; savedToPhotos = false
        library.exporting = true
        library.activity.begin(.creationExport, "导出作品", total: 100, progressText: "0%")
        library.activity.setCancelHandler(.creationExport) { [weak self] in self?.exportTask?.cancel() }
        let snapshot = project
        exportTask = Task {
            var sharing = false
            defer {
                if let temporary, !sharing { try? FileManager.default.removeItem(at: temporary) }
                library.exporting = false
                exportTask = nil
                library.activity.finish(.creationExport)
                library.activity.setCancelHandler(.creationExport, nil)
            }
            do {
                if target == .photos { try await LivePhotoExport.requestAccess() }
                try Task.checkCancellation()
                if let temporary { try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false) }
                if batch {
                    try await CreationExport.writeVariants(snapshot, format: format, to: url) {
                        self.updateExportProgress($0, library: library)
                    }
                } else {
                    try await CreationExport.write(snapshot, format: format, to: url) {
                        self.updateExportProgress($0, library: library)
                    }
                }
                let pair = LivePhotoExport(folder: url, name: snapshot.kind.rawValue)
                switch target {
                case .disk: result = url
                case .photos:
                    try Task.checkCancellation()
                    try await pair.saveToPhotos()
                    savedToPhotos = true
                case .share:
                    try Task.checkCancellation()
                    let files = format == .live ? pair.files : [url]
                    guard let temporary, ShareService.shared.present(files, cleanup: temporary) else {
                        throw FileIssue("无法打开分享面板，请稍后重试。")
                    }
                    sharing = true
                }
            } catch is CancellationError {} catch { issue = error.localizedDescription }
        }
    }

    private func updateExportProgress(_ fraction: Double, library: Library) {
        let percent = Int((min(1, max(0, fraction)) * 100).rounded())
        library.activity.update(.creationExport, done: percent, progressText: "\(percent)%")
    }
}
