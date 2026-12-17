import AppKit
import Observation
import SwiftUI

struct AddressRequest: Identifiable, Sendable {
    let id = UUID()
    let photos: [Photo]
}

private struct LabelChange: Sendable {
    let id = UUID()
    let value: PhotoColorLabel?
    var committed: PhotoColorLabel?
}

private struct FlagChange: Sendable {
    let id = UUID()
    let value: PhotoFlag
    var committed: PhotoFlag?
}

@Observable @MainActor
final class Library {
    private(set) var workspace = Workspace()
    private(set) var storage = StorageIndex()
    /// Every imported photo/discarded photo across all folders, used by the analytics board.
    private(set) var allPhotos: [Photo] = []
    private(set) var allDiscarded: [Photo] = []
    private(set) var ledger: StatsLedger
    @ObservationIgnored private let ledgerFile: URL
    private(set) var exportedPaths: Set<String> = []
    @ObservationIgnored private let exportedFile: URL
    @ObservationIgnored private var pendingReveal: URL?
    private(set) var analyticsSnapshot: AnalyticsSnapshot?
    var analyticsProgress: JobProgress?
    var showReport = false
    @ObservationIgnored private var analyticsTask: Task<Void, Never>?
    @ObservationIgnored private var analyticsGeneration = 0
    @ObservationIgnored private var analyticsFingerprintStored: Int?
    @ObservationIgnored private let metadataStore: MetadataCacheStore
    @ObservationIgnored private var metadataRecords: [String: MetadataRecord] = [:]
    @ObservationIgnored private var metadataLoaded = false
    @ObservationIgnored private var metadataSaveTask: Task<Void, Never>?
    private(set) var marked = Set<URL>()
    private(set) var selecting = false
    private(set) var readingRatings = false
    @ObservationIgnored private var anchor: Int?
    let card: CardTransfer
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
    private(set) var labels: [URL: PhotoColorLabel] = [:]
    private var pendingLabels: [URL: LabelChange] = [:]
    @ObservationIgnored private var labelWriter: Task<Void, Never>?
    @ObservationIgnored private var labelVersion: [URL: Int] = [:]
    private(set) var flags: [URL: PhotoFlag] = [:]
    private var pendingFlags: [URL: FlagChange] = [:]
    @ObservationIgnored private var flagWriter: Task<Void, Never>?
    @ObservationIgnored private var flagVersion: [URL: Int] = [:]
    private(set) var cache: PreviewCache
    private(set) var deletion = 0
    private(set) var departing: URL?
    enum Mode { case grid, preview, quick, dashboard }
    var mode = Mode.preview {
        didSet {
            guard mode != oldValue else { return }
            quickFinished = false
            decision = nil
            if mode != .quick { quickHintPhoto = nil }
            if mode != .preview { comparison = nil }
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

    /// Leaves the analytics board and opens the in-app recycle bin in quick view.
    func showRecycleBin() {
        guard !busy, !exporting else { return }
        mode = .quick
        if !inBin { toggleBin() }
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
    /// Vision feature prints cached in the search index, kept in memory for fast O(N) burst grouping.
    @ObservationIgnored private(set) var featureVectors: [URL: [Float]] = [:]
    private(set) var burstProgress: JobProgress?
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
    @ObservationIgnored private var visualAutoCompare = false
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
         semantic: SemanticSearchManager = SemanticSearchManager(),
         cardHistoryURL: URL = CardHistoryStore.file) {
        self.sessionFile = sessionFile
        let ledgerURL = sessionFile.deletingLastPathComponent().appending(path: "StatsLedger.json")
        self.ledgerFile = ledgerURL
        self.ledger = StatsLedger.load(from: ledgerURL)
        let exportedURL = sessionFile.deletingLastPathComponent().appending(path: "Exported.json")
        self.exportedFile = exportedURL
        if let data = try? Data(contentsOf: exportedURL),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            self.exportedPaths = Set(list)
        }
        self.indexStore = indexStore
        self.semantic = semantic
        self.metadataStore = MetadataCacheStore(root: disk.root.appending(path: "Metadata", directoryHint: .isDirectory))
        cache = PreviewCache(disk: disk)
        card = CardTransfer(ledgerFile: sessionFile.deletingLastPathComponent()
            .appending(path: "CardLedger.json", directoryHint: .notDirectory), historyURL: cardHistoryURL)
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
                let existingAll = Set(self.allPhotos.map(\.id))
                let addedAll = catalog.allPhotos.filter { !existingAll.contains($0.id) }
                let existingDiscarded = Set(self.allDiscarded.map(\.id))
                self.storage = catalog.storage
                self.discarded = catalog.discarded
                self.allDiscarded.append(contentsOf: catalog.allDiscarded.filter { !existingDiscarded.contains($0.id) })
                self.unavailable = catalog.unavailable
                self.photos.append(contentsOf: added)
                self.allPhotos.append(contentsOf: addedAll)
                self.scheduleAnalytics()
                self.refreshOptions()
                self.updateMatches()
                if !addedAll.isEmpty {
                    self.loadRatings(addedAll)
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
    var busy: Bool { moving || addressWriting || exporting || !pending.isEmpty || !pendingLabels.isEmpty || !pendingFlags.isEmpty }
    var canExport: Bool {
        !busy && !inBin && selected != nil && (!selecting || !marked.isEmpty)
            && !(filter.active && readingRatings)
    }
    // Importing runs in the background. Adding, browsing or removing can restart the scan.
    var canImport: Bool { !busy && !exporting }
    var canMove: Bool {
        guard !comparing, mode != .dashboard, !quickFinished, let selected else { return false }
        return canDiscard(selected)
    }
    func canDiscard(_ photo: Photo) -> Bool {
        (!moving || drainingTrash) && !addressWriting && !exporting && pending[photo.id] == nil
            && pendingLabels[photo.id] == nil && pendingFlags[photo.id] == nil
    }
    var canDeletePermanently: Bool {
        inBin && mode != .dashboard && selected != nil && !busy && !importing
    }
    func canRate(_ photo: Photo?) -> Bool {
        guard photo != nil else { return false }
        return !quickFinished && !inBin && !moving && !addressWriting && !exporting
    }
    var canRate: Bool { !comparing && mode != .dashboard && canRate(selected) }
    var addressTargets: [Photo] { metadataTargets }

    private var metadataTargets: [Photo] {
        guard !inBin, !comparing, mode != .dashboard else { return [] }
        return selecting ? exportPhotos : selected.map { [$0] } ?? []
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
                invalidateMetadataRecord(for: photo)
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
            scheduleAnalytics()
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
        else { scheduleAnalytics() }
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
        burstProgress = nil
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
                featureVectors = [:]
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
                burstProgress = nil
                searchFallback = false
                photos = catalog.photos
                discarded = catalog.discarded
                allPhotos = catalog.allPhotos
                allDiscarded = catalog.allDiscarded
                scheduleAnalytics()
                savedIndices = [:]
                ratings = [:]
                labels = [:]
                flags = [:]
                written = []
                lastPosition = restoredIndex(resume.photo, fallback: resume.index, in: photos)
                inBin = resume.inBin
                let position = inBin ? restoredIndex(resume.discarded, fallback: resume.binIndex, in: discarded) : lastPosition
                // Keep the original cursor if a drive is temporarily disconnected.
                select(restoredIndex(navigated, fallback: position, in: items), remember: false)
                if let target = pendingReveal {
                    pendingReveal = nil
                    if let i = items.firstIndex(where: { $0.id == target }) {
                        mode = .preview
                        select(i, remember: false)
                    }
                }
                importing = false
                if !currentOffline && !sources.isEmpty { rememberSelection() }
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                loadRatings(allPhotos + allDiscarded)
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

    func recordExported(_ photos: [Photo]) {
        guard !photos.isEmpty else { return }
        let before = exportedPaths.count
        for photo in photos { exportedPaths.insert(photo.id.path) }
        guard exportedPaths.count != before else { return }
        let list = exportedPaths.sorted()
        let url = exportedFile
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                      withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: url, options: .atomic)
            }
        }
        scheduleAnalytics()
    }

    /// Jumps to the given photo in preview, switching to the full library if needed.
    func revealPhoto(_ id: URL) {
        guard !busy, !exporting, !importing else { return }
        if inBin { toggleBin() }
        if filter.active || searchActive {
            searchQuery = ""
            filter = PhotoFilter()
        }
        if let index = photos.firstIndex(where: { $0.id == id }) {
            mode = .preview
            select(index)
            return
        }
        guard allPhotos.contains(where: { $0.id == id }) else { return }
        pendingReveal = id
        workspace.active = nil
        refresh()
    }

    // MARK: - Analytics background task

    /// Schedules a background analytics pass. Multiple updates are coalesced and an
    /// unchanged library fingerprint skips recomputation.
    func scheduleAnalytics() {
        analyticsGeneration &+= 1
        let generation = analyticsGeneration
        analyticsTask?.cancel()
        analyticsTask = nil
        analyticsProgress = nil
        analyticsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, generation == self.analyticsGeneration else { return }
            await self.runAnalytics(generation: generation)
        }
    }

