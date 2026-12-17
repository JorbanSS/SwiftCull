import AppKit
import Observation
import SwiftUI

struct AddressRequest: Identifiable, Sendable {
    let id = UUID()
    let photos: [Photo]
}

struct GPXMatchRequest: Identifiable, Sendable {
    let id = UUID()
    let files: [URL]
    let targets: [Photo]
}

struct GPXUndoBatch: Sendable {
    struct Change: Sendable {
        let photo: Photo
        let previous: GPXLocationSnapshot
    }
    let changes: [Change]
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

private actor AnalyticsSnapshotStore {
    private var latestVersion = 0

    func save(_ snapshot: AnalyticsSnapshot, version: Int, to url: URL) {
        guard version >= latestVersion else { return }
        latestVersion = version
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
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
    @ObservationIgnored private let analyticsFile: URL
    @ObservationIgnored private let analyticsStore = AnalyticsSnapshotStore()
    private(set) var analyticsSnapshot: AnalyticsSnapshot?
    var analyticsProgress: JobProgress?
    var showReport = false
    var showsFootprintMap = false
    @ObservationIgnored private var analyticsTask: Task<Void, Never>?
    @ObservationIgnored private var analyticsGeneration = 0
    @ObservationIgnored private var analyticsDirty = true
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
    var insertedDevice: CardTransfer.Device?
    private(set) var metadataConflicts: [MetadataConflict] = []
    var showMetadataConflicts = false
    @ObservationIgnored private var conflictsByPhoto: [URL: MetadataConflict] = [:]
    @ObservationIgnored private var presentedConflictSignatures: Set<String> = []
    var scanProgress: JobProgress?
    var cacheProgress: JobProgress?
    var metadataProgress: JobProgress?
    @ObservationIgnored private var warmTask: Task<Void, Never>?
    var editingExport = false
    var exportOptions = ExportOptions()
    var addressRequest: AddressRequest?
    var gpxMatchRequest: GPXMatchRequest?
    private(set) var gpxTracks: [GPXArchivedTrack] = []
    @ObservationIgnored private let gpxTracksFile: URL
    var gpsProgress: JobProgress?
    private(set) var gpxUndo: GPXUndoBatch?
    @ObservationIgnored private var gpsTask: Task<Void, Never>?
    private(set) var gpsWriting = false
    private(set) var footprintRevision = 0
    @ObservationIgnored private var footprintPhotoCache: [URL: FootprintPhoto] = [:]
    @ObservationIgnored private var footprintBuildGeneration = 0
    @ObservationIgnored private var footprintSnapshotCache: FootprintDataset?
    @ObservationIgnored var footprintMapCamera: FootprintMapCamera?
    @ObservationIgnored private(set) var footprintIncrementalRebuildCount = 0
    var exporting = false
    private(set) var unavailable: Set<URL> = []
    private let sessionFile: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private var restoringSession = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration = 0
    private(set) var photos: [Photo] = [] {
        didSet { collapsedPhotos = nil }
    }
    @ObservationIgnored private var collapsedPhotos: [Photo]?
    private(set) var discarded: [Photo] = []
    private(set) var index = 0
    private(set) var inBin = false
    private(set) var importing = false
    @ObservationIgnored private var fileRevision = 0
    // Import tasks retain their original URLs. Follow successful moves until those tasks finish.
    @ObservationIgnored private var importMoves: [URL: Photo] = [:]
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
    /// `.quick` is retained as a compatibility alias for the merged preview workspace.
    enum Mode { case export, preview, quick, dashboard, creation }
    var browsing: Bool { mode == .preview || mode == .quick }
    private var previewGrid = false
    private var exportGrid = true
    private var binGrid = true
    var mode = Mode.preview {
        didSet {
            guard mode != oldValue else { return }
            if mode != .dashboard { showsFootprintMap = false }
            if mode == .dashboard { scheduleAnalytics() }
            quickFinished = false
            decision = nil
            if !browsing { quickHintPhoto = nil }
            if !browsing && mode != .export { comparison = nil }
            let keep = selected?.id
            let changed = updateBurstVisibility()
            if changed {
                rebuild(keeping: keep, fallback: index)
            } else if !grid {
                select(index, remember: false)
            }
            if browsing { activateQuickHintIfNeeded() }
        }
    }
    // Page and presentation are independent. Comparison overlays the previous layout.
    var grid: Bool {
        get {
            guard !comparing else { return false }
            if inBin { return binGrid }
            return mode == .export ? exportGrid : browsing && previewGrid
        }
        set {
            comparison = nil
            if inBin { binGrid = newValue }
            else if mode == .export { exportGrid = newValue }
            else { previewGrid = newValue }
            if !newValue { select(index, remember: false) }
        }
    }

    /// Leaves the analytics board and opens the in-app recycle bin in the merged preview view.
    func showRecycleBin() {
        guard !busy, !exporting else { return }
        mode = .preview
        if !inBin { toggleBin() }
    }
    var quick: Bool { browsing && !inBin }
    enum Decision { case discard, keep }
    var quickFinished = false
    var decision: Decision?
    private(set) var quickHintPhoto: URL?
    @ObservationIgnored private var quickHintShown = false

    private func activateQuickHintIfNeeded() {
        guard browsing, !inBin, !quickHintShown, let selected else { return }
        quickHintShown = true
        quickHintPhoto = selected.id
    }
    func requestDecision(_ action: Decision, animate: Bool) {
        guard canMove, !inBin else { return }
        if quick && !comparing && !grid {
            // A second key press commits the outgoing card instead of restarting its animation.
            if decision == .discard, action == .discard {
                discard(animate: false)
                guard canMove else { return }
            }
            decision = action
        } else if action == .discard {
            discard(animate: false)
        } else if action == .keep, let next = items.indices.contains(index + 1) ? items[index + 1] : nil {
            select(items.firstIndex(of: next) ?? index + 1)
        }
    }

    private(set) var cameras = Set<String>()
    private(set) var lenses = Set<String>()
    private(set) var days = Set<String>()

    var exportPhotos: [Photo] {
        guard selecting else { return currentResults }
        let ids = marked
        return currentResults.filter { ids.contains($0.id) }
    }

    func transform(for photo: Photo) -> PhotoTransform {
        workspace.transforms?[photo.id.path] ?? PhotoTransform()
    }

    /// Single photo normally, or every marked photo in the active multi-selection.
    var editTargets: [Photo] {
        guard !inBin, !comparing, mode != .dashboard else { return [] }
        return selecting ? exportPhotos : selected.map { [$0] } ?? []
    }

    var editRating: Int {
        let values = editTargets.map { pending[$0.id] ?? ratings[$0.id] ?? 0 }
        guard let first = values.first, values.dropFirst().allSatisfy({ $0 == first }) else { return 0 }
        return first
    }

    var editLabel: PhotoColorLabel? {
        let values = editTargets.map { labels[$0.id] }
        guard let first = values.first, values.dropFirst().allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    var editFlag: PhotoFlag? {
        let values = editTargets.map { flags[$0.id] == .unflagged ? nil : flags[$0.id] }
        guard let first = values.first, values.dropFirst().allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    var hasEditLabel: Bool { editTargets.contains { labels[$0.id] != nil } }
    var hasEditFlag: Bool { editTargets.contains { flags[$0.id] != nil && flags[$0.id] != .unflagged } }

    func transformCurrent(_ action: PhotoTransform.Action) {
        let targets = editTargets
        guard !targets.isEmpty, canApplyPhotoEdits else { return }
        if workspace.transforms == nil { workspace.transforms = [:] }
        for photo in targets {
            var value = transform(for: photo)
            value.apply(action)
            workspace.transforms?[photo.id.path] = value == PhotoTransform() ? nil : value
        }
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
    var deleteCandidates: [Photo] = []
    var deleteCandidate: Photo? { deleteCandidates.first }
    var issue: String?
    var showInspector = true
    var showFilmstrip = true

    // MARK: Search and burst state
    @ObservationIgnored private let indexStore: SearchIndexStore
    let semantic: SemanticSearchManager
    @ObservationIgnored private var indexTask: Task<Void, Never>?
    @ObservationIgnored private var burstTask: Task<Void, Never>?
    @ObservationIgnored private var needsBurstAnalysis = false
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
    private(set) var hiddenBursts: Set<URL> = [] {
        didSet { collapsedPhotos = nil }
    }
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
        collapseBursts && !inBin && !filter.active && !searchActive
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
        let directory = sessionFile.deletingLastPathComponent()
        self.gpxTracksFile = directory.appending(path: "GPXTracks.json", directoryHint: .notDirectory)
        let ledgerURL = directory.appending(path: "StatsLedger.json")
        self.ledgerFile = ledgerURL
        self.ledger = StatsLedger.load(from: ledgerURL)
        let exportedURL = sessionFile.deletingLastPathComponent().appending(path: "Exported.json")
        self.exportedFile = exportedURL
        self.analyticsFile = directory.appending(path: "AnalyticsSnapshot.json", directoryHint: .notDirectory)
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
        card.onDeviceInserted = { [weak self] device in
            guard let self, self.insertedDevice == nil else { return }
            self.insertedDevice = device
        }
        semantic.onAvailabilityChange = { [weak self] in
            self?.semanticAvailabilityChanged()
        }
        self.gpxTracks = GPXTrackStore.load(from: gpxTracksFile)
        self.analyticsSnapshot = Self.loadAnalyticsSnapshot(from: analyticsFile)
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
                    self.needsBurstAnalysis = true
                    self.loadRatings(addedAll)
                    self.warmCache(addedAll)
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
        if let collapsedPhotos { return collapsedPhotos }
        let hidden = hiddenBursts
        let visible = base.filter { !hidden.contains($0.id) }
        collapsedPhotos = visible
        return visible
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
    var busy: Bool { moving || addressWriting || gpsWriting || exporting || !pending.isEmpty || !pendingLabels.isEmpty || !pendingFlags.isEmpty }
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
        inBin && mode != .dashboard && selected != nil && (!selecting || !marked.isEmpty) && !busy && !importing
    }
    func canRate(_ photo: Photo?) -> Bool {
        guard photo != nil else { return false }
        return !quickFinished && !inBin && !moving && !addressWriting && !exporting
    }
    var canRate: Bool { canEditSelection }
    private var canApplyPhotoEdits: Bool {
        !quickFinished && !inBin && !moving && !addressWriting && !exporting
    }
    var canEditSelection: Bool {
        let targets = editTargets
        return !targets.isEmpty && targets.allSatisfy { canRate($0) }
    }
    var hasEditTargets: Bool { !editTargets.isEmpty }
    var addressTargets: [Photo] { editTargets }
    private var metadataTargets: [Photo] { editTargets }

    func address(for photo: Photo) -> PhotoAddress? {
        workspace.addresses?[photo.id.path]
    }

    func coordinate(for photo: Photo) -> PhotoCoordinate? {
        workspace.coordinates?[photo.id.path]
    }

    var footprintLocatedCount: Int {
        _ = footprintRevision
        let coordinates = workspace.coordinates ?? [:]
        return allPhotos.count { coordinates[$0.id.path] != nil }
    }

    var footprintCameras: [String] {
        Set(allPhotos.compactMap { captures[$0.id]?.camera }.filter { !$0.isEmpty }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    var footprintLenses: [String] {
        Set(allPhotos.compactMap { captures[$0.id]?.lens }.filter { !$0.isEmpty }).sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }
    }

    func footprintDataset(for query: FootprintQuery) async -> FootprintDataset {
        let photos = allPhotos
        if query == FootprintQuery() {
            return await footprintDatasetIncremental(photos: photos)
        }
        let captures = self.captures
        var ratings = self.ratings
        for (url, value) in pending { ratings[url] = value }
        let coordinates = workspace.coordinates ?? [:]
        let storage = self.storage
        return await Task.detached(priority: .userInitiated) {
            FootprintDataBuilder.build(photos: photos, captures: captures, ratings: ratings,
                                       coordinates: coordinates, storage: storage, query: query)
        }.value
    }

    func cachedFootprintSnapshot() -> FootprintDataset? {
        footprintSnapshotCache
    }

    /// Lazy cache: unchanged photos are never rebuilt; metadata/coordinate/rating changes rebuild only their entries.
    private func footprintDatasetIncremental(photos: [Photo]) async -> FootprintDataset {
        let coordinates = workspace.coordinates ?? [:]
        let captures = self.captures
        var ratings = self.ratings
        for (url, value) in pending { ratings[url] = value }
        let visible = Set(photos.map(\.id))
        if footprintPhotoCache.keys.contains(where: { !visible.contains($0) }) {
            footprintPhotoCache = footprintPhotoCache.filter { visible.contains($0.key) }
        }
        var pendingInputs: [FootprintPhotoInput] = []
        for photo in photos {
            guard let coordinate = coordinates[photo.id.path] else {
                footprintPhotoCache.removeValue(forKey: photo.id)
                continue
            }
            let capture = captures[photo.id]
            let stars = ratings[photo.id] ?? 0
            let taken = capture?.taken ?? ""
            let camera = capture?.camera ?? ""
            let lens = capture?.lens ?? ""
            let focal = capture?.focalLength ?? 0
            let aperture = capture?.aperture ?? 0
            if let cached = footprintPhotoCache[photo.id],
               cached.coordinate == coordinate,
               cached.taken == taken,
               cached.camera == camera,
               cached.lens == lens,
               cached.focalLength == focal,
               cached.aperture == aperture,
               cached.stars == stars {
                continue
            }
            pendingInputs.append(FootprintPhotoInput(
                photo: photo, coordinate: coordinate, taken: taken, camera: camera,
                lens: lens, focalLength: focal, aperture: aperture, stars: stars))
        }
        guard !pendingInputs.isEmpty else {
            let entries = photos.compactMap { footprintPhotoCache[$0.id] }
            let dataset = FootprintDataset(entries: entries, totalCount: photos.count)
            footprintSnapshotCache = dataset
            return dataset
        }
        footprintBuildGeneration &+= 1
        let generation = footprintBuildGeneration
        footprintIncrementalRebuildCount += pendingInputs.count
        let built = await Task.detached(priority: .userInitiated) {
            pendingInputs.map { $0.makePhoto() }
        }.value
        guard !Task.isCancelled, generation == footprintBuildGeneration else {
            if let footprintSnapshotCache { return footprintSnapshotCache }
            let entries = photos.compactMap { footprintPhotoCache[$0.id] }
            return FootprintDataset(entries: entries, totalCount: photos.count)
        }
        for entry in built {
            footprintPhotoCache[entry.id] = entry
        }
        let entries = photos.compactMap { footprintPhotoCache[$0.id] }
        let dataset = FootprintDataset(entries: entries, totalCount: photos.count)
        footprintSnapshotCache = dataset
        return dataset
    }

    /// Jumps to the grid/preview page with the supplied photos marked for follow-up actions.
    func showPhotos(_ ids: [URL], grid: Bool) {
        guard !busy, !exporting, !importing, !ids.isEmpty else { return }
        let wanted = Set(ids)
        guard let first = allPhotos.first(where: { wanted.contains($0.id) }) else { return }
        if inBin { toggleBin() }
        searchQuery = ""
        filter = PhotoFilter()
        if workspace.active != nil { browse(nil) }
        mode = .preview
        self.grid = grid
        if let index = items.firstIndex(where: { $0.id == first.id }) {
            select(index, remember: false)
        }
        if grid {
            selecting = true
            anchor = index
            marked = Set(currentResults.filter { wanted.contains($0.id) }.map(\.id))
        } else {
            endSelection()
        }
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
        let outcome = await Task.detached(priority: .userInitiated) {
            () -> (sizes: [Photo: Int64], failures: [(photo: Photo, message: String)]) in
            let failures = PhotoAddressStore.write(address, to: photos)
            let failed = Set(failures.map(\.photo.id))
            var sizes: [Photo: Int64] = [:]
            for photo in photos where !failed.contains(photo.id) {
                sizes[photo] = StorageIndex.size(of: photo)
            }
            return (sizes, failures)
        }.value
        var values = workspace.addresses ?? [:]
        var coordinates = workspace.coordinates ?? [:]
        let failed = Set(outcome.failures.map(\.photo.id))
        var changed = false
        for photo in photos where !failed.contains(photo.id) {
            if let size = outcome.sizes[photo] { storage.resize(photo, bytes: size) }
            invalidateMetadataRecord(for: photo)
            if let address {
                values[photo.id.path] = address
                if let latitude = address.latitude, let longitude = address.longitude,
                   let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                    coordinates[photo.id.path] = coordinate
                } else {
                    coordinates.removeValue(forKey: photo.id.path)
                }
            } else {
                values.removeValue(forKey: photo.id.path)
                coordinates.removeValue(forKey: photo.id.path)
            }
            cache.invalidatePreview(photo.id)
            changed = true
        }
        if changed {
            workspace.addresses = values.isEmpty ? nil : values
            workspace.coordinates = coordinates.isEmpty ? nil : coordinates
            analyticsDirty = true
            footprintRevision += 1
            save()
            previewRevision += 1
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            else { select(index, remember: false) }
        }
        if !outcome.failures.isEmpty {
            let failures = outcome.failures.map { "\($0.photo.name)：\($0.message)" }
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

    /// Applies the user's per-field choices for sidecar vs embedded metadata conflicts.
    func resolveMetadataConflicts(_ choices: [URL: [MetadataConflictField: MetadataConflictChoice]]) async throws {
        guard !busy, !importing, !exporting, !readingRatings else {
            throw FileIssue("正在处理其他操作，请稍后再试。")
        }
        let pending = metadataConflicts.filter { choices[$0.id] != nil }
        guard !pending.isEmpty else { return }
        var edits: [SidecarStore.BatchEdit] = []
        var editConflicts: [MetadataConflict] = []
        var updatedResolutions = workspace.metadataResolutions ?? [:]
        var resolutionsForConflict: [URL: MetadataResolution?] = [:]

        for conflict in pending {
            guard let fieldChoices = choices[conflict.id],
                  conflict.fields.allSatisfy({ fieldChoices[$0] != nil }) else {
                throw FileIssue("请为\(conflict.photo.name)的每个冲突字段选择要保留的值。")
            }
            var arguments: [String] = []
            if let value = conflict.rating, let choice = fieldChoices[.rating], choice == .embedded {
                arguments.append("-XMP-xmp:Rating=\(value.embedded)")
            }
            if let value = conflict.label, let choice = fieldChoices[.label], choice == .embedded {
                arguments.append("-XMP-xmp:Label=\(value.embedded.rawValue)")
            }
            if let value = conflict.flag, let choice = fieldChoices[.flag], choice == .embedded {
                arguments.append("-XMP-xmpDM:pick=\(value.embedded.rawValue)")
            }
            var record = workspace.metadataResolutions?[conflict.photo.id.path] ?? MetadataResolution()
            if let value = conflict.rating {
                let choice = fieldChoices[.rating] ?? .sidecar
                if choice == .sidecar {
                    record.rating = MetadataConflictDetector.ratingSignature(value.sidecar, value.embedded)
                } else {
                    record.rating = nil
                }
            }
            if let value = conflict.label {
                let choice = fieldChoices[.label] ?? .sidecar
                if choice == .sidecar {
                    record.label = MetadataConflictDetector.labelSignature(value.sidecar, value.embedded)
                } else {
                    record.label = nil
                }
            }
            if let value = conflict.flag {
                let choice = fieldChoices[.flag] ?? .sidecar
                if choice == .sidecar {
                    record.flag = MetadataConflictDetector.flagSignature(value.sidecar, value.embedded)
                } else {
                    record.flag = nil
                }
            }
            resolutionsForConflict[conflict.id] = record.rating != nil || record.label != nil || record.flag != nil
                ? record : nil
            guard !arguments.isEmpty else { continue }
            edits.append(SidecarStore.BatchEdit(photo: conflict.photo, field: .rating,
                                                arguments: arguments) { metadata in
                if let value = conflict.rating, let choice = fieldChoices[.rating] {
                    let expected = choice == .sidecar ? value.sidecar : value.embedded
                    guard MetadataConflictDetector.effectiveRating(metadata) == expected else {
                        throw FileIssue("\(conflict.photo.name) 的星级未通过侧车校验。")
                    }
                }
                if let value = conflict.label, let choice = fieldChoices[.label] {
                    let expected = choice == .sidecar ? value.sidecar : value.embedded
                    guard metadata.colorLabel == expected else {
                        throw FileIssue("\(conflict.photo.name) 的颜色标签未通过侧车校验。")
                    }
                }
                if let value = conflict.flag, let choice = fieldChoices[.flag] {
                    let expected = choice == .sidecar ? value.sidecar : value.embedded
                    guard MetadataConflictDetector.explicitFlag(metadata) == expected else {
                        throw FileIssue("\(conflict.photo.name) 的旗标未通过侧车校验。")
                    }
                }
            })
            editConflicts.append(conflict)
        }

        let failures: [(conflict: MetadataConflict, message: String)]
        if edits.isEmpty {
            failures = []
        } else {
            let editList = edits
            let conflictList = editConflicts
            let raw = await Task.detached(priority: .userInitiated) {
                SidecarStore.writeBatch(editList)
            }.value
            failures = raw.map { (conflictList[$0.index], $0.message) }
        }
        let failedIDs = Set(failures.map(\.conflict.id))
        let succeeded = pending.filter { !failedIDs.contains($0.id) }
        for conflict in succeeded {
            if let record = resolutionsForConflict[conflict.id] {
                updatedResolutions[conflict.photo.id.path] = record
            } else {
                updatedResolutions.removeValue(forKey: conflict.photo.id.path)
            }
            if let fieldChoices = choices[conflict.id] {
                if let value = conflict.rating, let choice = fieldChoices[.rating] {
                    ratings[conflict.photo.id] = choice == .sidecar ? value.sidecar : value.embedded
                }
                if let value = conflict.label, let choice = fieldChoices[.label] {
                    labels[conflict.photo.id] = choice == .sidecar ? value.sidecar : value.embedded
                }
                if let value = conflict.flag, let choice = fieldChoices[.flag] {
                    let flag = choice == .sidecar ? value.sidecar : value.embedded
                    flags[conflict.photo.id] = flag == .unflagged ? nil : flag
                }
            }
            conflictsByPhoto.removeValue(forKey: conflict.id)
            invalidateMetadataRecord(for: conflict.photo)
        }
        if !succeeded.isEmpty {
            workspace.metadataResolutions = updatedResolutions.isEmpty ? nil : updatedResolutions
            metadataConflicts = conflictsByPhoto.values.sorted {
                $0.photo.name.localizedStandardCompare($1.photo.name) == .orderedAscending
            }
            save()
            if filter.active || searchActive { updateMatches() }
            previewRevision += 1
        }
        if !failures.isEmpty {
            let prefix = failures.count == pending.count ? "元数据选择未能应用。" : "部分元数据选择未能应用。"
            let lines = failures.map { "\($0.conflict.photo.name)：\($0.message)" }
            throw FileIssue(prefix + "\n" + lines.prefix(4).joined(separator: "\n"))
        }
    }

    // MARK: - GPX matching and archived tracks

    var gpxMatchTargets: [Photo] {
        guard !inBin else { return [] }
        return exportPhotos
    }

    var canUndoGPX: Bool { gpxUndo != nil && !gpsWriting }

    func chooseGPXFiles() {
        guard !inBin, !busy, !importing, !exporting else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedFileTypes = ["gpx"]
        panel.prompt = "匹配"
        guard panel.runModal() == .OK else { return }
        presentGPXMatch(urls: panel.urls)
    }

    func presentGPXMatch(urls: [URL]) {
        guard !inBin else { return }
        guard !busy, !importing, !exporting else {
            issue = "正在处理其他操作，请稍后再试。"
            return
        }
        let files = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "gpx" }
        guard !files.isEmpty else {
            issue = "请选择 .gpx 轨迹文件。"
            return
        }
        let targets = gpxMatchTargets
        guard !targets.isEmpty else {
            issue = "没有可匹配的照片。"
            return
        }
        gpxMatchRequest = GPXMatchRequest(files: files, targets: targets)
    }

    func archiveGPXTracks(_ parsed: [GPXTrack], source: String) {
        let archived = GPXTrackStore.archive(parsed, source: source)
        guard !archived.isEmpty else { return }
        gpxTracks.append(contentsOf: archived)
        persistGPXTracks()
    }

    func removeGPXTrack(_ id: UUID) {
        let before = gpxTracks.count
        gpxTracks.removeAll { $0.id == id }
        guard gpxTracks.count != before else { return }
        persistGPXTracks()
    }

    private func persistGPXTracks() {
        do {
            try GPXTrackStore.save(gpxTracks, to: gpxTracksFile)
        } catch {
            issue = "无法保存 GPX 轨迹存档。\n\(error.localizedDescription)"
        }
    }

    func loadGPXPhotoInfo(for photos: [Photo]) async throws -> [URL: GPXPhotoInfo] {
        try await Task.detached(priority: .userInitiated) {
            try GPXPhotoTimingReader.read(photos)
        }.value
    }

    @discardableResult
    func startGPXWrite(plan: GPXMatchPlan) -> Bool {
        guard !gpsWriting, !moving, !addressWriting, !importing, !exporting, !inBin,
              pending.isEmpty, pendingLabels.isEmpty, pendingFlags.isEmpty else {
            issue = "正在处理其他操作，请稍后再试。"
            return false
        }
        let entries: [(photo: Photo, location: GPXMatchLocation, fallback: GPXLocationSnapshot)] = plan.writeItems.compactMap { item in
            item.location.map {
                (item.photo, $0, GPXLocationSnapshot(latitude: item.existing?.latitude,
                                                     longitude: item.existing?.longitude,
                                                     altitude: nil,
                                                     location: item.existingLocation))
            }
        }
        guard !entries.isEmpty else { return false }
        let options = plan.options
        gpsWriting = true
        gpsProgress = JobProgress(title: "写入 GPS", total: entries.count)
        gpsTask = Task { [weak self] in
            guard let self else { return }
            var written: [GPXWriteItem] = []
            var failures: [String] = []
            var sizes: [URL: Int64] = [:]
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { break }
                self.gpsProgress = JobProgress(title: "写入 GPS", done: index, total: entries.count)
                do {
                    let outcome = try await Task.detached(priority: .userInitiated) { () -> (GPXWriteItem, Int64) in
                        let source = entry.photo.raw ?? entry.photo.preview
                        let previous: GPXLocationSnapshot
                        if let sidecar = SidecarStore.existingURL(for: source),
                           let metadata = try? SidecarStore.read(at: sidecar) {
                            previous = GPXLocationSnapshot(metadata: metadata)
                        } else {
                            previous = entry.fallback
                        }
                        let item = GPXWriteItem(photo: entry.photo, location: entry.location, previous: previous)
                        try GPXSidecarWriter.write(item, includeAltitude: options.writeAltitude)
                        return (item, StorageIndex.size(of: entry.photo))
                    }.value
                    written.append(outcome.0)
                    sizes[entry.photo.id] = outcome.1
                } catch {
                    failures.append("\(entry.photo.name)：\(error.localizedDescription)")
                }
            }

            var cache = self.workspace.geocodeCache ?? [:]
            var addedLocations: [URL: String] = [:]
            if options.supplementPlaceName, !written.isEmpty, !Task.isCancelled {
                var grouped: [String: [(photo: Photo, coordinate: PhotoCoordinate)]] = [:]
                for item in written {
                    grouped[item.coordinate.geocodeKey, default: []].append((item.photo, item.coordinate))
                }
                let missing = grouped.keys.filter { cache[$0] == nil }.sorted()
                if !missing.isEmpty {
                    let geocoder = PlaceGeocoder()
                    for (index, key) in missing.enumerated() {
                        if Task.isCancelled { break }
                        self.gpsProgress = JobProgress(title: "补充地名", done: index, total: missing.count)
                        guard let coordinate = grouped[key]?.first?.coordinate else { continue }
                        if let name = await geocoder.placeName(for: coordinate) {
                            cache[key] = name
                        }
                    }
                }
                if !Task.isCancelled {
                    let locationEntries = grouped
                        .flatMap { key, values in values.map { (key: key, photo: $0.photo) } }
                        .filter { cache[$0.key] != nil }
                    for (index, entry) in locationEntries.enumerated() {
                        if Task.isCancelled { break }
                        self.gpsProgress = JobProgress(title: "补充地名", done: index, total: locationEntries.count)
                        guard let name = cache[entry.key] else { continue }
                        do {
                            try await Task.detached(priority: .userInitiated) {
                                try GPXSidecarWriter.writeLocation(name, to: entry.photo)
                            }.value
                            addedLocations[entry.photo.id] = name
                        } catch {
                            failures.append("\(entry.photo.name)：\(error.localizedDescription)")
                        }
                    }
                }
            }

            self.gpsProgress = nil
            self.gpsWriting = false
            self.gpsTask = nil
            if !written.isEmpty {
                var coordinates = self.workspace.coordinates ?? [:]
                var addresses = self.workspace.addresses ?? [:]
                for item in written {
                    let path = item.photo.id.path
                    coordinates[path] = item.coordinate
                    if let existing = addresses[path], !existing.formatted.isEmpty {
                        addresses[path] = PhotoAddress(name: existing.name, formatted: existing.formatted,
                                                       latitude: item.coordinate.latitude,
                                                       longitude: item.coordinate.longitude)
                    }
                    self.invalidateMetadataRecord(for: item.photo)
                    if let size = sizes[item.photo.id] {
                        self.storage.resize(item.photo, bytes: size)
                    }
                }
                for item in written {
                    if let name = addedLocations[item.photo.id] {
                        addresses[item.photo.id.path] = PhotoAddress(formatted: name,
                                                                    latitude: item.coordinate.latitude,
                                                                    longitude: item.coordinate.longitude)
                    }
                }
                self.workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                self.workspace.addresses = addresses.isEmpty ? nil : addresses
                self.workspace.geocodeCache = cache.isEmpty ? nil : cache
                self.gpxUndo = GPXUndoBatch(changes: written.map { .init(photo: $0.photo, previous: $0.previous) })
                self.footprintRevision += 1
                self.previewRevision += 1
                self.analyticsDirty = true
                self.save()
                if self.searchActive { self.rebuild(keeping: self.selected?.id, fallback: self.index) }
                else { self.select(self.index, remember: false) }
            }
            if !failures.isEmpty {
                let prefix = failures.count == entries.count ? "GPS 写入失败。" : "部分 GPS 未能写入。"
                self.issue = prefix + "\n" + failures.prefix(4).joined(separator: "\n")
            }
        }
        return true
    }

    func cancelGPXWrite() {
        guard gpsTask != nil else { return }
        gpsTask?.cancel()
        if let progress = gpsProgress {
            gpsProgress = JobProgress(title: progress.title, done: progress.done,
                                      total: progress.total, detail: "正在取消…")
        }
    }

    func undoGPXMatch() {
        guard let undo = gpxUndo, !undo.changes.isEmpty,
              !gpsWriting, !moving, !addressWriting, !importing, !exporting, !inBin,
              pending.isEmpty, pendingLabels.isEmpty, pendingFlags.isEmpty else { return }
        let changes = undo.changes
        gpsWriting = true
        gpsProgress = JobProgress(title: "撤销 GPS 匹配", total: changes.count)
        gpsTask = Task { [weak self] in
            guard let self else { return }
            var queue = changes
            var restored: [GPXUndoBatch.Change] = []
            var failed: [GPXUndoBatch.Change] = []
            var failures: [String] = []
            var sizes: [URL: Int64] = [:]
            while !queue.isEmpty {
                if Task.isCancelled { break }
                let change = queue.removeFirst()
                self.gpsProgress = JobProgress(title: "撤销 GPS 匹配",
                                               done: changes.count - queue.count - 1,
                                               total: changes.count)
                do {
                    let size = try await Task.detached(priority: .userInitiated) { () -> Int64 in
                        try GPXSidecarWriter.restore(change.previous, to: change.photo)
                        return StorageIndex.size(of: change.photo)
                    }.value
                    restored.append(change)
                    sizes[change.photo.id] = size
                } catch {
                    failed.append(change)
                    failures.append("\(change.photo.name)：\(error.localizedDescription)")
                }
            }
            self.gpsProgress = nil
            self.gpsWriting = false
            self.gpsTask = nil
            let remaining = queue + failed
            if !restored.isEmpty {
                var coordinates = self.workspace.coordinates ?? [:]
                var addresses = self.workspace.addresses ?? [:]
                for change in restored {
                    let path = change.photo.id.path
                    if let latitude = change.previous.latitude, let longitude = change.previous.longitude,
                       let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                        coordinates[path] = coordinate
                    } else {
                        coordinates.removeValue(forKey: path)
                    }
                    if let location = change.previous.location, !location.isEmpty {
                        addresses[path] = PhotoAddress(formatted: location,
                                                       latitude: change.previous.latitude,
                                                       longitude: change.previous.longitude)
                    } else {
                        addresses.removeValue(forKey: path)
                    }
                    self.invalidateMetadataRecord(for: change.photo)
                    if let size = sizes[change.photo.id] {
                        self.storage.resize(change.photo, bytes: size)
                    }
                }
                self.workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                self.workspace.addresses = addresses.isEmpty ? nil : addresses
                self.gpxUndo = remaining.isEmpty ? nil : GPXUndoBatch(changes: remaining)
                self.footprintRevision += 1
                self.previewRevision += 1
                self.analyticsDirty = true
                self.save()
                if self.searchActive { self.rebuild(keeping: self.selected?.id, fallback: self.index) }
                else { self.select(self.index, remember: false) }
            }
            if !failures.isEmpty {
                self.issue = "部分 GPS 未能撤销。\n" + failures.prefix(4).joined(separator: "\n")
            }
        }
    }

    func openCard(for device: CardTransfer.Device) {
        insertedDevice = nil
        showCard = true
        if !card.copying { card.scan(device) }
    }

    func chooseFolder() {
        guard canImport else { return }
        let dialog = NSOpenPanel()
        dialog.canChooseFiles = false
        dialog.canChooseDirectories = true
        dialog.allowsMultipleSelection = true
        dialog.prompt = "导入"
        dialog.message = "选择一个或多个照片文件夹"
        FolderPanelMemory.configure(dialog)
        let toggle = NSButton(checkboxWithTitle: "同时导入子文件夹", target: nil, action: nil)
        toggle.state = UserDefaults.standard.bool(forKey: "recursive") ? .on : .off
        toggle.sizeToFit()
        dialog.accessoryView = toggle
        dialog.isAccessoryViewDisclosed = true
        if dialog.runModal() == .OK, !dialog.urls.isEmpty {
            FolderPanelMemory.remember(dialog.urls.last ?? dialog.urls[0])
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
        restoringSession = true
        Task {
            await semantic.prepare()
            restoringSession = false
        }
        let urls = arguments.indices.compactMap { i -> URL? in
            guard arguments[i] == "--folder", arguments.indices.contains(i + 1) else { return nil }
            return URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        }
        if !urls.isEmpty { open(urls, recursive: arguments.contains("--recursive")) }
        else if !folders.isEmpty { scan(analyze: false) }
    }

    func open(_ url: URL, recursive: Bool) {
        open([url], recursive: recursive)
    }

    func open(_ urls: [URL], recursive: Bool) {
        guard canImport, !urls.isEmpty else { return }
        restoringSession = false
        workspace.add(urls, recursive: recursive)
        refresh()
    }

    func browse(_ folder: Workspace.Folder?) {
        changeScope(folder?.id, bin: false)
    }

    func browseBin() {
        changeScope(nil, bin: true)
    }

    // The catalog already contains every imported folder, including nested folders.
    private func changeScope(_ root: URL?, bin: Bool) {
        guard !busy else { return }
        workspace.active = root
        workspace.position.inBin = bin
        guard !importing else { return } // The pending scan applies the latest scope.
        endSelection()
        comparison = nil
        clearSearch()
        filter = PhotoFilter()
        applyScope()
        refreshOptions()
        rememberSelection()
    }

    private func applyScope() {
        let root = workspace.active
        let resume = workspace.position
        let catalog = storage
        photos = root == nil ? allPhotos : allPhotos.filter { catalog.includes($0, root: root) }
        discarded = root == nil ? allDiscarded : allDiscarded.filter { catalog.includes($0, root: root, discarded: true) }
        inBin = resume.inBin
        updateBurstVisibility()
        lastPosition = restoredIndex(resume.photo, fallback: resume.index, in: photos)
        let id = inBin ? resume.discarded : resume.photo
        select(restoredIndex(id, fallback: inBin ? resume.binIndex : lastPosition, in: items), remember: false)
    }

    func remove(_ folder: Workspace.Folder) {
        guard !busy, !exporting else { return }
        let nested = workspace.folders.contains { $0.id != folder.id && $0.recursive && folder.id.pathComponents.starts(with: $0.id.pathComponents) }
        if nested { workspace.exclude(folder.id) } else { workspace.remove(folder) }
        unavailable.remove(folder.id)
        scan(analyze: false)
    }

    func refresh() {
        restoringSession = false
        scan(analyze: true)
    }

    private func scan(analyze: Bool) {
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
        let excluded = workspace.excluded ?? []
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
                        try Catalog.scan(sources, excluded: excluded) { count in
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
                allPhotos = catalog.allPhotos
                allDiscarded = catalog.allDiscarded
                analyticsDirty = true
                footprintRevision += 1
                savedIndices = [:]
                removedGroups = [:]
                importMoves = [:]
                ratings = [:]
                labels = [:]
                flags = [:]
                written = []
                applyScope()
                if let navigated, let i = items.firstIndex(where: { $0.id == navigated }) {
                    select(i, remember: false)
                }
                importing = false
                if !currentOffline && !sources.isEmpty { rememberSelection() }
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                needsBurstAnalysis = analyze
                loadRatings(allPhotos + allDiscarded)
                if analyze {
                    warmCache(allPhotos)
                    scheduleAnalytics()
                } else if mode == .dashboard { scheduleAnalytics() }
                startSearchIndex(cachedOnly: !analyze)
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
        guard allPhotos.contains(where: { $0.id == id }) else { return }
        if !photos.contains(where: { $0.id == id }) { browse(nil) }
        mode = .preview
        grid = false
        if let group = burstGroup(for: Photo(preview: id)), hiddenBursts.contains(id) { toggleBurst(group.id) }
        if let index = items.firstIndex(where: { $0.id == id }) { select(index) }
    }

    // MARK: - Analytics background task

    /// Manual refresh from the dashboard toolbar.
    func refreshAnalytics() {
        scheduleAnalytics()
    }

    private static func loadAnalyticsSnapshot(from url: URL) -> AnalyticsSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AnalyticsSnapshot.self, from: data)
    }

    private func saveAnalyticsSnapshot(_ snapshot: AnalyticsSnapshot, version: Int) {
        let url = analyticsFile
        let store = analyticsStore
        Task.detached(priority: .utility) {
            await store.save(snapshot, version: version, to: url)
        }
    }

    /// Imports, exports, explicit dashboard refresh and each dashboard visit start a full pass.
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
        while importing || readingRatings || moving {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, generation == analyticsGeneration else { return }
        }
        guard !Task.isCancelled, generation == analyticsGeneration else { return }
        analyticsDirty = false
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
        analyticsProgress = nil
        analyticsTask = nil
        saveAnalyticsSnapshot(built, version: generation)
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

    /// Switches to the merged preview view with a filter, used by heat-map day and lens drill-downs.
    func applyQuickFilter(_ filter: PhotoFilter) {
        guard !busy, !exporting else { return }
        if inBin { toggleBin() }
        mode = .preview
        searchQuery = ""
        self.filter = filter
    }

    private func warmCache(_ batch: [Photo]) {
        guard !batch.isEmpty else { return }
        let disk = cache.disk
        warmTask = Task(priority: .utility) {
            let targets = await disk.missing(batch)
            guard !Task.isCancelled else { return }
            guard !targets.isEmpty else {
                cacheProgress = nil
                return
            }
            let total = targets.count
            cacheProgress = JobProgress(title: "生成预览缓存", total: total)
            var done = 0
            for target in targets {
                guard !Task.isCancelled else { return }
                if target.thumbnail {
                    await disk.warm(target.url, kind: .thumbnails)
                    guard !Task.isCancelled else { return }
                }
                if target.preview {
                    await disk.warm(target.url, kind: .previews)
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
        gpsTask?.cancel()
        gpsTask = nil
        gpsWriting = false
        gpsProgress = nil
        scanTask?.cancel()
        optionsTask?.cancel()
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
        let metadata = captures
        let values = source.compactMap { metadata[$0.id] }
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
            return
        }
        readingRatings = true
        let store = metadataStore
        // Capture versions before the first suspension, including cache reads and earlier chunks.
        let labelVersions = labelVersion
        let flagVersions = flagVersion
        readTask = Task {
            var addressesChanged = false
            var coordinates = workspace.coordinates ?? [:]
            var coordinatesChanged = false
            defer {
                if !Task.isCancelled {
                    refreshOptions()
                    readingRatings = false
                    metadataProgress = nil
                    finishImportReads()
                    presentNewMetadataConflictsIfNeeded()
                    if coordinatesChanged {
                        workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                    }
                    if addressesChanged || coordinatesChanged { save() }
                    footprintRevision += 1
                }
            }
            if !metadataLoaded {
                metadataRecords = await Task.detached(priority: .utility) { store.load() }.value
                metadataLoaded = true
            }
            let fingerprints = await Task.detached(priority: .utility) {
                var result: [URL: (file: FileFingerprint, sidecar: FileFingerprint?)] = [:]
                result.reserveCapacity(all.count)
                for photo in all {
                    if let fingerprint = FileFingerprint.read(photo.preview) {
                        let sidecar = SidecarStore.existingURL(for: photo.raw ?? photo.preview)
                        result[photo.id] = (fingerprint, sidecar.flatMap(FileFingerprint.read))
                    }
                }
                return result
            }.value
            guard !Task.isCancelled else { return }

            var cachedGroups: [URL: [Photo]] = [:]
            var misses: [Photo] = []
            var missFingerprints: [String: FileFingerprint] = [:]
            for photo in all {
                let key = photo.preview.path
                let current = fingerprints[photo.id]
                if let fingerprint = current?.file,
                   let record = metadataRecords[key],
                   record.fingerprint == fingerprint,
                   record.sidecarChecked == true,
                   record.coordinatesChecked == true,
                   record.sidecarFingerprint == current?.sidecar {
                    apply(record, to: photo, labelVersionAtStart: labelVersions[photo.id],
                          flagVersionAtStart: flagVersions[photo.id])
                    if let latitude = record.latitude, let longitude = record.longitude,
                       let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                        if coordinates[photo.id.path] != coordinate {
                            coordinates[photo.id.path] = coordinate
                            coordinatesChanged = true
                        }
                    } else if coordinates.removeValue(forKey: photo.id.path) != nil {
                        coordinatesChanged = true
                    }
                    if !needsBurstAnalysis, let group = record.burstID {
                        cachedGroups[group, default: []].append(photo)
                    }
                } else {
                    misses.append(photo)
                    if let fingerprint = current?.file { missFingerprints[key] = fingerprint }
                }
            }
            if !cachedGroups.isEmpty {
                var active: [BurstGroup] = []
                for (id, group) in cachedGroups {
                    let members = group.filter { RecycleBin.cachePath(for: $0.id) == $0.id.path }
                    active.append(BurstGroup(id: id, members: members))
                    for moved in group where RecycleBin.cachePath(for: moved.id) != moved.id.path {
                        let original = Photo(preview: URL(filePath: RecycleBin.cachePath(for: moved.id)),
                                             raw: moved.raw.map { URL(filePath: RecycleBin.cachePath(for: $0)) })
                        removedGroups[moved.id] = BurstGroup(id: id, members: members + [original])
                    }
                }
                setBursts(active, persist: false)
            }
            updateMatches()
            guard !misses.isEmpty else { return }

            metadataProgress = JobProgress(title: "读取拍摄信息", total: misses.count)
            var done = 0
            for start in stride(from: 0, to: misses.count, by: 96) {
                guard !Task.isCancelled else { return }
                let chunk = misses[start..<min(start + 96, misses.count)].compactMap { currentImportPhoto($0) }
                guard !chunk.isEmpty else { continue }
                let batchURLs = chunk.map(\.preview)
                let storedAddresses = workspace.addresses ?? [:]
                do {
                    let outcome = try await Task.detached(priority: .utility) { () -> (SidecarMigrator.Batch, [URL: SidecarMetadata], [URL: FileFingerprint]) in
                        let batch = try RatingStore.readBatch(batchURLs)
                        let migrated = SidecarMigrator.migrate(photos: chunk, batch: batch, storedAddresses: storedAddresses)
                        var sidecars: [URL: FileFingerprint] = [:]
                        for photo in chunk {
                            sidecars[photo.id] = SidecarStore.existingURL(for: photo.raw ?? photo.preview).flatMap(FileFingerprint.read)
                        }
                        return (batch, migrated, sidecars)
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
                    for photo in chunk {
                        let source = photo.id
                        let current = currentImportPhoto(photo) ?? photo
                        let url = current.id
                        if let sidecar = batch.sidecarMetadata[source],
                           let embedded = batch.embedded[source],
                           let conflict = MetadataConflictDetector.detect(
                            photo: current, sidecar: sidecar, embedded: embedded,
                            resolution: workspace.metadataResolutions?[url.path]
                                ?? workspace.metadataResolutions?[source.path]) {
                            conflictsByPhoto[url] = conflict
                        } else {
                            conflictsByPhoto.removeValue(forKey: url)
                        }
                        if let capture = batch.captures[source] { captures[url] = capture }
                        if let rating = batch.ratings[source], !written.contains(url) { ratings[url] = rating }
                        if labelVersion[source] == labelVersions[source], batch.sidecars.contains(source) || batch.labels[source] != nil {
                            labels[url] = batch.labels[source]
                        }
                        if flagVersion[source] == flagVersions[source], batch.sidecars.contains(source) || batch.flags[source] != nil {
                            flags[url] = batch.flags[source] == .unflagged ? nil : batch.flags[source]
                        }
                        if let meta = batch.addresses[source], let latitude = meta.latitude,
                           let longitude = meta.longitude,
                           let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                            if coordinates[url.path] != coordinate {
                                coordinates[url.path] = coordinate
                                coordinatesChanged = true
                            }
                        } else if coordinates.removeValue(forKey: url.path) != nil {
                            coordinatesChanged = true
                        }
                        guard batch.sidecars.contains(source) else { continue }
                        let incoming = batch.addresses[source]?.address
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
                    metadataConflicts = conflictsByPhoto.values.sorted {
                        $0.photo.name.localizedStandardCompare($1.photo.name) == .orderedAscending
                    }
                    var wroteRecords = false
                    for photo in chunk {
                        guard let url = currentImportPhoto(photo)?.id else { continue }
                        if conflictsByPhoto[url] != nil {
                            if metadataRecords.removeValue(forKey: url.path) != nil { wroteRecords = true }
                            continue
                        }
                        guard pending[photo.id] == nil, !written.contains(photo.id),
                              pendingLabels[photo.id] == nil, pendingFlags[photo.id] == nil,
                              labelVersion[photo.id] == labelVersions[photo.id],
                              flagVersion[photo.id] == flagVersions[photo.id],
                              let fingerprint = missFingerprints[photo.preview.path],
                              let capture = batch.captures[photo.id],
                              let rating = ratings[url] else { continue }
                        let meta = batch.addresses[photo.id]
                        metadataRecords[url.path] = MetadataRecord(fingerprint: fingerprint, rating: rating,
                            capture: capture, label: labels[url], flag: flags[url], sidecarChecked: true,
                            sidecarFingerprint: outcome.2[photo.id],
                            latitude: meta?.latitude, longitude: meta?.longitude,
                            coordinatesChecked: true)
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

    private func presentNewMetadataConflictsIfNeeded() {
        let fresh = metadataConflicts.filter { !presentedConflictSignatures.contains($0.signature) }
        guard !fresh.isEmpty else { return }
        for item in fresh { presentedConflictSignatures.insert(item.signature) }
        if !showMetadataConflicts { showMetadataConflicts = true }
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
        let store = metadataStore
        metadataSaveTask?.cancel()
        metadataSaveTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let records = metadataRecords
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
        let coordinate = workspace.coordinates?[photo.id.path]
        if var record = metadataRecords[photo.preview.path] {
            record.fingerprint = fingerprint
            record.rating = rating
            record.sidecarChecked = true
            record.sidecarFingerprint = sidecarFingerprint
            record.latitude = coordinate?.latitude
            record.longitude = coordinate?.longitude
            record.coordinatesChecked = true
            metadataRecords[photo.preview.path] = record
        } else if let capture = captures[photo.id] {
            metadataRecords[photo.preview.path] = MetadataRecord(fingerprint: fingerprint,
                                                                 rating: rating, capture: capture,
                                                                 label: labels[photo.id], flag: flags[photo.id],
                                                                 sidecarChecked: true,
                                                                 sidecarFingerprint: sidecarFingerprint,
                                                                 latitude: coordinate?.latitude,
                                                                 longitude: coordinate?.longitude,
                                                                 coordinatesChecked: true)
        }
        saveMetadataCache()
    }

    private func moveMetadataRecord(from old: Photo, to new: Photo) {
        guard metadataLoaded else { return }
        guard let record = metadataRecords.removeValue(forKey: old.preview.path) else { return }
        metadataRecords[new.preview.path] = record
        saveMetadataCache()
    }

    func select(_ position: Int, remember: Bool = true) {
        quickFinished = false
        decision = nil
        let previous = selected?.id
        index = max(0, min(items.count - 1, position))
        if previous != selected?.id { quickHintPhoto = nil }
        let visible = items
        let nearby: [URL] = [0, 1, -1, 2, -2].compactMap { distance in
            let i = index + distance
            return visible.indices.contains(i) ? visible[i].id : nil
        }
        if !grid && !comparing && mode != .dashboard { cache.focus(nearby) }
        if remember && !importing { rememberSelection() }
        if browsing { activateQuickHintIfNeeded() }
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
        select(inBin ? 0 : lastPosition)
        if browsing { activateQuickHintIfNeeded() }
    }

    func rate(_ stars: Int) {
        guard canEditSelection else { return }
        for photo in editTargets { rate(stars, for: photo) }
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
                    analyticsDirty = true
                    footprintRevision += 1
                } catch {
                    analyticsDirty = true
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

    @ObservationIgnored private var removedGroups: [URL: BurstGroup] = [:]
    @ObservationIgnored private var optionsTask: Task<Void, Never>?

    private func deferOptionsRefresh() {
        optionsTask?.cancel()
        optionsTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            self?.refreshOptions()
        }
    }

    private struct Removal {
        let photo: Photo
        let slot: Int?
        let allSlot: Int?
        let marked: Bool
        let group: BurstGroup?
    }
    @ObservationIgnored private var removals: [Removal] = []
    private var drainingTrash = false

    func discard(animate: Bool) {
        guard canMove, let photo = selected else { return }
        discard(photo: photo, animate: animate)
    }

    func discard(photo: Photo, animate: Bool = false) {
        guard canDiscard(photo), !inBin else { return }
        let slot = photos.indices.contains(index) && photos[index] == photo ? index : photos.firstIndex(of: photo)
        let allSlot = slot.flatMap { allPhotos.indices.contains($0) && allPhotos[$0] == photo ? $0 : nil }
            ?? allPhotos.firstIndex(of: photo)
        guard slot != nil || allSlot != nil else { return }
        let wasSelected = selected?.id == photo.id
        let lastQuickPhoto = quick && !comparing && !grid && wasSelected && index + 1 == items.count
        let nextID = wasSelected ? nil : selected?.id
        removals.append(Removal(photo: photo, slot: slot, allSlot: allSlot,
                                marked: marked.remove(photo.id) != nil, group: burstGroup(for: photo)))
        anchor = nil
        if animate { deletion += 1 }
        if let allSlot { allPhotos.remove(at: allSlot) }
        if workspace.active == nil { photos = allPhotos }
        else if let slot { photos.remove(at: slot) }
        visualResults.removeAll { $0.id == photo.id }
        visualScores.removeValue(forKey: photo.id)
        removeFromBursts(photo.id)
        removeComparisonPhoto(photo.id)
        if filter.active || searchActive {
            filtered.removeAll { $0.id == photo.id }
        }
        let position = wasSelected ? index : (nextID.flatMap { id in items.firstIndex { $0.id == id } } ?? index)
        select(position, remember: false)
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
            deferOptionsRefresh()
            rememberSelection()
        }
        while let removal = removals.first {
            let photo = removal.photo
            do {
                let moved = try await Task.detached(priority: .userInitiated) { try RecycleBin.discard(photo) }.value
                removals.removeFirst()
                savedIndices[moved.id] = removal.allSlot
                removedGroups[moved.id] = removal.group
                fileRevision &+= 1
                storage.move(photo, to: moved, restoring: false)
                allDiscarded.insert(moved, at: 0)
                if workspace.active == nil { discarded = allDiscarded }
                else if removal.slot != nil { discarded.insert(moved, at: 0) }
                transferState(from: photo, to: moved)
                analyticsDirty = true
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
                    if let group = entry.group { reattach(group) }
                }
                removals.removeAll()
                updateBurstVisibility()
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
            analyticsDirty = true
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

    private func binTargets(_ clicked: Photo?) -> [Photo] {
        guard inBin else { return [] }
        if let clicked, !marked.contains(clicked.id) { return [clicked] }
        if selecting { return discarded.filter { marked.contains($0.id) } }
        return selected.map { [$0] } ?? []
    }

    func restoreSelection(_ clicked: Photo? = nil) {
        processBin(binTargets(clicked), restoring: true)
    }

    func restore(_ photo: Photo) {
        processBin([photo], restoring: true)
    }

    func requestDeletePermanently(_ photo: Photo? = nil) {
        guard inBin, !busy, !importing else { return }
        deleteCandidates = binTargets(photo)
    }

    func deletePermanently(_ photo: Photo) { deletePermanently([photo]) }

    func deletePermanently(_ confirmed: [Photo]) {
        deleteCandidates = []
        guard inBin else { return }
        processBin(confirmed, restoring: false)
    }

    /// Freeze the targets before touching disk. A failed move leaves the entry selected for retry.
    private func processBin(_ targets: [Photo], restoring: Bool) {
        guard !busy, !importing, !targets.isEmpty else { return }
        let requested = Set(targets)
        let batch = discarded.filter { requested.contains($0) }
        guard !batch.isEmpty else { return }
        moving = true
        Task {
            defer { moving = false }
            var completed = Set<URL>()
            var failures: [String] = []
            var restored: URL?
            for photo in batch {
                do {
                    if restoring {
                        let original = try await Task.detached(priority: .userInitiated) {
                            try RecycleBin.restore(photo)
                        }.value
                        restored = acceptRestored(original, from: photo)
                    } else {
                        try await Task.detached(priority: .userInitiated) { try RecycleBin.delete(photo) }.value
                        ledger.recordDeletion(bytes: storage.sizes[photo.id] ?? 0,
                                              folder: StorageIndex.parent(photo, true).path)
                        storage.remove(photo, discarded: true)
                        forget(photo)
                    }
                    completed.insert(photo.id)
                    fileRevision &+= 1
                } catch {
                    failures.append("\(photo.name)：\(error.localizedDescription)")
                }
            }
            if !completed.isEmpty {
                let current = selected?.id
                discarded.removeAll { completed.contains($0.id) }
                allDiscarded.removeAll { completed.contains($0.id) }
                marked.subtract(completed)
                if marked.isEmpty { endSelection() }
                if restoring {
                    let root = workspace.active
                    let catalog = storage
                    photos = root == nil ? allPhotos : allPhotos.filter { catalog.includes($0, root: root) }
                    lastPosition = restoredIndex(restored, fallback: lastPosition, in: photos)
                } else { saveLedger() }
                analyticsDirty = true
                refreshOptions()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
                rebuild(keeping: inBin ? current : restored, fallback: inBin ? index : lastPosition)
                rememberSelection()
            }
            if !failures.isEmpty { issue = failures.prefix(3).joined(separator: "\n") }
        }
    }

    private func acceptRestored(_ original: Photo, from photo: Photo) -> URL {
        let slot = min(savedIndices.removeValue(forKey: photo.id) ?? allPhotos.count, allPhotos.count)
        // RAW-only cleanup leaves the JPEG in place. Rejoin it in both catalog scopes.
        if original.raw == nil, original.rawSource != nil {
            let stem = original.id.deletingPathExtension()
            if let i = allPhotos.firstIndex(where: {
                $0.hasJPEG && $0.raw == nil && $0.id.deletingPathExtension().path.caseInsensitiveCompare(stem.path) == .orderedSame
            }) {
                let previous = allPhotos[i]
                let merged = Photo(preview: previous.preview, raw: original.preview)
                allPhotos[i] = merged
                storage.mergeRestoredRAW(merged, previous: previous, discarded: photo)
                invalidateMetadataRecord(for: previous)
                forget(photo)
                return merged.id
            }
        }
        allPhotos.insert(original, at: slot)
        storage.move(photo, to: original, restoring: true)
        transferState(from: photo, to: original)
        if let group = removedGroups.removeValue(forKey: photo.id) { reattach(group) }
        return original.id
    }

    private func forget(_ photo: Photo) {
        let id = photo.id
        workspace.transforms?[id.path] = nil
        workspace.addresses?[id.path] = nil
        if workspace.coordinates?.removeValue(forKey: id.path) != nil { footprintRevision += 1 }
        captures[id] = nil
        annotations[id] = nil
        semanticVectors[id] = nil
        featureVectors[id] = nil
        ratings[id] = nil
        labels[id] = nil
        flags[id] = nil
        written.remove(id)
        savedIndices[id] = nil
        removedGroups[id] = nil
        invalidateMetadataRecord(for: photo)
    }

    private func currentImportPhoto(_ photo: Photo) -> Photo? {
        var current = photo
        while let moved = importMoves[current.id] { current = moved }
        return storage.sizes[current.id] == nil ? nil : current
    }

    private func transferState(from old: Photo, to new: Photo) {
        if readingRatings || searchIndexing {
            importMoves[new.id] = nil
            importMoves[old.id] = new
        }
        cache.moved(from: old.id, to: new.id)
        moveMetadataRecord(from: old, to: new)
        if let edit = workspace.transforms?.removeValue(forKey: old.id.path) {
            workspace.transforms?[new.id.path] = edit
        }
        if let address = workspace.addresses?.removeValue(forKey: old.id.path) {
            workspace.addresses?[new.id.path] = address
        }
        if let coordinate = workspace.coordinates?.removeValue(forKey: old.id.path) {
            workspace.coordinates?[new.id.path] = coordinate
            footprintRevision += 1
        }
        captures[new.id] = captures.removeValue(forKey: old.id)
        annotations[new.id] = annotations.removeValue(forKey: old.id)
        semanticVectors[new.id] = semanticVectors.removeValue(forKey: old.id)
        featureVectors[new.id] = featureVectors.removeValue(forKey: old.id)
        labels[new.id] = labels.removeValue(forKey: old.id)
        flags[new.id] = flags.removeValue(forKey: old.id)
        ratings[new.id] = ratings.removeValue(forKey: old.id)
        if written.remove(old.id) != nil { written.insert(new.id) }
    }

    func pick(_ position: Int, modifiers: NSEvent.ModifierFlags) {
        guard items.indices.contains(position) else { select(position); return }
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
        guard !items.isEmpty else { return }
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
        guard !pool.isEmpty else { return [] }
        let desired = max(2, min(4, count))
        let pin = pinned.flatMap { id in pool.firstIndex { $0.id == id } }
        let available = pool.count - (pin == nil ? 0 : 1)
        var result = pin.map { [pool[$0]] } ?? []
        for offset in 0..<min(available, desired - result.count) {
            let i = ((cursor + offset) % available + available) % available
            result.append(pool[i + (i >= (pin ?? pool.count) ? 1 : 0)])
        }
        return result
    }

    func startComparison(_ photos: [Photo], source: PhotoComparison.Source = .manual,
                         pinned: Photo? = nil, cursor: Int = 0, count requestedCount: Int = 4) {
        guard !inBin else { return }
        let pool = Self.uniquePhotos(photos)
        guard pool.count >= 2 else {
            issue = "至少需要两张照片才能对比。"
            return
        }
        if mode == .quick { mode = .preview }
        let desired = requestedCount >= 4 ? 4 : 2
        let count = min(desired, pool.count)
        let pinnedID = pinned.flatMap { candidate in
            pool.contains(where: { $0.id == candidate.id }) ? candidate.id : nil
        }
        let visible = Self.comparisonWindow(pool: pool, pinned: pinnedID, count: count, cursor: cursor)
        comparison = PhotoComparison(source: source, pool: pool, photos: visible,
                                     pinned: pinnedID, kept: [], cursor: cursor, count: count)
    }

    func startBurstComparison(for photo: Photo, count: Int = 4) {
        guard !inBin, let group = burstGroup(for: photo), group.members.count >= 2 else { return }
        startComparison(group.members, source: .burst(group.id), count: count)
    }

    func startVisualComparison(pinned: Photo? = nil, count: Int = 4) {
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
        startComparison(unique, source: .visualSimilarity, pinned: base, count: count)
    }

    func startMarkedComparison(count: Int = 4) {
        let selectedPhotos = currentResults.filter { marked.contains($0.id) }
        guard !selectedPhotos.isEmpty else { return }
        startComparison(selectedPhotos, source: .manual, count: count)
    }

    func compareSelection(count: Int = 4) {
        if marked.count >= 2 { startMarkedComparison(count: count); return }
        guard items.count >= 2 else { return }
        startComparison(items, cursor: index, count: count)
    }

    /// Switches the visible comparison pane count between two and four in place.
    func setComparisonCount(_ requestedCount: Int) {
        guard var state = comparison else { return }
        let desired = requestedCount >= 4 ? 4 : 2
        let count = min(desired, state.pool.count)
        guard count != state.count else { return }
        state.count = count
        comparison = state
        refreshComparisonPhotos()
    }

    /// Shows all photos participating in the comparison whenever more exist than fit above.
    var comparisonShowsStrip: Bool {
        guard let state = comparison else { return false }
        return state.pool.count > state.photos.count
    }

    /// Four-pane candidates around the current cursor, prefetched before switching pane counts.
    var comparisonPrefetchIDs: [URL] {
        guard let state = comparison else { return [] }
        return Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                     count: 4, cursor: state.cursor).map(\.id)
    }

    /// Brings a thumbnail chosen from the comparison strip into the visible window.
    func focusComparison(on photo: Photo) {
        guard var state = comparison, !state.photos.contains(photo) else { return }
        if state.pinned == photo.id { return }
        let candidates = state.pool.filter { $0.id != state.pinned }
        guard let position = candidates.firstIndex(where: { $0.id == photo.id }) else { return }
        state.cursor = position
        comparison = state
        refreshComparisonPhotos()
    }

    func advanceComparison(by delta: Int = 1) {
        guard var state = comparison else { return }
        let candidateCount = state.candidateCount
        guard candidateCount > 1, delta != 0 else { return }
        state.cursor = ((state.cursor + delta) % candidateCount + candidateCount) % candidateCount
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
    }

    var comparisonCanAdvance: Bool {
        guard let state = comparison else { return false }
        let candidateCount = state.candidateCount
        if state.pinned != nil {
            return candidateCount > max(1, state.count - 1)
        }
        return candidateCount > min(state.count, candidateCount)
    }

    var comparisonPositionText: String {
        guard let state = comparison else { return "" }
        let count = state.candidateCount
        guard count > 0 else { return "" }
        let index = ((state.cursor % count) + count) % count + 1
        return "\(index) / \(count)"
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
        state.photos = Self.comparisonWindow(pool: state.pool, pinned: state.pinned,
                                             count: state.count, cursor: state.cursor)
        comparison = state.photos.count >= 2 ? state : nil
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
        if !grid { select(index, remember: false) }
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
        let candidateCount = state.candidateCount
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
        needsBurstAnalysis = false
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
            startSearchIndex(cachedOnly: restoringSession)
        } else {
            semanticQueryTask?.cancel()
            semanticQueryTask = nil
            semanticQuery = nil
            semanticQueryEncoding = false
            clearVisualState()
            if !semanticVectors.isEmpty { semanticVectors = [:] }
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            startSearchIndex(cachedOnly: true)
        }
    }

    private func startSearchIndex(cachedOnly: Bool = false) {
        indexTask?.cancel()
        indexGeneration &+= 1
        let generation = indexGeneration
        let embedder = semantic.activeEmbedder
        let photos = allPhotos + allDiscarded
        let keptCount = allPhotos.count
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
        searchProgress = JobProgress(title: cachedOnly ? "读取搜索索引" : "建立搜索索引", total: photos.count,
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
                let mayAnalyze = !cachedOnly && done < keptCount
                let needsVector = mayAnalyze && embedder != nil && vector == nil && !storedVectorMatches
                let needsAnnotation = mayAnalyze && annotation == nil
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
        func relocated<Value>(_ values: [URL: Value]) -> [URL: Value] {
            guard !importMoves.isEmpty else { return values }
            var result: [URL: Value] = [:]
            for (url, value) in values {
                if let current = currentImportPhoto(Photo(preview: url)) { result[current.id] = value }
            }
            return result
        }
        let batch = relocated(batch)
        let vectors = relocated(vectors)
        let features = relocated(features)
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
        searchProgress = JobProgress(title: searchProgress?.title ?? "建立搜索索引", done: done, total: total,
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
        finishImportReads()
    }

    private func finishImportReads() {
        guard !readingRatings, !searchIndexing else { return }
        importMoves = [:]
        guard needsBurstAnalysis else { return }
        needsBurstAnalysis = false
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

    func setBursts(_ groups: [BurstGroup], persist: Bool = true) {
        var map: [URL: BurstGroup] = [:]
        var membership: [URL: URL] = [:]
        for source in groups where source.members.count >= BurstDetector.minimumFrames {
            let members = coverOrdered(source.members.filter { storage.sizes[$0.id] != nil })
            guard members.count >= BurstDetector.minimumFrames else { continue }
            let group = BurstGroup(id: members[0].id, members: members)
            map[group.id] = group
            for member in group.members { membership[member.id] = group.id }
        }
        if persist && metadataLoaded {
            var changed = false
            for photo in allPhotos {
                let path = photo.id.path
                if metadataRecords[path]?.burstID != membership[photo.id] {
                    metadataRecords[path]?.burstID = membership[photo.id]
                    changed = true
                }
            }
            if changed { saveMetadataCache() }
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
        guard burstCollapseApplies,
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
        let photos = allPhotos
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
            let groups = Self.groupBursts(photos, captures: captures, features: features)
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

    // Reuse group membership on undo. Only touch the affected group, never rerun Vision.
    private func reattach(_ previous: BurstGroup) {
        let members = previous.members.filter { storage.sizes[$0.id] != nil }
        guard members.count >= BurstDetector.minimumFrames else { return }
        let oldIDs = Set(members.compactMap { burstMembership[$0.id] })
        let expanded = !oldIDs.isDisjoint(with: expandedBursts)
        let combined = members + oldIDs.flatMap { bursts[$0]?.members ?? [] }
        for id in oldIDs { bursts[id] = nil; expandedBursts.remove(id) }
        let ordered = coverOrdered(Self.uniquePhotos(combined))
        let group = BurstGroup(id: ordered[0].id, members: ordered)
        bursts[group.id] = group
        for member in ordered { burstMembership[member.id] = group.id }
        if expanded { expandedBursts.insert(group.id) }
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
    }

    nonisolated private static func groupBursts(_ photos: [Photo], captures: [URL: PhotoFilter.Capture],
                                                features: [URL: [Float]]) -> [BurstGroup] {
        // Keep the cover and its members in the same folder when switching scopes.
        let folders = Dictionary(grouping: photos) { $0.preview.deletingLastPathComponent() }
        return folders.values.flatMap { batch in
            BurstDetector.groups(photos: batch, captures: captures) { features[$0] }
        }
    }

    private func scheduleBurstUpdate() {
        burstTask?.cancel()
        let photos = allPhotos
        let captures = self.captures
        let features = featureVectors
        guard !photos.isEmpty, !captures.isEmpty else {
            burstProgress = nil
            setBursts([])
            return
        }
        burstProgress = JobProgress(title: "连拍分组", total: photos.count, detail: "按拍摄时间、机身镜头与画面特征线性分组")
        burstTask = Task.detached(priority: .utility) { [weak self] in
            let groups = Self.groupBursts(photos, captures: captures, features: features)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, !Task.isCancelled else { return }
                self.burstProgress = nil
                self.setBursts(groups)
            }
        }
    }
}
