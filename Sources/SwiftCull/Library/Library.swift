import AppKit
import Observation
import SwiftUI

struct AddressRequest: Identifiable, Sendable {
    let id = UUID()
    let photos: [Photo]
}

@Observable @MainActor
final class Library {
    private(set) var workspace = Workspace()
    private(set) var storage = StorageIndex()
    private(set) var marked = Set<URL>()
    private(set) var selecting = false
    private(set) var readingRatings = false
    @ObservationIgnored private var anchor: Int?
    let card = CardTransfer()
    var showCard = false
    var scanProgress: JobProgress?
    var cacheProgress: JobProgress?
    var metadataProgress: JobProgress?
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    var editingExport = false
    var exportOptions = ExportOptions()
    var addressRequest: AddressRequest?
    var exporting = false
    private(set) var unavailable: Set<URL> = []
    private let sessionFile: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    private(set) var photos: [Photo] = []
    private(set) var discarded: [Photo] = []
    private(set) var index = 0
    private(set) var inBin = false
    private(set) var importing = false
    @ObservationIgnored private var fileRevision = 0
    private(set) var moving = false
    private(set) var addressWriting = false
    private(set) var previewRevision = 0
    private(set) var pending: [URL: Int] = [:]
    private(set) var ratings: [URL: Int] = [:]
    private(set) var cache: PreviewCache
    private(set) var deletion = 0
    private(set) var departing: URL?
    enum Mode { case grid, preview, quick }
    var mode = Mode.preview {
        didSet {
            guard mode != oldValue else { return }
            quickFinished = false
            decision = nil
            if mode != .quick { quickHintPhoto = nil }
            if !grid { select(index, remember: false) }
            if mode == .quick { activateQuickHintIfNeeded() }
        }
    }
    var grid: Bool {
        get { mode == .grid }
        set { mode = newValue ? .grid : .preview }
    }
    var quick: Bool { mode == .quick && !inBin }
    enum Decision { case discard, keep }
    var quickFinished = false
    var decision: Decision?
    private(set) var quickHintPhoto: URL?
    @ObservationIgnored private var quickHintShown = false

    private func activateQuickHintIfNeeded() {
        guard mode == .quick, !inBin, !quickHintShown else { return }
        quickHintShown = true
        quickHintPhoto = selected?.id
    }
    func requestDecision(_ action: Decision, animate: Bool) {
        guard canMove, !inBin else { return }
        if quick {
            // A second key press commits the outgoing card instead of restarting its animation.
            if decision == .discard, action == .discard {
                discard(animate: false)
                guard canMove else { return }
            }
            decision = action
        } else if action == .discard {
            discard(animate: grid && animate)
        }
    }

    private(set) var cameras = Set<String>()
    private(set) var lenses = Set<String>()
    private(set) var days = Set<String>()

    var exportPhotos: [Photo] {
        selecting ? items.filter { marked.contains($0.id) } : items
    }

    func transform(for photo: Photo) -> PhotoTransform {
        workspace.transforms?[photo.id.path] ?? PhotoTransform()
    }

    func transformCurrent(_ action: PhotoTransform.Action) {
        guard canRate, let selected else { return }
        var value = transform(for: selected)
        value.apply(action)
        if workspace.transforms == nil { workspace.transforms = [:] }
        workspace.transforms?[selected.id.path] = value == PhotoTransform() ? nil : value
        rememberSelection()
    }