    private func runAnalytics(generation: Int) async {
        while importing || metadataProgress != nil {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, generation == analyticsGeneration else { return }
        }
        guard !Task.isCancelled, generation == analyticsGeneration else { return }
        let fingerprint = analyticsFingerprint()
        if analyticsSnapshot != nil, analyticsFingerprintStored == fingerprint {
            analyticsProgress = nil
            return
        }
        analyticsProgress = JobProgress(title: "分析图库", total: 5)
        let built = await AnalyticsBuilder.build(
            kept: allPhotos, discarded: allDiscarded,
            captures: captures, ratings: ratings, pending: pending,
            sizes: storage.sizes, annotations: annotations,
            addresses: workspace.addresses ?? [:],
            exportedPaths: exportedPaths,
            ledger: ledger.summary,
            binBytes: storage.bin.bytes, binCount: storage.bin.count,
            scopeTitle: "全图库",
            progress: { [weak self] done, total in
                guard let self, generation == self.analyticsGeneration else { return }
                self.analyticsProgress = JobProgress(title: "分析图库", done: done, total: total)
            })
        guard !Task.isCancelled, generation == analyticsGeneration else { return }
        analyticsSnapshot = built
        analyticsFingerprintStored = fingerprint
        analyticsProgress = nil
        analyticsTask = nil
    }

    private func analyticsFingerprint() -> Int {
        var hasher = Hasher()
        hasher.combine(allPhotos.count)
        hasher.combine(allDiscarded.count)
        // Reordering may invalidate the snapshot. Avoid sorting on the main actor.
        for photo in allPhotos {
            hasher.combine(photo.id.path)
            hasher.combine(0)
            combineAnalyticsFields(photo, into: &hasher)
        }
        for photo in allDiscarded {
            hasher.combine(photo.id.path)
            hasher.combine(1)
            combineAnalyticsFields(photo, into: &hasher)
        }
        let summary = ledger.summary
        hasher.combine(summary.deletedBytes)
        hasher.combine(summary.deletedCount)
        hasher.combine(summary.exportSavedBytes)
        hasher.combine(summary.exportCount)
        hasher.combine(storage.bin.bytes)
        hasher.combine(storage.bin.count)
        hasher.combine(storage.total.bytes)
        hasher.combine(storage.total.count)
        hasher.combine(exportedPaths)
        return hasher.finalize()
    }

