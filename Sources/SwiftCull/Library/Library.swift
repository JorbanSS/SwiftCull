import AppKit
import Observation
import SwiftUI

@Observable @MainActor
final class Library {
    private(set) var workspace = Workspace()
    private(set) var storage = StorageIndex()
    private(set) var marked = Set<URL>()
    private(set) var selecting = false
    private(set) var readingRatings = false
    @ObservationIgnored private var anchor: Int?
    var showExport = false
    var exporting = false
    private(set) var unavailable: Set<URL> = []
    private let sessionFile: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    private(set) var photos: [Photo] = []
    private(set) var discarded: [Photo] = []
    private(set) var index = 0
    private(set) var inBin = false
    private(set) var importing = false
    private(set) var moving = false
    private(set) var pending: [URL: Int] = [:]
    private(set) var ratings: [URL: Int] = [:]
    private(set) var cache: PreviewCache
    private(set) var deletion = 0
    var issue: String?
    var showInspector = true
    var showFilmstrip = true
    @ObservationIgnored private var lastPosition = 0
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var savedIndices: [URL: Int] = [:]
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var written: Set<URL> = []

    init(sessionFile: URL = Workspace.file, disk: DiskCache = DiskCache()) {
        self.sessionFile = sessionFile
        cache = PreviewCache(disk: disk)
    }

    var folders: [Workspace.Folder] { workspace.folders }
    var title: String {
        if inBin { return "回收站" }
        if let active = workspace.active { return active.lastPathComponent }
        if folders.count > 1 { return "全部照片" }
        return folders.first?.url.lastPathComponent ?? "SwiftCull"
    }
    var currentOffline: Bool { workspace.sources.contains { unavailable.contains($0.id) } }
    var items: [Photo] { inBin ? discarded : photos }
    var selected: Photo? { items.indices.contains(index) ? items[index] : nil }
    var busy: Bool { moving || exporting || !pending.isEmpty }
    var canExport: Bool { canImport && !inBin && selected != nil }
    var canImport: Bool { !importing && !busy }
    var canMove: Bool {
        guard let selected else { return false }
        return !moving && !importing && !exporting && pending[selected.id] == nil
    }
    var canRate: Bool { selected != nil && !inBin && !moving && !importing && !exporting }

    func chooseFolder() {
        guard canImport else { return }
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.prompt = "导入"
        dialog.message = "选择一个或多个照片文件夹"
        let toggle = NSButton(checkboxWithTitle: "同时导入子文件夹", target: nil, action: nil)
        toggle.state = UserDefaults.standard.bool(forKey: "recursive") ? .on : .off
        toggle.sizeToFit()
        dialog.accessoryView = toggle
        dialog.isAccessoryViewDisclosed = true
        if dialog.runModal() == .OK, !dialog.urls.isEmpty {
            let recursive = toggle.state == .on
            UserDefaults.standard.set(recursive, forKey: "recursive")
            open(dialog.urls, recursive: recursive)
        }
    }

    func start(arguments: [String]) {
        guard !started else { return }
        started = true
        do { workspace = try Workspace.read(from: sessionFile) }
        catch {
            issue = "无法读取图库记录。\n\(error.localizedDescription)"
            return
        }
        let urls = arguments.indices.compactMap { i -> URL? in
            guard arguments[i] == "--folder", arguments.indices.contains(i + 1) else { return nil }
            return URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        }
        if !urls.isEmpty { open(urls, recursive: arguments.contains("--recursive")) }
        else if !folders.isEmpty { refresh() }
    }

    func open(_ url: URL, recursive: Bool) {
        open([url], recursive: recursive)
    }

    func open(_ urls: [URL], recursive: Bool) {
        guard canImport, !urls.isEmpty else { return }
        workspace.add(urls, recursive: recursive)
        refresh()
    }

    func browse(_ folder: Workspace.Folder?) {
        guard canImport else { return }
        workspace.active = folder?.id
        refresh()
    }

    func remove(_ folder: Workspace.Folder) {
        guard canImport else { return }
        workspace.remove(folder)
        unavailable.remove(folder.id)
        refresh()
    }

    func refresh() {
        guard canImport else { return }
        importing = true
        readTask?.cancel()
        cache.focus([])
        save()
        let sources = workspace.folders
        let active = workspace.active
        endSelection()
        let resume = workspace.position
        Task {
            defer { importing = false }
            do {
                let catalog = try await Task.detached(priority: .userInitiated) {
                    try Catalog.scan(sources, active: active)
                }.value
                unavailable.subtract(sources.map(\.id))
                unavailable.formUnion(catalog.unavailable)
                cache = PreviewCache(disk: cache.disk)
                storage = catalog.storage
                photos = catalog.photos
                discarded = catalog.discarded
                savedIndices = [:]
                ratings = [:]
                written = []
                lastPosition = restoredIndex(resume.photo, fallback: resume.index, in: photos)
                inBin = resume.inBin && !discarded.isEmpty
                let position = inBin ? restoredIndex(resume.discarded, fallback: resume.binIndex, in: discarded) : lastPosition
                // Keep the original cursor if a drive is temporarily disconnected.
                select(position, remember: false)
                if !currentOffline && !sources.isEmpty { rememberSelection() }
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                loadRatings(photos + discarded)
            } catch { issue = error.localizedDescription }
        }
    }

    private func restoredIndex(_ url: URL?, fallback: Int, in items: [Photo]) -> Int {
        if let url, let i = items.firstIndex(where: { $0.id == url }) { return i }
        return max(0, min(fallback, items.count - 1))
    }

