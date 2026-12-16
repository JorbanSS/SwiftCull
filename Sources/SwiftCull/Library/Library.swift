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
    /// All non-discarded photos across every imported folder, used for cross-folder visual search.
    private(set) var allPhotos: [Photo] = []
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
            let keep = selected?.id
            let changed = updateBurstVisibility()
            if changed {
                rebuild(keeping: keep, fallback: index)
            } else if !grid {
                select(index, remember: false)
            }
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
        selecting ? currentResults.filter { marked.contains($0.id) } : currentResults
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
            guard oldValue != filter, oldValue.active || filter.active || searchActive else { return }
            let previous = (oldValue.active || searchActive) ? filtered : source
            let id = previous.indices.contains(index) ? previous[index].id : nil
            endSelection()
            rebuild(keeping: id, fallback: 0)
        }
    }
    var deleteCandidate: Photo?
    var issue: String?
    var showInspector = true
    var showFilmstrip = true

    // MARK: Search and burst state
    @ObservationIgnored private let indexStore: SearchIndexStore
    let semantic: SemanticSearchManager
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var burstTask: Task<Void, Never>?
    @ObservationIgnored private var indexGeneration = 0
    private(set) var annotations: [URL: SearchAnnotation] = [:]
    private(set) var semanticVectors: [URL: [Float]] = [:]
    private(set) var parsedSearch: SearchQuery?
    private(set) var searchFallback = false
    private(set) var searchProgress: JobProgress?
    private(set) var searchIndexing = false
    private(set) var semanticQueryEncoding = false
    @ObservationIgnored private var semanticQuery: (text: String, vector: [Float])?
    @ObservationIgnored private var semanticQueryTask: Task<Void, Never>?
    private(set) var visualReference: Photo?
    private(set) var visualSearching = false
    private(set) var visualThreshold: Float = VisualSimilarity.absoluteFloor
    private(set) var visualResults: [Photo] = []
    private(set) var visualScores: [URL: Float] = [:]
    @ObservationIgnored private var visualReferenceVector: [Float]?
    @ObservationIgnored private var visualTask: Task<Void, Never>?
    private(set) var comparison: PhotoComparison?
    var comparing: Bool { comparison != nil }
    @ObservationIgnored private var lastSearchRebuild: ContinuousClock.Instant?
    var collapseBursts = (UserDefaults.standard.object(forKey: "collapseBursts") as? Bool ?? true) {
        didSet {
            guard oldValue != collapseBursts else { return }
            UserDefaults.standard.set(collapseBursts, forKey: "collapseBursts")
            let keep = selected?.id
            let changed = updateBurstVisibility()
            if changed { rebuild(keeping: keep, fallback: index) }
        }
    }
    private(set) var bursts: [URL: BurstGroup] = [:]
    private(set) var burstMembership: [URL: URL] = [:]
    private(set) var expandedBursts: Set<URL> = []
    private(set) var hiddenBursts: Set<URL> = []
    var searchQuery = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            if !searchQuery.isEmpty { clearVisualState() }
            parsedSearch = SearchQuery.parse(searchQuery)
            scheduleSemanticQuery()
            let keep = selected?.id
            rebuild(keeping: keep, fallback: 0)
        }
    }
    var searchActive: Bool { parsedSearch != nil || visualSearchActive }
    var visualSearchActive: Bool { visualReference != nil }
    var searchSummary: String { parsedSearch?.summaryText ?? "" }
    var semanticSearchEngaged: Bool { semanticQuery != nil }
    var currentResults: [Photo] { (filter.active || searchActive) ? filtered : source }
    var burstCollapseApplies: Bool {
        collapseBursts && !inBin && !filter.active && !searchActive && mode != .quick
    }
    @ObservationIgnored private var lastPosition = 0
    @ObservationIgnored private var readTask: Task<Void, Never>?
    @ObservationIgnored private var savedIndices: [URL: Int] = [:]
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var written: Set<URL> = []

    init(sessionFile: URL = Workspace.file, disk: DiskCache = DiskCache(),
         indexStore: SearchIndexStore = SearchIndexStore(),
         semantic: SemanticSearchManager = SemanticSearchManager()) {
        self.sessionFile = sessionFile
        self.indexStore = indexStore
        self.semantic = semantic
        cache = PreviewCache(disk: disk)
        card.onCopySuccess = { [weak self] url in
            self?.addCopiedFolder(url)
        }
        semantic.onAvailabilityChange = { [weak self] in
            self?.semanticAvailabilityChanged()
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
                self.allPhotos = catalog.allPhotos
                self.discarded = catalog.discarded
                self.unavailable = catalog.unavailable
                self.photos.append(contentsOf: added)
                self.refreshOptions()
                self.updateMatches()
                if !added.isEmpty {
                    self.loadRatings(added)
                    self.warmCache(added)
                    self.scheduleBurstUpdate()
                    self.startSearchIndex()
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
    var items: [Photo] {
        let base = (filter.active || searchActive) ? filtered : source
        guard !hiddenBursts.isEmpty else { return base }
        return base.filter { !hiddenBursts.contains($0.id) }
    }

    private func rebuild(keeping id: URL?, fallback: Int) {
        if filter.active || searchActive {
            filtered = matchingPhotos()
            marked.formIntersection(filtered.map(\.id))
        } else {
            filtered = []
        }
        if !searchActive { searchFallback = false }
        _ = updateBurstVisibility()
        anchor = nil
        select(restoredIndex(id, fallback: fallback, in: items), remember: false)
    }

    private func updateMatches() {
        if filter.active || searchActive { rebuild(keeping: selected?.id, fallback: index) }
    }

    private func matchingPhotos() -> [Photo] {
        let scoped = source
        if visualSearchActive {
            searchFallback = false
            guard filter.active else { return visualResults }
            return visualResults.filter {
                filter.matches(captures[$0.id], stars: pending[$0.id] ?? ratings[$0.id])
            }
        }
        guard searchActive, let query = parsedSearch else {
            searchFallback = false
            return scoped.filter {
                filter.matches(captures[$0.id], stars: pending[$0.id] ?? ratings[$0.id])
            }
        }
        struct Candidate {
            let slot: Int
            let photo: Photo
            let match: SearchMatch
            let semantic: Float?
        }
        let queryVector = semanticQuery?.vector
        var candidates: [Candidate] = []
        var topSemantic: Float = -.greatestFiniteMagnitude
        for (slot, photo) in scoped.enumerated() {
            let capture = captures[photo.id]
            let stars = pending[photo.id] ?? ratings[photo.id] ?? 0
            guard filter.matches(capture, stars: stars) else { continue }
            let match = SearchMatcher.evaluate(query, document: document(for: photo, capture: capture, stars: stars))
            guard match.constraintsOK else { continue }
            var semanticScore: Float?
            if let queryVector, let vector = semanticVectors[photo.id], vector.count == queryVector.count {
                let score = SemanticVectors.dot(queryVector, vector)
                semanticScore = score
                topSemantic = max(topSemantic, score)
            }
            candidates.append(Candidate(slot: slot, photo: photo, match: match, semantic: semanticScore))
        }
        let semanticEngaged = queryVector != nil && !query.semanticText.isEmpty
        let cutoff = queryVector == nil || topSemantic == -.greatestFiniteMagnitude
            ? nil : SemanticVectors.cutoff(top: topSemantic)
        var strict: [(slot: Int, score: Float, photo: Photo)] = []
        var partial: [(slot: Int, score: Float, photo: Photo)] = []
        for candidate in candidates {
            let semanticScore = candidate.semantic ?? 0
            let semanticHit = cutoff.map { semanticScore >= $0 } ?? false
            // With no lexical keywords, a semantic query should only return semantic hits;
            // date/rating-only queries keep returning every photo in the filtered range.
            let lexicalComplete = query.requirements.isEmpty ? !semanticEngaged : candidate.match.isComplete
            if lexicalComplete || semanticHit {
                let bonus: Float = semanticHit ? max(0, semanticScore) * 7 + 0.4 : 0
                strict.append((candidate.slot, candidate.match.score + bonus, candidate.photo))
            } else if candidate.match.isPartial {
                partial.append((candidate.slot, candidate.match.score, candidate.photo))
            }
        }
        let usePartial = strict.isEmpty && !partial.isEmpty && query.requirements.count > 1
        searchFallback = usePartial
        let chosen = usePartial ? partial : strict
        if query.requirements.isEmpty && !semanticEngaged { return chosen.map(\.photo) }
        return chosen.sorted {
            $0.score != $1.score ? $0.score > $1.score : $0.slot < $1.slot
        }.map(\.photo)
    }

    private func document(for photo: Photo, capture: PhotoFilter.Capture?, stars: Int) -> SearchDocument {
        let annotation = annotations[photo.id]
        let address = workspace.addresses?[photo.id.path]
        var metadata: [String] = []
        if let capture {
            metadata.append(capture.camera)
            metadata.append(capture.lens)
            metadata.append(capture.taken)
        }
        if let address {
            metadata.append(address.name)
            metadata.append(address.formatted)
        }
        let folder = photo.preview.deletingLastPathComponent().lastPathComponent
        var names = [photo.preview.lastPathComponent, folder]
        if let raw = photo.raw { names.append(raw.lastPathComponent) }
        return SearchDocument(name: names.joined(separator: " "),
                              metadata: metadata.joined(separator: " "),
                              ocr: annotation?.text ?? "",
                              day: capture?.day ?? "",
                              stars: stars,
                              labels: annotation?.labels ?? [:])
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
    func canRate(_ photo: Photo?) -> Bool {
        guard photo != nil else { return false }
        return !quickFinished && !inBin && !moving && !addressWriting && !exporting
    }
    var canRate: Bool { canRate(selected) }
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
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            else { select(index, remember: false) }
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
        Task { await semantic.prepare() }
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
        indexTask?.cancel()
        burstTask?.cancel()
        indexGeneration &+= 1
        searchIndexing = false
        searchProgress = nil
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
                searchQuery = ""
                captures = [:]
                cameras = []
                lenses = []
                days = []
                annotations = [:]
                semanticVectors = [:]
                semanticQueryTask?.cancel()
                semanticQueryTask = nil
                semanticQuery = nil
                semanticQueryEncoding = false
                clearVisualState()
                comparison = nil
                lastSearchRebuild = nil
                bursts = [:]
                burstMembership = [:]
                expandedBursts = []
                hiddenBursts = []
                searchFallback = false
                photos = catalog.photos
                allPhotos = catalog.allPhotos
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
                scheduleBurstUpdate()
                startSearchIndex()
            } catch is CancellationError {
                return
            } catch {
                if generation == scanGeneration { issue = error.localizedDescription }
            }
        }
    }

    private func restoredIndex(_ url: URL?, fallback: Int, in items: [Photo]) -> Int {
        if let url {
            if let i = items.firstIndex(where: { $0.id == url }) { return i }
            if let groupID = burstMembership[url], let group = bursts[groupID],
               let cover = group.members.first, let i = items.firstIndex(where: { $0.id == cover.id }) {
                return i
            }
        }
        return max(0, min(fallback, items.count - 1))
    }

    private func rememberSelection() {
        guard !importing else { return }
        var current = index
        if !inBin && (filter.active || searchActive || !hiddenBursts.isEmpty) {
            guard let id = selected?.id, let original = photos.firstIndex(where: { $0.id == id }) else { return }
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
        indexTask?.cancel()
        burstTask?.cancel()
        semanticQueryTask?.cancel()
        visualTask?.cancel()
        visualTask = nil
        indexGeneration &+= 1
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
                    scheduleBurstUpdate()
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
        clearVisualState()
        comparison = nil
        searchQuery = ""
        if !inBin { lastPosition = index }
        inBin.toggle()
        refreshOptions()
        _ = updateBurstVisibility()
        scheduleBurstUpdate()
        select(inBin ? 0 : lastPosition)
        if mode == .quick && !inBin { activateQuickHintIfNeeded() }
    }

    func rate(_ stars: Int) {
        guard let photo = selected else { return }
        rate(stars, for: photo)
    }

    func rate(_ stars: Int, for photo: Photo) {
        guard canRate(photo), (0...5).contains(stars) else { return }
        pending[photo.id] = stars
        if filter.rating != nil || searchActive { updateMatches() }
        guard writer == nil else { return }
        writer = Task {
            while let (url, value) = pending.first {
                guard let item = photos.first(where: { $0.id == url })
                    ?? allPhotos.first(where: { $0.id == url }) else {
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
                if filter.rating != nil || searchActive { updateMatches() }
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
        let slot: Int?
        let allSlot: Int?
        let marked: Bool
    }
    @ObservationIgnored private var removals: [Removal] = []
    private var drainingTrash = false

    func discard(animate: Bool) {
        guard let photo = selected else { return }
        discard(photo: photo, animate: animate)
    }

    func discard(photo: Photo, animate: Bool = false) {
        guard canDiscard(photo), !inBin else { return }
        let slot = photos.firstIndex(of: photo)
        let allSlot = allPhotos.firstIndex(of: photo)
        guard slot != nil || allSlot != nil else { return }
        let wasSelected = selected?.id == photo.id
        let lastQuickPhoto = quick && wasSelected && index + 1 == items.count
        let nextID = wasSelected && items.indices.contains(index + 1)
            ? items[index + 1].id : (wasSelected ? nil : selected?.id)
        removals.append(Removal(photo: photo, slot: slot, allSlot: allSlot,
                                marked: marked.remove(photo.id) != nil))
        anchor = nil
        if animate { deletion += 1 }
        withAnimation(animate ? .easeOut(duration: 0.14) : nil) {
            if let slot { photos.remove(at: slot) }
            if let allSlot { allPhotos.remove(at: allSlot) }
            visualResults.removeAll { $0.id == photo.id }
            visualScores.removeValue(forKey: photo.id)
            removeFromBursts(photo.id)
            removeComparisonPhoto(photo.id)
            if filter.active || searchActive {
                rebuild(keeping: nextID, fallback: index)
            } else {
                select(wasSelected ? index : (nextID.flatMap { id in items.firstIndex { $0.id == id } } ?? index),
                       remember: false)
            }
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
                if let slot = removal.slot { savedIndices[moved.id] = slot }
                fileRevision &+= 1
                storage.move(photo, to: moved, restoring: false)
                discarded.insert(moved, at: 0)
                moveAddress(from: photo.id, to: moved.id)
                transferRating(from: photo, to: moved)
            } catch {
                // Undo uncommitted removals in reverse so their original offsets remain valid.
                for entry in removals.reversed() {
                    if let slot = entry.slot, slot <= photos.count {
                        photos.insert(entry.photo, at: slot)
                    }
                    if let allSlot = entry.allSlot, allSlot <= allPhotos.count {
                        allPhotos.insert(entry.photo, at: allSlot)
                    }
                    if selecting && entry.marked { marked.insert(entry.photo.id) }
                }
                removals.removeAll()
                scheduleBurstUpdate()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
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
                if !allPhotos.contains(original) { allPhotos.append(original) }
                storage.move(photo, to: original, restoring: true)
                moveAddress(from: photo.id, to: original.id)
                transferRating(from: photo, to: original)
                lastPosition = slot
                refreshOptions()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
                rebuild(keeping: inBin ? current : original.id, fallback: inBin ? index : slot)
                scheduleBurstUpdate()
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
                annotations.removeValue(forKey: photo.id)
                allPhotos.removeAll { $0 == photo }
                discarded.removeAll { $0 == photo }
                savedIndices.removeValue(forKey: photo.id)
                ratings.removeValue(forKey: photo.id)
                storage.remove(photo, discarded: true)
                if var addresses = workspace.addresses, addresses.removeValue(forKey: photo.id.path) != nil {
                    workspace.addresses = addresses.isEmpty ? nil : addresses
                    save()
                }
                refreshOptions()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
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
            if filter.rating != nil || searchActive { updateMatches() }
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
        marked = all ? Set(currentResults.map(\.id)) : []
    }

    func endSelection() {
        selecting = false
        anchor = nil
        marked.removeAll()
    }

    // MARK: - Photo comparison

    private static func uniquePhotos(_ photos: [Photo]) -> [Photo] {
        var seen = Set<URL>()
        return photos.filter { seen.insert($0.id).inserted }
    }

    private static func comparisonWindow(pool: [Photo], pinned: URL?, count: Int, cursor: Int) -> [Photo] {
        let unique = uniquePhotos(pool)
        guard !unique.isEmpty else { return [] }
        let desired = max(2, min(4, count))
        if let pinned, unique.count > 1,
           let base = unique.first(where: { $0.id == pinned }) {
            let rest = unique.filter { $0.id != pinned }
            let take = min(max(1, desired - 1), rest.count)
            let start = ((cursor % rest.count) + rest.count) % rest.count
            return [base] + (0..<take).map { rest[(start + $0) % rest.count] }
        }
        let take = min(max(2, desired), unique.count)
        let start = ((cursor % unique.count) + unique.count) % unique.count
        return (0..<take).map { unique[(start + $0) % unique.count] }
    }

    func startComparison(_ photos: [Photo], source: PhotoComparison.Source = .manual,
                         pinned: Photo? = nil) {
        guard !inBin else { return }
        let pool = Self.uniquePhotos(photos)
        guard pool.count >= 2 else {
            issue = "至少需要两张照片才能对比。"
            return
        }
        if !grid && mode == .quick { mode = .preview }
        else if grid { mode = .preview }
        let count = min(4, pool.count)
        let pinnedID = pinned.flatMap { candidate in
            pool.contains(where: { $0.id == candidate.id }) ? candidate.id : nil
        }
        let visible = Self.comparisonWindow(pool: pool, pinned: pinnedID, count: count, cursor: 0)
        comparison = PhotoComparison(source: source, pool: pool, photos: visible,
                                     pinned: pinnedID, kept: [], cursor: 0, count: count)
    }

    func startBurstComparison(for photo: Photo) {
        guard !inBin, let group = burstGroup(for: photo), group.members.count >= 2 else { return }
        startComparison(group.members, source: .burst(group.id))
    }

    func startVisualComparison(pinned: Photo? = nil) {
        guard !inBin else { return }
        var pool: [Photo] = []
        if let reference = visualReference { pool.append(reference) }
        pool.append(contentsOf: visualResults)
        if let pinned, !pool.contains(where: { $0.id == pinned.id }) { pool.append(pinned) }
        let unique = Self.uniquePhotos(pool)
        guard unique.count >= 2 else {
            issue = "没有足够的相似照片可供对比。"
            return
        }
        let base = pinned ?? visualReference ?? unique.first
        startComparison(unique, source: .visualSimilarity, pinned: base)
    }

    func startMarkedComparison() {
        let selectedPhotos = currentResults.filter { marked.contains($0.id) }
        guard !selectedPhotos.isEmpty else { return }
        startComparison(Array(selectedPhotos.prefix(4)), source: .manual)
    }

    func setComparisonCount(_ count: Int) {
        guard var state = comparison else { return }
        let limit = min(4, state.pool.count)
        let next = min(limit, max(2, count))
        guard next != state.count else { return }
        state.count = next
        comparison = state
        refreshComparisonPhotos()
    }

    func advanceComparison(by delta: Int = 1) {
        guard var state = comparison else { return }
        let candidateCount = state.pool.filter { $0.id != state.pinned }.count
        guard candidateCount > 1, delta != 0 else { return }
        state.cursor = ((state.cursor + delta) % candidateCount + candidateCount) % candidateCount
        comparison = state
        refreshComparisonPhotos()
    }

    var comparisonCanAdvance: Bool {
        guard let state = comparison else { return false }
        let candidateCount = state.pool.filter { $0.id != state.pinned }.count
        if state.pinned != nil {
            return candidateCount > max(1, state.count - 1)
        }
        return candidateCount > min(state.count, candidateCount)
    }

    var comparisonPositionText: String {
        guard let state = comparison else { return "" }
        let rest = state.pool.filter { $0.id != state.pinned }
        guard !rest.isEmpty else { return "" }
        let index = ((state.cursor % rest.count) + rest.count) % rest.count + 1
        return "\(index) / \(rest.count)"
    }

    func toggleComparisonPin(_ photo: Photo) {
        guard var state = comparison else { return }
        if state.pinned == photo.id {
            state.pinned = nil
            state.cursor = 0
        } else {
            let others = state.photos.filter { $0.id != photo.id }
            state.pinned = photo.id
            let rest = state.pool.filter { $0.id != photo.id }
            if let first = others.first, let index = rest.firstIndex(where: { $0.id == first.id }) {
                state.cursor = index
            } else {
                state.cursor = 0
            }
        }
        comparison = state
        refreshComparisonPhotos()
    }

    func toggleComparisonKeep(_ photo: Photo) {
        guard var state = comparison else { return }
        if state.kept.contains(photo.id) { state.kept.remove(photo.id) }
        else { state.kept.insert(photo.id) }
        comparison = state
    }

    func discardFromComparison(_ photo: Photo) {
        discard(photo: photo)
    }

    func exitComparison() {
        comparison = nil
    }

    private func refreshComparisonPhotos() {
        guard var state = comparison else { return }
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
    }

    private func removeComparisonPhoto(_ id: URL) {
        guard var state = comparison else { return }
        state.pool.removeAll { $0.id == id }
        state.kept.remove(id)
        if state.pinned == id {
            state.pinned = nil
            state.cursor = 0
        }
        guard state.pool.count >= 2 else {
            comparison = nil
            return
        }
        let candidateCount = state.pool.filter { $0.id != state.pinned }.count
        if candidateCount > 0 {
            state.cursor = ((state.cursor % candidateCount) + candidateCount) % candidateCount
        }
        comparison = state
        refreshComparisonPhotos()
    }

    // MARK: - Search index

    func clearSearch() {
        let hadVisual = visualSearchActive || visualSearching
        clearVisualState()
        if !searchQuery.isEmpty {
            searchQuery = ""
        } else if hadVisual {
            rebuild(keeping: selected?.id, fallback: index)
        }
    }

    func mergeAnnotations(_ batch: [URL: SearchAnnotation]) {
        guard !batch.isEmpty else { return }
        annotations.merge(batch) { _, new in new }
        if searchActive { rebuild(keeping: selected?.id, fallback: index) }
    }

    /// Injects cached SigLIP 2 vectors, matching the search index build path.
    func mergeSemanticVectors(_ batch: [URL: [Float]]) {
        guard !batch.isEmpty else { return }
        semanticVectors.merge(batch) { _, new in new }
        guard visualSearchActive else { return }
        if visualReferenceVector == nil, let reference = visualReference,
           let vector = semanticVectors[reference.id] {
            visualReferenceVector = vector
            visualSearching = false
        }
        refreshVisualMatches(keeping: selected?.id, fallback: index)
    }

    /// Finds photos similar to `photo` using its local SigLIP 2 image embedding.
    func findVisuallySimilar(to photo: Photo) {
        guard !inBin else { return }
        visualTask?.cancel()
        visualTask = nil
        clearVisualState()
        if !searchQuery.isEmpty { searchQuery = "" }
        if filter.active { filter = PhotoFilter() }

        var vector = semanticVectors[photo.id]
        if vector == nil {
            vector = storedSemanticVector(for: photo)
            if vector != nil { loadStoredSemanticVectors() }
        }
        if let vector, !vector.isEmpty {
            semanticVectors[photo.id] = vector
            visualReference = photo
            visualReferenceVector = vector
            refreshVisualMatches(keeping: nil, fallback: 0)
            return
        }

        guard semantic.isReady, let embedder = semantic.activeEmbedder else {
            issue = "查找视觉相似照片需要先在「设置 → AI 语义搜索」中开启并下载 SigLIP 2 模型。"
            return
        }

        visualReference = photo
        visualSearching = true
        visualResults = []
        visualScores = [:]
        rebuild(keeping: nil, fallback: 0)

        let expected = photo.id
        let expectedDimension = embedder.spec.embeddingDim
        let cache = self.cache
        visualTask = Task { [weak self] in
            guard let image = await cache.thumbnail(expected) else {
                guard let self, !Task.isCancelled, self.visualReference?.id == expected else { return }
                self.visualTask = nil
                self.visualSearching = false
                self.visualReference = nil
                self.issue = "无法读取这张照片的缩略图来生成视觉特征。"
                self.rebuild(keeping: self.selected?.id, fallback: self.index)
                return
            }
            let embedded = await Task.detached(priority: .userInitiated) {
                try? embedder.encode(image: image)
            }.value
            guard let self, !Task.isCancelled, self.visualReference?.id == expected else { return }
            self.visualTask = nil
            guard let embedded, embedded.count == expectedDimension else {
                self.visualSearching = false
                self.visualReference = nil
                self.issue = "这张照片的 SigLIP 2 视觉特征生成失败。"
                self.rebuild(keeping: self.selected?.id, fallback: self.index)
                return
            }
            self.semanticVectors[expected] = embedded
            self.visualReferenceVector = embedded
            self.visualSearching = false
            self.refreshVisualMatches(keeping: nil, fallback: 0)
        }
    }

    func setVisualThreshold(_ value: Float) {
        let clamped = min(1, max(0, value))
        guard clamped != visualThreshold else { return }
        visualThreshold = clamped
        guard visualSearchActive else { return }
        refreshVisualMatches(keeping: selected?.id, fallback: index)
    }

    private func storedSemanticVector(for photo: Photo) -> [Float]? {
        guard let key = SearchIndexStore.key(for: photo.id),
              let record = indexStore.load(key),
              record.semanticModel == semantic.manifest.identifier,
              let vector = record.semanticVector,
              vector.count == semantic.manifest.embeddingDim else { return nil }
        return vector
    }

    /// Falls back to the persisted local index when the in-memory build has not run.
    private func loadStoredSemanticVectors() {
        let model = semantic.manifest.identifier
        let dimension = semantic.manifest.embeddingDim
        for photo in allPhotos where semanticVectors[photo.id] == nil {
            guard let key = SearchIndexStore.key(for: photo.id),
                  let record = indexStore.load(key),
                  record.semanticModel == model,
                  let vector = record.semanticVector,
                  vector.count == dimension else { continue }
            semanticVectors[photo.id] = vector
        }
    }

    private func clearVisualState() {
        visualTask?.cancel()
        visualTask = nil
        visualReference = nil
        visualReferenceVector = nil
        visualSearching = false
        visualResults = []
        visualScores = [:]
    }

    private func refreshVisualMatches(keeping id: URL? = nil, fallback: Int = 0,
                                      rebuild shouldRebuild: Bool = true) {
        guard let reference = visualReference, let vector = visualReferenceVector else {
            visualResults = []
            visualScores = [:]
            if shouldRebuild { rebuild(keeping: id, fallback: fallback) }
            return
        }
        let pool = allPhotos.isEmpty ? photos : allPhotos
        let vectors = pool.compactMap { photo -> (url: URL, vector: [Float])? in
            guard photo.id != reference.id,
                  let candidate = semanticVectors[photo.id],
                  candidate.count == vector.count else { return nil }
            return (photo.id, candidate)
        }
        let ranked = VisualSimilarity.rank(reference: vector, vectors: vectors,
                                           excluding: reference.id,
                                           floor: visualThreshold,
                                           relativeCutoff: 0)
        let byID = Dictionary(uniqueKeysWithValues: pool.map { ($0.id, $0) })
        visualScores = Dictionary(uniqueKeysWithValues: ranked.map { ($0.url, $0.score) })
        visualResults = ranked.compactMap { byID[$0.url] }
        if shouldRebuild { rebuild(keeping: id, fallback: fallback) }
    }

    func searchIndexUsage() async -> (count: Int, bytes: Int64) {
        let store = indexStore
        return await Task.detached(priority: .utility) { store.usage() }.value
    }

    func clearSearchIndex() async throws {
        indexTask?.cancel()
        burstTask?.cancel()
        indexGeneration &+= 1
        searchIndexing = false
        searchProgress = nil
        annotations = [:]
        semanticVectors = [:]
        semanticQueryTask?.cancel()
        semanticQueryTask = nil
        semanticQuery = nil
        semanticQueryEncoding = false
        clearVisualState()
        lastSearchRebuild = nil
        setBursts([])
        let store = indexStore
        try await Task.detached(priority: .utility) { try store.clear() }.value
        rebuild(keeping: selected?.id, fallback: index)
    }

    private func scheduleSemanticQuery() {
        semanticQueryTask?.cancel()
        semanticQueryTask = nil
        semanticQuery = nil
        semanticQueryEncoding = false
        guard let query = parsedSearch, let embedder = semantic.activeEmbedder,
              !query.semanticText.isEmpty else { return }
        let text = query.semanticText
        let expected = searchQuery
        semanticQueryEncoding = true
        semanticQueryTask = Task { [weak self] in
            let vector = await Task.detached(priority: .userInitiated) {
                try? embedder.encode(text: text)
            }.value
            guard let self, !Task.isCancelled else { return }
            guard self.searchQuery == expected, let vector, vector.count == embedder.spec.embeddingDim else {
                if self.searchQuery == expected { self.semanticQueryEncoding = false }
                return
            }
            self.semanticQuery = (text: text, vector: vector)
            self.semanticQueryEncoding = false
            self.rebuild(keeping: self.selected?.id, fallback: self.index)
        }
    }

    private func semanticAvailabilityChanged() {
        if semantic.isReady {
            scheduleSemanticQuery()
            startSearchIndex()
        } else {
            semanticQueryTask?.cancel()
            semanticQueryTask = nil
            semanticQuery = nil
            semanticQueryEncoding = false
            clearVisualState()
            if !semanticVectors.isEmpty { semanticVectors = [:] }
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            startSearchIndex()
        }
    }

    private func startSearchIndex() {
        indexTask?.cancel()
        indexGeneration &+= 1
        let generation = indexGeneration
        let embedder = semantic.activeEmbedder
        let photos = embedder != nil && !allPhotos.isEmpty ? allPhotos : self.photos
        let existing = annotations
        let existingVectors = semanticVectors
        let store = indexStore
        let semanticModelID = embedder == nil ? nil : semantic.manifest.identifier
        guard !photos.isEmpty else {
            searchProgress = nil
            searchIndexing = false
            return
        }
        searchIndexing = true
        searchProgress = JobProgress(title: "建立搜索索引", total: photos.count,
                                     detail: embedder == nil ? "场景、文字与构图特征仅保存在本机" : "场景、文字与 AI 语义向量仅保存在本机")
        indexTask = Task.detached(priority: .utility) { [weak self] in
            var annotationsBatch: [URL: SearchAnnotation] = [:]
            var vectorsBatch: [URL: [Float]] = [:]
            var done = 0
            var saved = 0
            for photo in photos {
                if Task.isCancelled { return }
                let url = photo.id
                let key = SearchIndexStore.key(for: url)
                var record = key.flatMap { store.load($0) }
                var annotation = existing[url] ?? record?.annotation
                var vector = existingVectors[url]
                let expectedDimension = embedder?.spec.embeddingDim ?? 0
                let storedVectorMatches = semanticModelID != nil
                    && record?.semanticModel == semanticModelID
                    && record?.semanticVector?.count == expectedDimension
                let needsVector = embedder != nil && vector == nil && !storedVectorMatches
                let needsAnnotation = annotation == nil
                var image: CGImage?
                if needsAnnotation || needsVector {
                    image = await self?.thumbnailImage(url)
                }
                var dirty = false
                if needsAnnotation {
                    let built: SearchIndexStore.Record
                    if let image {
                        built = await SearchAnnotationBuilder.build(from: image)
                    } else {
                        built = SearchIndexStore.Record()
                    }
                    if var merged = record {
                        merged.labels = built.labels
                        merged.text = built.text
                        merged.feature = built.feature
                        merged.dimension = built.dimension
                        record = merged
                    } else {
                        record = built
                    }
                    annotation = built.annotation
                    dirty = true
                }
                if vector == nil, embedder != nil {
                    if storedVectorMatches, let savedVector = record?.semanticVector,
                       savedVector.count == expectedDimension {
                        vector = savedVector
                    } else if needsVector, let embedder, let image,
                              let embedded = try? embedder.encode(image: image),
                              embedded.count == expectedDimension {
                        var updated = record ?? SearchIndexStore.Record()
                        if record == nil, let annotation {
                            updated.labels = annotation.labels
                            updated.text = annotation.text
                        }
                        updated.semantic = SemanticVectors.data(embedded)
                        updated.semanticModel = semanticModelID
                        record = updated
                        vector = embedded
                        dirty = true
                    }
                }
                if dirty, let key, let record {
                    try? store.save(record, key: key)
                    saved += 1
                    if saved.isMultiple(of: 64) { store.trim() }
                }
                done += 1
                if let annotation, existing[url] != annotation {
                    annotationsBatch[url] = annotation
                }
                if let vector, existingVectors[url] != vector {
                    vectorsBatch[url] = vector
                }
                if annotationsBatch.count + vectorsBatch.count >= 64 || done == photos.count || done.isMultiple(of: 128) {
                    let annotationPayload = annotationsBatch
                    let vectorPayload = vectorsBatch
                    annotationsBatch.removeAll(keepingCapacity: true)
                    vectorsBatch.removeAll(keepingCapacity: true)
                    await self?.publishSearchBatch(annotationPayload, vectors: vectorPayload,
                                                   generation: generation, done: done, total: photos.count)
                    if Task.isCancelled { return }
                }
                if done.isMultiple(of: 4) { await Task.yield() }
            }
            await self?.finishSearchIndexing(generation: generation)
        }
    }

    @MainActor
    private func thumbnailImage(_ url: URL) async -> CGImage? {
        await cache.thumbnail(url)
    }

    private func publishSearchBatch(_ batch: [URL: SearchAnnotation], vectors: [URL: [Float]],
                                    generation: Int, done: Int, total: Int) async {
        guard generation == indexGeneration else { return }
        if !batch.isEmpty {
            annotations.merge(batch) { _, new in new }
        }
        if !vectors.isEmpty {
            semanticVectors.merge(vectors) { _, new in new }
            if visualSearchActive {
                if visualReferenceVector == nil, let reference = visualReference,
                   let vector = semanticVectors[reference.id] {
                    visualReferenceVector = vector
                    visualSearching = false
                }
                refreshVisualMatches(keeping: selected?.id, fallback: index, rebuild: false)
            }
        }
        searchProgress = JobProgress(title: "建立搜索索引", done: done, total: total,
                                     detail: semantic.isReady ? "场景、文字与 AI 语义向量仅保存在本机" : "场景、文字与构图特征仅保存在本机")
        guard !batch.isEmpty || !vectors.isEmpty, searchActive else { return }
        let now = ContinuousClock.now
        if done < total, let last = lastSearchRebuild,
           last.duration(to: now) < .milliseconds(300) { return }
        lastSearchRebuild = now
        rebuild(keeping: selected?.id, fallback: index)
    }

    private func finishSearchIndexing(generation: Int) async {
        guard generation == indexGeneration else { return }
        searchProgress = nil
        searchIndexing = false
        indexTask = nil
        lastSearchRebuild = nil
        if searchActive { rebuild(keeping: selected?.id, fallback: index) }
        scheduleBurstUpdate()
    }

    // MARK: - Burst groups

    @discardableResult
    private func updateBurstVisibility() -> Bool {
        var hidden = Set<URL>()
        if burstCollapseApplies {
            for group in bursts.values where group.members.count >= 2 && !expandedBursts.contains(group.id) {
                for member in group.members.dropFirst() { hidden.insert(member.id) }
            }
        }
        guard hidden != hiddenBursts else { return false }
        hiddenBursts = hidden
        return true
    }

    func setBursts(_ groups: [BurstGroup]) {
        var map: [URL: BurstGroup] = [:]
        var membership: [URL: URL] = [:]
        for group in groups where group.members.count >= BurstDetector.minimumFrames {
            map[group.id] = group
            for member in group.members { membership[member.id] = group.id }
        }
        bursts = map
        burstMembership = membership
        expandedBursts.formIntersection(map.keys)
        let keep = selected?.id
        if updateBurstVisibility() {
            rebuild(keeping: keep, fallback: index)
        }
    }

    func toggleBurst(_ groupID: URL) {
        guard bursts[groupID] != nil else { return }
        if expandedBursts.contains(groupID) {
            expandedBursts.remove(groupID)
        } else {
            expandedBursts.insert(groupID)
        }
        let keep = selected?.id
        if updateBurstVisibility() {
            rebuild(keeping: keep, fallback: index)
        }
    }

    func burstGroup(for photo: Photo?) -> BurstGroup? {
        guard let photo, let id = burstMembership[photo.id] else { return nil }
        return bursts[id]
    }

    func isBurstExpanded(_ groupID: URL) -> Bool {
        expandedBursts.contains(groupID)
    }

    /// Count shown on the cover tile of a burst, or nil when no badge belongs there.
    func burstBadge(for photo: Photo) -> Int? {
        guard collapseBursts, !inBin, mode == .quick || burstCollapseApplies,
              let group = burstGroup(for: photo), group.members.first?.id == photo.id else { return nil }
        return group.members.count
    }

    private func removeFromBursts(_ photoID: URL) {
        guard let groupID = burstMembership[photoID], let group = bursts[groupID] else { return }
        let wasExpanded = expandedBursts.contains(groupID)
        let remaining = group.members.filter { $0.id != photoID }
        for member in group.members { burstMembership.removeValue(forKey: member.id) }
        bursts.removeValue(forKey: groupID)
        expandedBursts.remove(groupID)
        if remaining.count >= BurstDetector.minimumFrames {
            let next = BurstGroup(id: remaining[0].id, members: remaining)
            bursts[next.id] = next
            for member in remaining { burstMembership[member.id] = next.id }
            if wasExpanded { expandedBursts.insert(next.id) }
        }
        _ = updateBurstVisibility()
        scheduleBurstUpdate()
    }

    private func scheduleBurstUpdate() {
        burstTask?.cancel()
        let photos = self.photos
        let captures = self.captures
        let store = indexStore
        guard !photos.isEmpty, !captures.isEmpty else {
            setBursts([])
            return
        }
        burstTask = Task.detached(priority: .utility) { [weak self] in
            let groups = BurstDetector.groups(photos: photos, captures: captures) { url in
                store.vector(for: url)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.setBursts(groups)
            }
        }
    }
}