    private func combineAnalyticsFields(_ photo: Photo, into hasher: inout Hasher) {
        hasher.combine(storage.sizes[photo.id] ?? 0)
        hasher.combine(pending[photo.id] ?? ratings[photo.id])
        if let capture = captures[photo.id] {
            hasher.combine(capture.camera)
            hasher.combine(capture.lens)
            hasher.combine(capture.day)
            hasher.combine(capture.taken)
            hasher.combine(capture.focalLength)
            hasher.combine(capture.aperture)
            hasher.combine(capture.exposureTime)
            hasher.combine(capture.iso)
            hasher.combine(capture.location)
        }
        if let address = workspace.addresses?[photo.id.path] {
            hasher.combine(address.formatted)
            hasher.combine(address.latitude)
            hasher.combine(address.longitude)
        }
    }

    // MARK: - Stats ledger

    private func saveLedger() {
        do { try ledger.save(to: ledgerFile) }
        catch { issue = "无法保存清理战果。\n\(error.localizedDescription)" }
    }

    func recordExport(originalBytes: Int64, exportedBytes: Int64, photos: Int, destination: String = "") {
        let saved = ledger.recordExport(originalBytes: originalBytes, exportedBytes: exportedBytes,
                                        photos: photos, destination: destination)
        guard saved > 0 else { return }
        saveLedger()
        scheduleAnalytics()
    }

    func resetStatsLedger() {
        ledger.reset()
        saveLedger()
        scheduleAnalytics()
    }

    /// Switches to quick culling with a filter, used by heat-map day and lens drill-downs.
    func applyQuickFilter(_ filter: PhotoFilter) {
        guard !busy, !exporting else { return }
        if inBin { toggleBin() }
        mode = .quick
        searchQuery = ""
        self.filter = filter
    }