    private func rememberSelection() {
        let normal = inBin ? lastPosition : index
        var position = workspace.position
        position.index = normal
        position.photo = photos.indices.contains(normal) ? photos[normal].id : nil
        position.inBin = inBin
        if inBin {
            position.discarded = selected?.id
            position.binIndex = index
        }
        workspace.position = position
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.save()
        }
    }

    func save() {
        saveTask?.cancel()
        saveTask = nil
        do { try workspace.save(to: sessionFile) }
        catch { issue = "无法保存图库记录。\n\(error.localizedDescription)" }
    }

    func finish() {
        if saveTask != nil { save() }
        cache.disk.flush()
    }

    private func loadRatings(_ all: [Photo]) {
        readingRatings = true
        readTask = Task {
            defer { if !Task.isCancelled { readingRatings = false } }
            for start in stride(from: 0, to: all.count, by: 96) {
                guard !Task.isCancelled else { return }
                let urls = all[start..<min(start + 96, all.count)].map(\.preview)
                do {
                    let batch = try await Task.detached(priority: .utility) { try RatingStore.read(urls) }.value
                    guard !Task.isCancelled else { return }
                    for (url, value) in batch where !written.contains(url) { ratings[url] = value }
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                    return
                }
            }
        }
    }

    func select(_ position: Int, remember: Bool = true) {
        guard !importing || remember == false else { return }
        index = max(0, min(items.count - 1, position))
        let nearby: [URL] = [0, 1, -1, 2, -2].compactMap { distance in
            let i = index + distance
            return items.indices.contains(i) ? items[i].id : nil
        }
        cache.focus(nearby)
        if remember { rememberSelection() }
    }

    func toggleBin() {
        guard !moving, !importing, !exporting else { return }
        endSelection()
        if !inBin { lastPosition = index }
        inBin.toggle()
        select(inBin ? 0 : lastPosition)
    }

    func rate(_ stars: Int) {
        guard canRate, let photo = selected, (0...5).contains(stars) else { return }
        pending[photo.id] = stars
        guard writer == nil else { return }
        writer = Task {
            while let (url, value) = pending.first {
                guard let item = photos.first(where: { $0.id == url }) else {
                    pending[url] = nil
                    continue
                }
                do {
                    let size = try await Task.detached(priority: .userInitiated) {
                        try RatingStore.write(value, to: item)
                        return StorageIndex.size(of: item)
                    }.value
                    storage.resize(item, bytes: size)
                    ratings[url] = value
                    written.insert(url)
                } catch {
                    issue = "\(item.name) 星级写入失败。\n\(error.localizedDescription)"
                }
                if pending[url] == value { pending[url] = nil }
            }
            writer = nil
        }
    }

    func discard(animate: Bool) {
        guard canMove, !inBin, let photo = selected else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let moved = try await Task.detached { try RecycleBin.discard(photo) }.value
                guard let i = photos.firstIndex(of: photo) else { return }
                let position = index
                if animate && position == i { deletion += 1 }
                savedIndices[moved.id] = i
                photos.remove(at: i)
                anchor = nil
                marked.remove(photo.id)
                storage.move(photo, to: moved, restoring: false)
                discarded.insert(moved, at: 0)
                transferRating(from: photo, to: moved)
                select(position > i ? position - 1 : position)
            } catch { issue = error.localizedDescription }
        }
    }

    func restore(_ photo: Photo) {
        guard !moving, !importing, !exporting, discarded.contains(photo) else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let original = try await Task.detached { try RecycleBin.restore(photo) }.value
                discarded.removeAll { $0 == photo }
                let slot = min(savedIndices.removeValue(forKey: photo.id) ?? photos.count, photos.count)
                photos.insert(original, at: slot)
                storage.move(photo, to: original, restoring: true)
                transferRating(from: photo, to: original)
                lastPosition = slot
                select(inBin ? index : slot)
            } catch { issue = error.localizedDescription }
        }
    }

    private func transferRating(from old: Photo, to new: Photo) {
        if let stars = ratings.removeValue(forKey: old.id) {
            ratings[new.id] = stars
            written.insert(new.id)
        } else {
            let currentCache = cache
            Task {
                let result = try? await Task.detached { try RatingStore.read([new.id]) }.value
                if cache === currentCache, ratings[new.id] == nil { ratings[new.id] = result?[new.id] }
            }
        }
    }

    func pick(_ position: Int, modifiers: NSEvent.ModifierFlags) {
        guard !inBin, !importing, photos.indices.contains(position) else { select(position); return }
        if modifiers.contains(.shift) {
            selecting = true
            let start = anchor ?? index
            anchor = start
            let range = min(start, position)...max(start, position)
            if !modifiers.contains(.command) { marked.removeAll() }
            marked.formUnion(photos[range].map(\.id))
        } else if selecting || modifiers.contains(.command) {
            if !selecting && modifiers.contains(.command), let current = selected, current.id != photos[position].id {
                marked.insert(current.id)
            }
            selecting = true
            let url = photos[position].id
            if !marked.insert(url).inserted { marked.remove(url) }
            anchor = position
        } else {
            anchor = position
        }
        select(position)
    }

    func beginSelection(all: Bool = false) {
        guard !inBin, !photos.isEmpty else { return }
        selecting = true
        anchor = index
        marked = all ? Set(photos.map(\.id)) : []
    }

    func endSelection() {
        selecting = false
        anchor = nil
        marked.removeAll()
    }

    func setKeywords(_ keywords: [String], for photo: Photo) {
        guard !inBin else { return }
        if workspace.keywords == nil { workspace.keywords = [:] }
        workspace.keywords?[photo.id.path] = keywords.isEmpty ? nil : keywords
        save()
    }

    func reveal() {
        if let selected { NSWorkspace.shared.activateFileViewerSelecting(selected.files) }
    }
}