    private(set) var captures: [URL: PhotoFilter.Capture] = [:]
    private var filtered: [Photo] = []
    var filter = PhotoFilter() {
        didSet {
            guard oldValue != filter, oldValue.active || filter.active else { return }
            let previous = oldValue.active ? filtered : source
            let id = previous.indices.contains(index) ? previous[index].id : nil
            endSelection()
            rebuild(keeping: id, fallback: 0)
        }
    }
    var deleteCandidate: Photo?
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
        card.onCopySuccess = { [weak self] url in
            self?.addCopiedFolder(url)
        }
    }

    func addCopiedFolder(_ url: URL) {
        let folder = URL(filePath: url.path, directoryHint: .isDirectory)
        guard !folders.contains(where: { $0.id == folder }) else { return }
        let previousActive = workspace.active
        let previousPosition = workspace.position
        workspace.add([folder], recursive: false)
        workspace.active = previousActive
        workspace.position = previousPosition
        save()
        let sources = workspace.folders
        let generation = scanGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let catalog = try await Task.detached(priority: .utility) {
                    try Catalog.scan(sources)
                }.value
                while self.importing { try? await Task.sleep(for: .milliseconds(40)) }
                guard generation == self.scanGeneration,
                      self.folders.contains(where: { $0.id == folder }) else { return }
                let existing = Set(self.photos.map(\.id))
                let added = catalog.photos.filter { !existing.contains($0.id) }
                self.storage = catalog.storage
                self.discarded = catalog.discarded
                self.unavailable = catalog.unavailable
                self.photos.append(contentsOf: added)
                self.refreshOptions()
                if !added.isEmpty {
                    self.loadRatings(added)
                    self.warmCache(added)
                }
            } catch {
                self.issue = error.localizedDescription
            }
        }
    }

    var folders: [Workspace.Folder] { workspace.folders }
    var title: String {
        if inBin { return "回收站" }
        if let active = workspace.active { return active.lastPathComponent }
        if folders.count > 1 { return "全部照片" }
        return folders.first?.url.lastPathComponent ?? "SwiftCull"
    }
    var currentOffline: Bool { workspace.sources.contains { unavailable.contains($0.id) } }
    var source: [Photo] { inBin ? discarded : photos }
    var items: [Photo] { filter.active ? filtered : source }

    private func rebuild(keeping id: URL?, fallback: Int) {
        if filter.active {
            filtered = source.filter {
                filter.matches(captures[$0.id], stars: pending[$0.id] ?? ratings[$0.id])
            }
            marked.formIntersection(filtered.map(\.id))
        } else {
            filtered = []
        }
        anchor = nil
        select(restoredIndex(id, fallback: fallback, in: items), remember: false)
    }

    private func updateMatches() {
        if filter.active { rebuild(keeping: selected?.id, fallback: index) }
    }

    var selected: Photo? { items.indices.contains(index) ? items[index] : nil }
    var busy: Bool { moving || addressWriting || exporting || !pending.isEmpty }
    var canExport: Bool {
        !busy && !inBin && selected != nil && (!selecting || !marked.isEmpty)
            && !(filter.active && readingRatings)
    }
    // Importing runs in the background. Adding, browsing or removing can restart the scan.
    var canImport: Bool { !busy && !exporting }
    var canMove: Bool {
        guard !quickFinished, let selected else { return false }
        return canDiscard(selected)
    }
    func canDiscard(_ photo: Photo) -> Bool {
        (!moving || drainingTrash) && !addressWriting && !exporting && pending[photo.id] == nil
    }
    var canDeletePermanently: Bool {
        inBin && selected != nil && !moving && !addressWriting && !importing && !exporting
    }
    var canRate: Bool { !quickFinished && selected != nil && !inBin && !moving && !addressWriting && !exporting }
    var addressTargets: [Photo] {
        guard !inBin else { return [] }
        if selecting { return photos.filter { marked.contains($0.id) } }
        return selected.map { [$0] } ?? []
    }

    func address(for photo: Photo) -> PhotoAddress? {
        workspace.addresses?[photo.id.path]
    }

    func requestAddress(for photos: [Photo]) {
        guard !photos.isEmpty else { return }
        addressRequest = AddressRequest(photos: photos)
    }

    func setAddress(_ address: PhotoAddress?, for photos: [Photo]) async throws {
        guard !photos.isEmpty else { return }
        if let address, address.formatted.isEmpty { throw FileIssue("地址不能为空。") }
        guard !inBin else { throw FileIssue("回收站中的照片不能修改地址。") }
        guard !moving, !addressWriting, !importing, !exporting else {
            throw FileIssue("正在处理其他操作，请稍后再试。")
        }
        addressWriting = true
        defer { addressWriting = false }
        var values = workspace.addresses ?? [:]
        var failures: [String] = []
        var changed = false
        for photo in photos {
            do {
                let size = try await Task.detached(priority: .userInitiated) {
                    try PhotoAddressStore.write(address, to: photo)
                    return StorageIndex.size(of: photo)
                }.value
                storage.resize(photo, bytes: size)
                if let address {
                    values[photo.id.path] = address
                } else {
                    values.removeValue(forKey: photo.id.path)
                }
                cache.invalidatePreview(photo.id)
                changed = true
            } catch {
                failures.append("\(photo.name)：\(error.localizedDescription)")
            }
        }
        if changed {
            workspace.addresses = values.isEmpty ? nil : values
            save()
            previewRevision += 1
            select(index, remember: false)
        }
        if !failures.isEmpty {
            let prefix = failures.count == photos.count ? "地址未能写入原始照片。" : "部分地址未能写入原始照片。"
            throw FileIssue(prefix + "\n" + failures.prefix(4).joined(separator: "\n"))
        }
    }

    func removeAddress(for photo: Photo) {
        Task {
            do { try await setAddress(nil, for: [photo]) }
            catch { issue = error.localizedDescription }
        }
    }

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
        guard !busy, !exporting else { return }
        workspace.active = folder?.id
        workspace.position.inBin = false
        refresh()
    }

    func browseBin() {
        guard !busy, !exporting else { return }
        // The folder list reports the combined trash usage of all imported folders.
        if workspace.active == nil {
            if !inBin { toggleBin() }
            return
        }
        workspace.active = nil
        workspace.position.inBin = true
        refresh()
    }

    func remove(_ folder: Workspace.Folder) {
        guard !busy, !exporting else { return }
        let nested = workspace.folders.contains { $0.id != folder.id && $0.recursive && folder.id.pathComponents.starts(with: $0.id.pathComponents) }
        if nested { workspace.exclude(folder.id) } else { workspace.remove(folder) }
        unavailable.remove(folder.id)
        refresh()
    }

    func refresh() {
        guard !busy, !exporting else { return }
        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        importing = true
        warmTask?.cancel()
        cacheProgress = nil
        scanProgress = JobProgress(title: "扫描文件夹")
        save()
        let sources = workspace.folders
        let active = workspace.active
        let excluded = workspace.excluded ?? []
        let resume = workspace.position
        let previous = selected?.id
        scanTask = Task {
            defer {
                if generation == self.scanGeneration {
                    importing = false
                    scanProgress = nil
                    scanTask = nil
                }
            }
            do {
                var catalog: Catalog
                // Never replace a live library with a snapshot taken before a rating or trash write.
                while true {
                    try Task.checkCancellation()
                    let revision = fileRevision
                    let worker = Task.detached(priority: .utility) { [self] in
                        try Catalog.scan(sources, active: active, excluded: excluded) { count in
                            Task { @MainActor in
                                if self.importing && self.scanGeneration == generation {
                                    self.scanProgress = JobProgress(title: "扫描文件夹", detail: "已扫描 \(count) 个目录")
                                }
                            }
                        }
                    }
                    catalog = try await withTaskCancellationHandler {
                        try await worker.value
                    } onCancel: {
                        worker.cancel()
                    }
                    try Task.checkCancellation()
                    while busy {
                        try await Task.sleep(for: .milliseconds(40))
                        try Task.checkCancellation()
                    }
                    if revision == fileRevision { break }
                }
                guard generation == scanGeneration else { return }
                let navigated = previous != selected?.id ? selected?.id : nil
                readTask?.cancel()
                cache.focus([])
                endSelection()
                unavailable.subtract(sources.map(\.id))
                unavailable.formUnion(catalog.unavailable)
                cache = PreviewCache(disk: cache.disk)
                storage = catalog.storage
                filter = PhotoFilter()
                captures = [:]
                cameras = []
                lenses = []
                days = []
                photos = catalog.photos
                discarded = catalog.discarded
                savedIndices = [:]
                ratings = [:]
                written = []
                lastPosition = restoredIndex(resume.photo, fallback: resume.index, in: photos)
                inBin = resume.inBin
                let position = inBin ? restoredIndex(resume.discarded, fallback: resume.binIndex, in: discarded) : lastPosition
                // Keep the original cursor if a drive is temporarily disconnected.
                select(restoredIndex(navigated, fallback: position, in: items), remember: false)
                importing = false
                if !currentOffline && !sources.isEmpty { rememberSelection() }
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                loadRatings(photos + discarded)
                warmCache(photos)
            } catch is CancellationError {
                return
            } catch {
                if generation == scanGeneration { issue = error.localizedDescription }
            }
        }
    }

    private func restoredIndex(_ url: URL?, fallback: Int, in items: [Photo]) -> Int {
        if let url, let i = items.firstIndex(where: { $0.id == url }) { return i }
        return max(0, min(fallback, items.count - 1))
    }

    private func rememberSelection() {
        guard !importing else { return }
        var current = index
        if filter.active {
            guard let id = selected?.id, let original = source.firstIndex(where: { $0.id == id }) else { return }
            current = original
        }
        let normal = inBin ? lastPosition : current
        var position = workspace.position
        position.index = normal
        position.photo = photos.indices.contains(normal) ? photos[normal].id : nil
        position.inBin = inBin
        if inBin {
            position.discarded = selected?.id
            position.binIndex = current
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

    private func warmCache(_ batch: [Photo]) {
        guard !batch.isEmpty else { return }
        let disk = cache.disk
        let total = batch.count * 2
        cacheProgress = JobProgress(title: "生成缩略图", total: total)
        warmTask = Task(priority: .utility) {
            var done = 0
            for kind in [DiskCache.Kind.thumbnails, .previews] {
                for photo in batch {
                    guard !Task.isCancelled else { return }
                    await disk.warm(photo.id, kind: kind)
                    guard !Task.isCancelled else { return }
                    done += 1
                    if done % 8 == 0 || done == batch.count {
                        cacheProgress = JobProgress(title: kind == .thumbnails ? "生成缩略图" : "生成预览", done: done, total: total)
                    }
                }
            }
            cacheProgress = nil
        }
    }

    func finish() {
        scanTask?.cancel()
        warmTask?.cancel()
        readTask?.cancel()
        card.finish()
        if saveTask != nil { save() }
        cache.disk.flush()
    }

    private func refreshOptions() {
        let values = source.compactMap { captures[$0.id] }
        cameras = Set(values.map(\.camera))
        lenses = Set(values.map(\.lens))
        days = Set(values.map(\.day))
        if let camera = filter.camera { cameras.insert(camera) }
        if let lens = filter.lens { lenses.insert(lens) }
        days.formUnion(filter.dates)
    }

    private func loadRatings(_ all: [Photo]) {
        readingRatings = true
        metadataProgress = JobProgress(title: "读取拍摄信息", total: all.count)
        readTask = Task {
            defer {
                if !Task.isCancelled {
                    refreshOptions()
                    readingRatings = false
                    metadataProgress = nil
                }
            }
            for start in stride(from: 0, to: all.count, by: 96) {
                guard !Task.isCancelled else { return }
                let urls = all[start..<min(start + 96, all.count)].map(\.preview)
                do {
                    let batch = try await Task.detached(priority: .utility) { try RatingStore.readBatch(urls) }.value
                    guard !Task.isCancelled else { return }
                    metadataProgress = JobProgress(title: "读取拍摄信息", done: start + urls.count, total: all.count)
                    captures.merge(batch.captures) { _, new in new }
                    for (url, value) in batch.ratings where !written.contains(url) { ratings[url] = value }
                    updateMatches()
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                    return
                }
            }
        }
    }

    func select(_ position: Int, remember: Bool = true) {
        quickFinished = false
        decision = nil
        let previous = selected?.id
        index = max(0, min(items.count - 1, position))
        if previous != selected?.id { quickHintPhoto = nil }
        let nearby: [URL] = [0, 1, -1, 2, -2].compactMap { distance in
            let i = index + distance
            return items.indices.contains(i) ? items[i].id : nil
        }
        if !grid { cache.focus(nearby) }
        if remember && !importing { rememberSelection() }
    }

    func toggleBin() {
        guard !moving, !addressWriting, !importing, !exporting else { return }
        endSelection()
        filter = PhotoFilter()
        if !inBin { lastPosition = index }
        inBin.toggle()
        refreshOptions()
        select(inBin ? 0 : lastPosition)
        if mode == .quick && !inBin { activateQuickHintIfNeeded() }
    }

    func rate(_ stars: Int) {
        guard canRate, let photo = selected, (0...5).contains(stars) else { return }
        pending[photo.id] = stars
        if filter.rating != nil { updateMatches() }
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
                    fileRevision &+= 1
                    storage.resize(item, bytes: size)
                    ratings[url] = value
                    written.insert(url)
                } catch {
                    issue = "\(item.name) 星级写入失败。\n\(error.localizedDescription)"
                }
                if pending[url] == value { pending[url] = nil }
                if filter.rating != nil { updateMatches() }
            }
            writer = nil
        }
    }

    private func animateRemoval(_ photo: Photo, enabled: Bool) async {
        guard enabled else { return }
        deletion += 1
        withAnimation(.easeIn(duration: 0.2)) { departing = photo.id }
        try? await Task.sleep(for: .milliseconds(210))
        departing = nil
    }

    private struct Removal {
        let photo: Photo
        let slot: Int
        let marked: Bool
    }
    @ObservationIgnored private var removals: [Removal] = []
    private var drainingTrash = false

    func discard(animate: Bool) {
        guard canMove, !inBin, let photo = selected else { return }
        let slot = filter.active ? photos.firstIndex(of: photo) : index
        guard let slot else { return }
        let lastQuickPhoto = quick && index + 1 == items.count
        removals.append(Removal(photo: photo, slot: slot, marked: marked.remove(photo.id) != nil))
        anchor = nil
        if animate { deletion += 1 }
        withAnimation(animate ? .easeOut(duration: 0.14) : nil) {
            photos.remove(at: slot)
            if filter.active { filtered.remove(at: index) }
            select(index, remember: false)
        }
        quickFinished = lastQuickPhoto && !items.isEmpty
        guard !drainingTrash else { return }
        drainingTrash = true
        moving = true
        Task { await drainRemovals() }
    }

    private func drainRemovals() async {
        defer {
            drainingTrash = false
            moving = false
            refreshOptions()
            rememberSelection()
        }
        while let removal = removals.first {
            let photo = removal.photo
            do {
                let moved = try await Task.detached(priority: .userInitiated) { try RecycleBin.discard(photo) }.value
                removals.removeFirst()
                savedIndices[moved.id] = removal.slot
                fileRevision &+= 1
                storage.move(photo, to: moved, restoring: false)
                discarded.insert(moved, at: 0)
                moveAddress(from: photo.id, to: moved.id)
                transferRating(from: photo, to: moved)
            } catch {
                // Undo uncommitted removals in reverse so their original offsets remain valid.
                for entry in removals.reversed() {
                    photos.insert(entry.photo, at: entry.slot)
                    if selecting && entry.marked { marked.insert(entry.photo.id) }
                }
                removals.removeAll()
                rebuild(keeping: photo.id, fallback: index)
                issue = "\(photo.name) 移入回收站失败，已停止后续删除。\n\(error.localizedDescription)"
                return
            }
        }
    }

    func restore(_ photo: Photo) {
        guard !moving, !addressWriting, !importing, !exporting, discarded.contains(photo) else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let original = try await Task.detached { try RecycleBin.restore(photo) }.value
                let current = selected?.id
                discarded.removeAll { $0 == photo }
                let slot = min(savedIndices.removeValue(forKey: photo.id) ?? photos.count, photos.count)
                photos.insert(original, at: slot)
                storage.move(photo, to: original, restoring: true)
                moveAddress(from: photo.id, to: original.id)
                transferRating(from: photo, to: original)
                lastPosition = slot
                refreshOptions()
                rebuild(keeping: inBin ? current : original.id, fallback: inBin ? index : slot)
                rememberSelection()
            } catch { issue = error.localizedDescription }
        }
    }

    func requestDeletePermanently(_ photo: Photo? = nil) {
        guard inBin, let photo = photo ?? selected, discarded.contains(photo) else { return }
        deleteCandidate = photo
    }

    func deletePermanently(_ photo: Photo, animate: Bool = false) {
        guard inBin, !moving, !addressWriting, !importing, !exporting, discarded.contains(photo) else { return }
        deleteCandidate = nil
        moving = true
        Task {
            defer { moving = false }
            do {
                try await Task.detached { try RecycleBin.delete(photo) }.value
                await animateRemoval(photo, enabled: animate)
                let current = selected?.id
                workspace.transforms?[photo.id.path] = nil
                captures[photo.id] = nil
                discarded.removeAll { $0 == photo }
                savedIndices.removeValue(forKey: photo.id)
                ratings.removeValue(forKey: photo.id)
                storage.remove(photo, discarded: true)
                if var addresses = workspace.addresses, addresses.removeValue(forKey: photo.id.path) != nil {
                    workspace.addresses = addresses.isEmpty ? nil : addresses
                    save()
                }
                refreshOptions()
                rebuild(keeping: current, fallback: index)
                rememberSelection()
            } catch { issue = error.localizedDescription }
        }
    }

    private func transferRating(from old: Photo, to new: Photo) {
        if let edit = workspace.transforms?.removeValue(forKey: old.id.path) {
            workspace.transforms?[new.id.path] = edit
        }
        captures[new.id] = captures.removeValue(forKey: old.id)
        if let stars = ratings.removeValue(forKey: old.id) {
            ratings[new.id] = stars
            written.insert(new.id)
        } else {
            let currentCache = cache
            Task {
                let result = try? await Task.detached { try RatingStore.readBatch([new.id]) }.value
                if cache === currentCache, ratings[new.id] == nil {
                    ratings[new.id] = result?.ratings[new.id]
                    captures[new.id] = result?.captures[new.id]
                    updateMatches()
                }
            }
        }
    }

    private func moveAddress(from old: URL, to new: URL) {
        guard var addresses = workspace.addresses, let address = addresses.removeValue(forKey: old.path) else { return }
        addresses[new.path] = address
        workspace.addresses = addresses.isEmpty ? nil : addresses
        save()
    }

    func pick(_ position: Int, modifiers: NSEvent.ModifierFlags) {
        guard !inBin, items.indices.contains(position) else { select(position); return }
        if modifiers.contains(.shift) {
            selecting = true
            let start = anchor ?? index
            anchor = start
            let range = min(start, position)...max(start, position)
            if !modifiers.contains(.command) { marked.removeAll() }
            marked.formUnion(items[range].map(\.id))
        } else if selecting || modifiers.contains(.command) {
            if !selecting && modifiers.contains(.command), let current = selected, current.id != items[position].id {
                marked.insert(current.id)
            }
            selecting = true
            let url = items[position].id
            if !marked.insert(url).inserted { marked.remove(url) }
            anchor = position
        } else {
            anchor = position
        }
        select(position)
    }

    func beginSelection(all: Bool = false) {
        guard !inBin, !items.isEmpty else { return }
        selecting = true
        anchor = index
        marked = all ? Set(items.map(\.id)) : []
    }

    func endSelection() {
        selecting = false
        anchor = nil
        marked.removeAll()
    }
}