    private func warmCache(_ batch: [Photo]) {
        guard !batch.isEmpty else { return }
        let disk = cache.disk
        warmTask = Task(priority: .utility) {
            let ids = batch.map(\.id)
            let missingThumbnails = await disk.missing(ids, kind: .thumbnails)
            guard !Task.isCancelled else { return }
            let missingPreviews = await disk.missing(ids, kind: .previews)
            guard !Task.isCancelled else { return }
            let targets = batch.filter {
                missingThumbnails.contains($0.id) || missingPreviews.contains($0.id)
            }
            guard !targets.isEmpty else {
                cacheProgress = nil
                return
            }
            let total = targets.count
            cacheProgress = JobProgress(title: "生成预览缓存", total: total)
            var done = 0
            for photo in targets {
                guard !Task.isCancelled else { return }
                if missingThumbnails.contains(photo.id) {
                    await disk.warm(photo.id, kind: .thumbnails)
                    guard !Task.isCancelled else { return }
                }
                if missingPreviews.contains(photo.id) {
                    await disk.warm(photo.id, kind: .previews)
                    guard !Task.isCancelled else { return }
                }
                done += 1
                if done % 4 == 0 || done == total {
                    cacheProgress = JobProgress(title: "生成预览缓存", done: done, total: total)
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
        burstProgress = nil
        semanticQueryTask?.cancel()
        visualTask?.cancel()
        visualTask = nil
        indexGeneration &+= 1
        analyticsGeneration &+= 1
        analyticsTask?.cancel()
        analyticsTask = nil
        analyticsProgress = nil
        metadataSaveTask?.cancel()
        metadataSaveTask = nil
        if metadataLoaded { metadataStore.save(metadataRecords) }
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
        guard !all.isEmpty else {
            refreshOptions()
            readingRatings = false
            metadataProgress = nil
            scheduleBurstUpdate()
            scheduleAnalytics()
            return
        }
        readingRatings = true
        let store = metadataStore
        // Capture before the first suspension, including cache reads and earlier chunks.
        let labelVersions = labelVersion
        let flagVersions = flagVersion
        readTask = Task {
            var addressesChanged = false
            defer {
                if !Task.isCancelled {
                    refreshOptions()
                    readingRatings = false
                    metadataProgress = nil
                    scheduleBurstUpdate()
                    scheduleAnalytics()
                    if addressesChanged { save() }
                }
            }
            if !metadataLoaded {
                metadataRecords = await Task.detached(priority: .utility) { store.load() }.value
                metadataLoaded = true
            }
            let urls = all.map(\.preview)
            let fingerprints = await Task.detached(priority: .utility) {
                var result: [String: FileFingerprint] = [:]
                result.reserveCapacity(urls.count)
                for url in urls {
                    if let fingerprint = FileFingerprint.read(url) {
                        result[url.path] = fingerprint
                    }
                }
                return result
            }.value
            guard !Task.isCancelled else { return }

            var misses: [Photo] = []
            var missFingerprints: [String: FileFingerprint] = [:]
            for photo in all {
                let key = photo.preview.path
                let currentSidecar = SidecarStore.existingURL(for: photo.raw ?? photo.preview).flatMap(FileFingerprint.read)
                if let fingerprint = fingerprints[key],
                   let record = metadataRecords[key],
                   record.fingerprint == fingerprint,
                   record.sidecarChecked == true,
                   record.sidecarFingerprint == currentSidecar {
                    apply(record, to: photo, labelVersionAtStart: labelVersions[photo.id],
                          flagVersionAtStart: flagVersions[photo.id])
                } else {
                    misses.append(photo)
                    if let fingerprint = fingerprints[key] { missFingerprints[key] = fingerprint }
                }
            }
            updateMatches()
            guard !misses.isEmpty else { return }

            metadataProgress = JobProgress(title: "读取拍摄信息", total: misses.count)
            var done = 0
            for start in stride(from: 0, to: misses.count, by: 96) {
                guard !Task.isCancelled else { return }
                let chunk = Array(misses[start..<min(start + 96, misses.count)])
                let batchURLs = chunk.map(\.preview)
                let storedAddresses = workspace.addresses ?? [:]
                do {
                    let outcome = try await Task.detached(priority: .utility) { () -> (SidecarMigrator.Batch, [URL: SidecarMetadata]) in
                        let batch = try RatingStore.readBatch(batchURLs)
                        let migrated = SidecarMigrator.migrate(photos: chunk, batch: batch, storedAddresses: storedAddresses)
                        return (batch, migrated)
                    }.value
                    guard !Task.isCancelled else { return }
                    var batch = outcome.0
                    let migrated = outcome.1
                    for (url, meta) in migrated {
                        batch.sidecars.insert(url)
                        batch.ratings[url] = min(5, max(0, meta.rating ?? 0))
                        if let label = meta.colorLabel { batch.labels[url] = label } else { batch.labels.removeValue(forKey: url) }
                        if let flag = meta.flag, flag != .unflagged { batch.flags[url] = flag } else { batch.flags.removeValue(forKey: url) }
                        batch.addresses[url] = PhotoAddressStore.Metadata(location: meta.location,
                                                                          latitude: meta.latitude, longitude: meta.longitude)
                    }
                    done += chunk.count
                    metadataProgress = JobProgress(title: "读取拍摄信息", done: done, total: misses.count)
                    captures.merge(batch.captures) { _, new in new }
                    for (url, value) in batch.ratings where !written.contains(url) { ratings[url] = value }
                    for url in batch.sidecars {
                        if (labelVersion[url] ?? 0) == (labelVersions[url] ?? 0) {
                            if let label = batch.labels[url] { labels[url] = label } else { labels.removeValue(forKey: url) }
                        }
                        if (flagVersion[url] ?? 0) == (flagVersions[url] ?? 0) {
                            if let flag = batch.flags[url], flag != .unflagged { flags[url] = flag } else { flags.removeValue(forKey: url) }
                        }
                    }
                    for (url, value) in batch.labels where !batch.sidecars.contains(url) {
                        if (labelVersion[url] ?? 0) == (labelVersions[url] ?? 0) { labels[url] = value }
                    }
                    for (url, value) in batch.flags where !batch.sidecars.contains(url) {
                        if (flagVersion[url] ?? 0) == (flagVersions[url] ?? 0) { flags[url] = value }
                    }
                    for url in batch.sidecars {
                        let incoming = batch.addresses[url]?.address
                        let existing = workspace.addresses?[url.path]
                        var merged = incoming
                        if var incoming, let existing, existing.formatted == incoming.formatted {
                            let sameCoordinates: Bool = {
                                switch (existing.latitude, existing.longitude, incoming.latitude, incoming.longitude) {
                                case (nil, nil, nil, nil): return true
                                case let (a?, b?, c?, d?):
                                    return abs(a - c) < 0.00001 && abs(b - d) < 0.00001
                                default: return false
                                }
                            }()
                            if sameCoordinates {
                                incoming.name = existing.name
                                merged = incoming
                            }
                        }
                        if merged != existing {
                            if let merged {
                                if workspace.addresses == nil { workspace.addresses = [:] }
                                workspace.addresses?[url.path] = merged
                            } else {
                                workspace.addresses?.removeValue(forKey: url.path)
                                if workspace.addresses?.isEmpty == true { workspace.addresses = nil }
                            }
                            addressesChanged = true
                        }
                    }
                    var wroteRecords = false
                    for photo in chunk {
                        let key = photo.preview.path
                        guard pending[photo.id] == nil, !written.contains(photo.id),
                              pendingLabels[photo.id] == nil, pendingFlags[photo.id] == nil,
                              labelVersion[photo.id] == labelVersions[photo.id],
                              flagVersion[photo.id] == flagVersions[photo.id],
                              let fingerprint = missFingerprints[key],
                              let capture = batch.captures[photo.preview],
                              let rating = batch.ratings[photo.preview] else { continue }
                        let sidecarFingerprint = SidecarStore.existingURL(for: photo.raw ?? photo.preview)
                            .flatMap(FileFingerprint.read)
                        metadataRecords[key] = MetadataRecord(fingerprint: fingerprint, rating: rating,
                                                              capture: capture, label: labels[photo.preview],
                                                              flag: flags[photo.preview],
                                                              sidecarChecked: true,
                                                              sidecarFingerprint: sidecarFingerprint)
                        wroteRecords = true
                    }
                    if wroteRecords { saveMetadataCache() }
                    updateMatches()
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                    return
                }
            }
        }
    }

    private func apply(_ record: MetadataRecord, to photo: Photo,
                       labelVersionAtStart: Int?, flagVersionAtStart: Int?) {
        captures[photo.id] = record.capture
        if pending[photo.id] == nil, !written.contains(photo.id) {
            ratings[photo.id] = record.rating
        }
        if labelVersion[photo.id] == labelVersionAtStart, pendingLabels[photo.id] == nil {
            labels[photo.id] = record.label
        }
        if flagVersion[photo.id] == flagVersionAtStart, pendingFlags[photo.id] == nil {
            flags[photo.id] = record.flag == .unflagged ? nil : record.flag
        }
    }

    private func saveMetadataCache() {
        guard metadataLoaded else { return }
        let records = metadataRecords
        let store = metadataStore
        metadataSaveTask?.cancel()
        metadataSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) { store.save(records) }.value
        }
    }

    private func invalidateMetadataRecord(for photo: Photo) {
        guard metadataLoaded else { return }
        if metadataRecords.removeValue(forKey: photo.preview.path) != nil {
            saveMetadataCache()
        }
    }

    private func updateMetadataRecordAfterWrite(_ photo: Photo, rating: Int) {
        guard metadataLoaded else { return }
        guard let fingerprint = FileFingerprint.read(photo.preview) else {
            metadataRecords.removeValue(forKey: photo.preview.path)
            saveMetadataCache()
            return
        }
        let sidecarFingerprint = SidecarStore.existingURL(for: photo.raw ?? photo.preview).flatMap(FileFingerprint.read)
        if var record = metadataRecords[photo.preview.path] {
            record.fingerprint = fingerprint
            record.rating = rating
            record.sidecarChecked = true
            record.sidecarFingerprint = sidecarFingerprint
            metadataRecords[photo.preview.path] = record
        } else if let capture = captures[photo.id] {
            metadataRecords[photo.preview.path] = MetadataRecord(fingerprint: fingerprint,
                                                                 rating: rating, capture: capture,
                                                                 label: labels[photo.id], flag: flags[photo.id],
                                                                 sidecarChecked: true,
                                                                 sidecarFingerprint: sidecarFingerprint)
        }
        saveMetadataCache()
    }

    private func moveMetadataRecord(from old: Photo, to new: Photo) {
        guard metadataLoaded else { return }
        guard let record = metadataRecords.removeValue(forKey: old.preview.path) else { return }
        var updated = record
        if let fingerprint = FileFingerprint.read(new.preview) { updated.fingerprint = fingerprint }
        metadataRecords[new.preview.path] = updated
        saveMetadataCache()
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
        guard !busy, !importing else { return }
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
        guard canRate, let photo = selected else { return }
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
                    updateMetadataRecordAfterWrite(item, rating: value)
                    scheduleAnalytics()
                } catch {
                    scheduleAnalytics()
                    issue = "\(item.name) 星级写入失败。\n\(error.localizedDescription)"
                }
                if pending[url] == value { pending[url] = nil }
                if filter.rating != nil || searchActive { updateMatches() }
            }
            writer = nil
        }
    }

    var labelTargets: [Photo] { metadataTargets }

    func setLabel(_ label: PhotoColorLabel?, for targets: [Photo]) {
        for photo in targets { setLabel(label, for: photo) }
    }

    /// Lightroom-style color label shortcut behavior: apply the label, or clear it when all targets already have it.
    func toggleLabel(_ label: PhotoColorLabel) {
        let targets = labelTargets
        guard !targets.isEmpty else { return }
        let alreadyApplied = targets.allSatisfy { labels[$0.id] == label }
        setLabel(alreadyApplied ? nil : label, for: targets)
    }

    func setLabel(_ label: PhotoColorLabel?, for photo: Photo) {
        guard !inBin, !moving, !addressWriting, !importing, !exporting,
              allPhotos.contains(where: { $0.id == photo.id }) else { return }
        let committed = pendingLabels[photo.id].map { $0.committed } ?? labels[photo.id]
        pendingLabels[photo.id] = LabelChange(value: label, committed: committed)
        labels[photo.id] = label
        labelVersion[photo.id, default: 0] += 1
        guard labelWriter == nil else { return }
        labelWriter = Task {
            while let (url, change) = pendingLabels.first {
                guard let item = allPhotos.first(where: { $0.id == url }) else {
                    pendingLabels.removeValue(forKey: url)
                    continue
                }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try PhotoLabelStore.write(change.value, to: item)
                    }.value
                    invalidateMetadataRecord(for: item)
                    pendingLabels[url]?.committed = change.value
                } catch {
                    if pendingLabels[url]?.id == change.id { labels[url] = change.committed }
                    issue = "\(item.name) 颜色标签写入失败。\n\(error.localizedDescription)"
                }
                if pendingLabels[url]?.id == change.id { pendingLabels.removeValue(forKey: url) }
            }
            labelWriter = nil
        }
    }

    var flagTargets: [Photo] { metadataTargets }

    func setFlag(_ flag: PhotoFlag, for targets: [Photo]) {
        for photo in targets { setFlag(flag, for: photo) }
    }

    func setFlag(_ flag: PhotoFlag, for photo: Photo) {
        guard !inBin, !moving, !addressWriting, !importing, !exporting,
              allPhotos.contains(where: { $0.id == photo.id }) else { return }
        let committed = pendingFlags[photo.id].map { $0.committed } ?? flags[photo.id]
        pendingFlags[photo.id] = FlagChange(value: flag, committed: committed)
        flags[photo.id] = flag == .unflagged ? nil : flag
        flagVersion[photo.id, default: 0] += 1
        guard flagWriter == nil else { return }
        flagWriter = Task {
            while let (url, change) = pendingFlags.first {
                guard let item = allPhotos.first(where: { $0.id == url }) else {
                    pendingFlags.removeValue(forKey: url)
                    continue
                }
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try PhotoFlagStore.write(change.value, to: item)
                    }.value
                    invalidateMetadataRecord(for: item)
                    pendingFlags[url]?.committed = change.value == .unflagged ? nil : change.value
                } catch {
                    if pendingFlags[url]?.id == change.id { flags[url] = change.committed }
                    issue = "\(item.name) 旗标写入失败。\n\(error.localizedDescription)"
                }
                if pendingFlags[url]?.id == change.id { pendingFlags.removeValue(forKey: url) }
            }
            flagWriter = nil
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
        guard canMove, let photo = selected else { return }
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
                moveMetadataRecord(from: photo, to: moved)
                discarded.insert(moved, at: 0)
                allPhotos.removeAll { $0.id == photo.id }
                allDiscarded.removeAll { $0.id == moved.id }
                allDiscarded.insert(moved, at: 0)
                scheduleAnalytics()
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

    var filteredRAWTargets: [Photo] {
        guard !inBin, filter.active || searchActive else { return [] }
        if visualSearchActive {
            let visible = Set(currentResults.map(\.id))
            return photos.filter { $0.raw != nil && visible.contains($0.id) }
        }
        return currentResults.filter { $0.raw != nil }
    }

    var markedRAWTargets: [Photo] {
        guard !inBin, selecting else { return [] }
        return photos.filter { marked.contains($0.id) && $0.raw != nil }
    }

    func lowStarRAWTargets(_ stars: Int) -> [Photo] {
        guard !inBin else { return [] }
        return photos.filter {
            $0.raw != nil && (pending[$0.id] ?? ratings[$0.id] ?? 0) == stars
        }
    }

    var canCleanupRAW: Bool {
        !inBin && !comparing && mode != .dashboard && !busy && !importing && !photos.isEmpty
    }

    /// Move only RAW companions of paired photos to the recycle bin, leaving JPEG files in place.
    func cleanupRAW(_ targets: [Photo]) {
        guard canCleanupRAW else { return }
        let requested = Set(targets.filter { $0.raw != nil }.map(\.id))
        let slots = photos.indices.filter { photos[$0].raw != nil && requested.contains(photos[$0].id) }
        guard !slots.isEmpty else { return }
        let globalSlots = Dictionary(allPhotos.indices.map { (allPhotos[$0].id, $0) },
                                     uniquingKeysWith: { first, _ in first })
        moving = true
        Task {
            var failures: [String] = []
            for slot in slots {
                if Task.isCancelled { break }
                let photo = photos[slot]
                do {
                    let outcome = try await Task.detached(priority: .userInitiated) {
                        try RecycleBin.discardRAW(photo)
                    }.value
                    guard let result = outcome else { continue }
                    photos[slot] = result.remaining
                    if let global = globalSlots[photo.id] { allPhotos[global] = result.remaining }
                    allDiscarded.insert(result.discarded, at: 0)
                    invalidateMetadataRecord(for: photo)
                    discarded.insert(result.discarded, at: 0)
                    storage.detachRAW(from: photo, remaining: result.remaining, discarded: result.discarded)
                    fileRevision &+= 1
                } catch {
                    failures.append("\(photo.name)：\(error.localizedDescription)")
                }
            }
            moving = false
            scheduleAnalytics()
            if visualSearchActive { refreshVisualMatches(rebuild: false) }
            if filter.active || searchActive {
                rebuild(keeping: selected?.id, fallback: index)
            } else {
                select(index, remember: false)
            }
            rememberSelection()
            if !failures.isEmpty {
                issue = "部分 RAW 未能清理。\n" + failures.prefix(3).joined(separator: "\n")
            }
        }
    }

    func restore(_ photo: Photo) {
        guard !busy, !importing, discarded.contains(photo) else { return }
        moving = true
        Task {
            defer { moving = false }
            do {
                let original = try await Task.detached { try RecycleBin.restore(photo) }.value
                let current = selected?.id
                // A restored RAW may belong to a JPEG that stayed in the library.
                if original.raw == nil, Photo.rawTypes.contains(original.preview.pathExtension.lowercased()) {
                    let folder = original.preview.deletingLastPathComponent()
                    let stem = original.preview.deletingPathExtension().lastPathComponent.lowercased()
                    if let slot = photos.firstIndex(where: {
                        $0.preview.deletingLastPathComponent() == folder
                            && $0.preview.deletingPathExtension().lastPathComponent.lowercased() == stem
                            && Photo.jpegTypes.contains($0.preview.pathExtension.lowercased())
                    }) {
                        let previous = photos[slot]
                        let merged = Photo(preview: previous.preview, raw: original.preview)
                        photos[slot] = merged
                        if let global = allPhotos.firstIndex(where: { $0.id == merged.id }) {
                            allPhotos[global] = merged
                        }
                        allDiscarded.removeAll { $0.id == photo.id }
                        invalidateMetadataRecord(for: previous)
                        scheduleAnalytics()
                        if visualSearchActive { refreshVisualMatches(rebuild: false) }
                        discarded.removeAll { $0 == photo }
                        savedIndices.removeValue(forKey: photo.id)
                        storage.mergeRestoredRAW(merged, previous: previous, discarded: photo)
                        moveAddress(from: photo.id, to: merged.id)
                        lastPosition = slot
                        refreshOptions()
                        rebuild(keeping: inBin ? current : merged.id, fallback: inBin ? index : slot)
                        scheduleBurstUpdate()
                        rememberSelection()
                        return
                    }
                }
                discarded.removeAll { $0 == photo }
                let slot = min(savedIndices.removeValue(forKey: photo.id) ?? photos.count, photos.count)
                photos.insert(original, at: slot)
                allDiscarded.removeAll { $0.id == photo.id }
                allPhotos.removeAll { $0.id == original.id }
                allPhotos.insert(original, at: min(slot, allPhotos.count))
                storage.move(photo, to: original, restoring: true)
                moveMetadataRecord(from: photo, to: original)
                scheduleAnalytics()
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
        guard canDeletePermanently, let photo = photo ?? selected, discarded.contains(photo) else { return }
        deleteCandidate = photo
    }

    func deletePermanently(_ photo: Photo, animate: Bool = false) {
        guard inBin, !moving, !addressWriting, !importing, !exporting, discarded.contains(photo) else { return }
        deleteCandidate = nil
        moving = true
        let freedBytes = storage.sizes[photo.id] ?? StorageIndex.size(of: photo)
        let originalFolder = StorageIndex.parent(photo, true).path
        Task {
            defer { moving = false }
            do {
                try await Task.detached { try RecycleBin.delete(photo) }.value
                await animateRemoval(photo, enabled: animate)
                let current = selected?.id
                workspace.transforms?[photo.id.path] = nil
                captures[photo.id] = nil
                annotations.removeValue(forKey: photo.id)
                discarded.removeAll { $0 == photo }
                allDiscarded.removeAll { $0.id == photo.id }
                allPhotos.removeAll { $0.id == photo.id }
                ledger.recordDeletion(bytes: freedBytes, folder: originalFolder)
                saveLedger()
                invalidateMetadataRecord(for: photo)
                scheduleAnalytics()
                savedIndices.removeValue(forKey: photo.id)
                ratings.removeValue(forKey: photo.id)
                labels.removeValue(forKey: photo.id)
                flags.removeValue(forKey: photo.id)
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
        if let label = labels.removeValue(forKey: old.id) { labels[new.id] = label }
        if let flag = flags.removeValue(forKey: old.id) { flags[new.id] = flag }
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
        visualAutoCompare = true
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
        guard comparison?.photos.contains(photo) == true else { return }
        discard(photo: photo)
    }

    func exitComparison() {
        if comparison?.source == .visualSimilarity { visualAutoCompare = false }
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
        state.count = min(state.count, state.pool.count)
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
        comparison = nil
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
            visualAutoCompare = true
            refreshVisualMatches(keeping: nil, fallback: 0)
            return
        }

        guard semantic.isReady, let embedder = semantic.activeEmbedder else {
            issue = "查找视觉相似照片需要先在「设置 → AI 语义搜索」中开启并下载 SigLIP 2 模型。"
            return
        }

        visualReference = photo
        visualAutoCompare = true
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
                self.visualAutoCompare = false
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
                self.visualAutoCompare = false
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
        let clamped = min(VisualSimilarity.maximumThreshold,
                          max(VisualSimilarity.minimumThreshold, value))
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
        visualAutoCompare = false
        visualResults = []
        visualScores = [:]
        if comparison?.source == .visualSimilarity { comparison = nil }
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
        syncVisualComparison()
        if shouldRebuild { rebuild(keeping: id, fallback: fallback) }
    }

    /// Keeps the temporary comparison in sync when the visual threshold changes,
    /// always pinning the original reference photo to the left pane.
    private func syncVisualComparison() {
        guard visualSearchActive, let reference = visualReference else { return }
        let pool = Self.uniquePhotos([reference] + visualResults)
        let existing = comparison
        if var state = existing, state.source == .visualSimilarity {
            guard pool.count >= 2 else {
                comparison = nil
                return
            }
            let currentCandidate = state.photos.first(where: { $0.id != reference.id })?.id
            state.pool = pool
            state.pinned = reference.id
            let rest = pool.filter { $0.id != reference.id }
            if let currentCandidate,
               let position = rest.firstIndex(where: { $0.id == currentCandidate }) {
                state.cursor = position
            } else if !rest.isEmpty {
                state.cursor = ((state.cursor % rest.count) + rest.count) % rest.count
            } else {
                state.cursor = 0
            }
            state.kept.formIntersection(Set(pool.map(\.id)))
            state.count = min(max(2, state.count), min(4, pool.count))
            comparison = state
            refreshComparisonPhotos()
        } else if existing == nil, visualAutoCompare, pool.count >= 2 {
            startComparison(pool, source: .visualSimilarity, pinned: reference)
        }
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
        burstProgress = nil
        annotations = [:]
        semanticVectors = [:]
        featureVectors = [:]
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
        let existingFeatures = featureVectors
        let store = indexStore
        let semanticModelID = embedder == nil ? nil : semantic.manifest.identifier
        guard !photos.isEmpty else {
            searchProgress = nil
            searchIndexing = false
            return
        }
        searchIndexing = true
        searchProgress = JobProgress(title: "建立搜索索引", total: photos.count,
                                     detail: embedder == nil ? "场景、文字、构图与连拍特征仅保存在本机" : "场景、文字、连拍特征与 AI 语义向量仅保存在本机")
        indexTask = Task.detached(priority: .utility) { [weak self] in
            var annotationsBatch: [URL: SearchAnnotation] = [:]
            var vectorsBatch: [URL: [Float]] = [:]
            var featuresBatch: [URL: [Float]] = [:]
            var done = 0
            var saved = 0
            for photo in photos {
                if Task.isCancelled { return }
                let url = photo.id
                let key = SearchIndexStore.key(for: url)
                var record = key.flatMap { store.load($0) }
                var annotation = existing[url] ?? record?.annotation
                var vector = existingVectors[url]
                var feature = existingFeatures[url] ?? record?.vector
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
                    feature = record?.vector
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
                if let feature, existingFeatures[url] != feature {
                    featuresBatch[url] = feature
                }
                if annotationsBatch.count + vectorsBatch.count + featuresBatch.count >= 64 || done == photos.count || done.isMultiple(of: 128) {
                    let annotationPayload = annotationsBatch
                    let vectorPayload = vectorsBatch
                    let featurePayload = featuresBatch
                    annotationsBatch.removeAll(keepingCapacity: true)
                    vectorsBatch.removeAll(keepingCapacity: true)
                    featuresBatch.removeAll(keepingCapacity: true)
                    await self?.publishSearchBatch(annotationPayload, vectors: vectorPayload, features: featurePayload,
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
                                    features: [URL: [Float]] = [:],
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
        if !features.isEmpty {
            featureVectors.merge(features) { _, new in new }
        }
        searchProgress = JobProgress(title: "建立搜索索引", done: done, total: total,
                                     detail: semantic.isReady ? "场景、文字、连拍特征与 AI 语义向量仅保存在本机" : "场景、文字、构图与连拍特征仅保存在本机")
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

    private func coverOrdered(_ members: [Photo]) -> [Photo] {
        guard members.count > 1 else { return members }
        var best = 0
        var bestRating = pending[members[0].id] ?? ratings[members[0].id] ?? 0
        for index in members.indices.dropFirst() {
            let rating = pending[members[index].id] ?? ratings[members[index].id] ?? 0
            if rating > bestRating {
                best = index
                bestRating = rating
            }
        }
        guard best > 0 else { return members }
        var ordered = members
        let cover = ordered.remove(at: best)
        ordered.insert(cover, at: 0)
        return ordered
    }

    func setBursts(_ groups: [BurstGroup]) {
        var map: [URL: BurstGroup] = [:]
        var membership: [URL: URL] = [:]
        for source in groups where source.members.count >= BurstDetector.minimumFrames {
            let members = coverOrdered(source.members)
            let group = BurstGroup(id: members[0].id, members: members)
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

    var canRecomputeBursts: Bool {
        !photos.isEmpty && !captures.isEmpty && !importing && !readingRatings
            && !searchIndexing && !busy && burstProgress == nil
    }

    /// Re-extracts Vision feature prints from cached thumbnails and reruns the
    /// current anchor-bounded grouping algorithm over the whole library.
    func recomputeBursts() {
        guard canRecomputeBursts else { return }
        burstTask?.cancel()
        let photos = self.photos
        let captures = self.captures
        let existing = featureVectors
        let store = indexStore
        burstProgress = JobProgress(title: "重新计算连拍分组", total: photos.count,
                                    detail: "从缩略图重新提取视觉特征")
        burstTask = Task.detached(priority: .utility) { [weak self] in
            var features = existing
            var batch: [URL: [Float]] = [:]
            var done = 0
            for photo in photos {
                if Task.isCancelled { return }
                let url = photo.id
                if let image = await self?.thumbnailImage(url),
                   let vector = SearchAnnotationBuilder.featureVector(from: image) {
                    features[url] = vector
                    batch[url] = vector
                    if let key = SearchIndexStore.key(for: url) {
                        store.updateFeature(vector, key: key)
                    }
                }
                done += 1
                if batch.count >= 32 || done == photos.count {
                    let payload = batch
                    batch.removeAll(keepingCapacity: true)
                    await self?.publishBurstRecomputeBatch(payload, done: done, total: photos.count)
                    if Task.isCancelled { return }
                }
                if done.isMultiple(of: 4) { await Task.yield() }
            }
            guard !Task.isCancelled else { return }
            let groups = BurstDetector.groups(photos: photos, captures: captures) { features[$0] }
            guard !Task.isCancelled else { return }
            let finalFeatures = features
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.featureVectors = finalFeatures
                self.burstProgress = nil
                self.burstTask = nil
                self.setBursts(groups)
            }
        }
    }

    private func publishBurstRecomputeBatch(_ features: [URL: [Float]], done: Int, total: Int) async {
        guard !features.isEmpty else {
            burstProgress = JobProgress(title: "重新计算连拍分组", done: done, total: total,
                                        detail: "从缩略图重新提取视觉特征")
            return
        }
        featureVectors.merge(features) { _, new in new }
        burstProgress = JobProgress(title: "重新计算连拍分组", done: done, total: total,
                                    detail: "从缩略图重新提取视觉特征")
    }

    private func removeFromBursts(_ photoID: URL) {
        guard let groupID = burstMembership[photoID], let group = bursts[groupID] else { return }
        let wasExpanded = expandedBursts.contains(groupID)
        let remaining = group.members.filter { $0.id != photoID }
        for member in group.members { burstMembership.removeValue(forKey: member.id) }
        bursts.removeValue(forKey: groupID)
        expandedBursts.remove(groupID)
        if remaining.count >= BurstDetector.minimumFrames {
            let ordered = coverOrdered(remaining)
            let next = BurstGroup(id: ordered[0].id, members: ordered)
            bursts[next.id] = next
            for member in ordered { burstMembership[member.id] = next.id }
            if wasExpanded { expandedBursts.insert(next.id) }
        }
        _ = updateBurstVisibility()
        scheduleBurstUpdate()
    }

    private func scheduleBurstUpdate() {
        burstTask?.cancel()
        let photos = self.photos
        let captures = self.captures
        let features = featureVectors
        guard !photos.isEmpty, !captures.isEmpty else {
            burstProgress = nil
            setBursts([])
            return
        }
        burstProgress = JobProgress(title: "连拍分组", total: photos.count, detail: "按拍摄时间、机身镜头与画面特征线性分组")
        burstTask = Task.detached(priority: .utility) { [weak self] in
            let groups = BurstDetector.groups(photos: photos, captures: captures) { features[$0] }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.burstProgress = nil
                self.setBursts(groups)
            }
        }
    }
}
