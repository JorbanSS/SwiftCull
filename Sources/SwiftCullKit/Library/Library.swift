import AppKit
import Observation
import SwiftUI

struct AddressRequest: Identifiable, Sendable {
    let id = UUID()
    let photos: [Photo]
}

struct DateTimeRequest: Identifiable, Sendable {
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

enum PhotoClipboard {
    /// Writes the original photo files (including paired RAW) to the pasteboard as file URLs.
    @MainActor
    static func write(_ photos: [Photo], to pasteboard: NSPasteboard = .general) {
        writeFiles(photos.flatMap(\.files), to: pasteboard)
    }

    @MainActor
    static func writeFiles(_ files: [URL], to pasteboard: NSPasteboard = .general) {
        guard !files.isEmpty else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects(files.map { $0 as NSURL })
    }
}

struct LabelChange: Sendable {
    let id = UUID()
    let value: PhotoColorLabel?
    var committed: PhotoColorLabel?
}

struct FlagChange: Sendable {
    let id = UUID()
    let value: PhotoFlag
    var committed: PhotoFlag?
}

actor AnalyticsSnapshotStore {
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
    @ObservationIgnored private var workspaceStorage = Workspace()
    private var workspaceRevision = 0
    /// Browsing position changes on every navigation; keep it out of the observed workspace snapshot.
    @ObservationIgnored var browsePosition = Workspace.Position()

    var workspace: Workspace {
        get {
            _ = workspaceRevision
            var value = workspaceStorage
            let scope = value.positionScope
            if value.allPositions[scope] != browsePosition {
                var all = value.allPositions
                all[scope] = browsePosition
                value.allPositions = all
            }
            return value
        }
        set {
            workspaceStorage = newValue
            browsePosition = newValue.position
            workspaceRevision &+= 1
        }
    }

    var pinnedSidebar: [SidebarPin] = []

    @ObservationIgnored static let pinnedSidebarKey = "sidebarPinnedItems"

    /// Unified source of truth for the sidebar, preview, quick filter, export, dashboard and creation.
    var currentSource: PhotoSource = .allPhotos {
        didSet { if oldValue != currentSource { history.reset() } }
    }

    @ObservationIgnored let photoLibrary: any PhotoLibraryProviding

    /// Whether the system Photos library is part of 全部照片 and may fetch iCloud originals on demand.
    var includeICloudPhotos: Bool = false {
        didSet {
            guard oldValue != includeICloudPhotos else { return }
            if sessionFile == Workspace.file { PhotoLibraryPath.includeICloud = includeICloudPhotos }
            if includeICloudPhotos {
                beginObservingPhotoLibrary()
                loadPhotoLibrary()
            } else {
                photoLibraryTask?.cancel()
                photoLibraryGeneration &+= 1
                photoLibraryStatus = .off
                photoLibraryPhotos = []
                photoLibraryDiscarded = []
                photoLibraryCaptures = [:]
                photoLibraryCoordinates = [:]
                photoLibrarySizes = [:]
                photoLibraryAssetMap = [:]
                photoLibraryCacheLoaded = false
                if currentSource == .localPhotos || currentSource == .photoLibrary {
                    currentSource = .allPhotos
                    sourceBeforeTrash = .allPhotos
                    workspace.active = nil
                }
                applyPhotoLibraryChange()
            }
        }
    }

    var photoLibraryStatus: PhotoLibraryStatus = .off

    var photoLibraryPhotos: [Photo] = []

    @ObservationIgnored var photoLibraryDiscarded: [Photo] = []

    @ObservationIgnored var photoLibraryCaptures: [URL: PhotoFilter.Capture] = [:]

    @ObservationIgnored var photoLibraryCoordinates: [URL: PhotoCoordinate] = [:]

    @ObservationIgnored var photoLibrarySizes: [URL: Int64] = [:]

    @ObservationIgnored var photoLibraryAssetMap: [String: PhotoLibraryAsset] = [:]

    @ObservationIgnored var photoLibraryCacheLoaded = false

    @ObservationIgnored var pendingPhotoLibraryRatings: [Photo] = []

    @ObservationIgnored let photoLibraryCatalog: PhotoLibraryCatalogStore

    @ObservationIgnored var photoLibraryGeneration = 0

    @ObservationIgnored var photoLibraryTask: Task<Void, Never>?

    @ObservationIgnored let photoLibraryRefresh = DebouncedTask()

    @ObservationIgnored var sourceBeforeTrash: PhotoSource = .allPhotos

    var collections: [PhotoCollection] = []

    @ObservationIgnored let collectionDatabase: CollectionDatabase

    var collectionPrompt: CollectionPrompt?

    var deleteCollectionCandidate: UUID?

    var smartFolderCounts: [SmartFolderID: Int] = [:]

    @ObservationIgnored var smartFolderSets: [SmartFolderID: [Photo]] = [:]

    @ObservationIgnored var smartFolderOrder: [URL: Int] = [:]

    var customSmartCategories: [CustomSmartCategory] = []

    @ObservationIgnored let customSmartCategoryDatabase: CustomSmartCategoryDatabase

    @ObservationIgnored var collectionPhotosCache: [UUID: [Photo]] = [:]

    @ObservationIgnored var collectionCacheKey: CollectionCacheKey?

    @ObservationIgnored var collectionCounts: [UUID: Int] = [:]

    @ObservationIgnored var smartCategoryPrototypes: [SmartFolderID: [Float]] = [:]

    @ObservationIgnored var smartPrototypeTask: Task<Void, Never>?

    @ObservationIgnored var smartPrototypesModel: String?

    @ObservationIgnored var smartPrototypesSignature: String?

    @ObservationIgnored var smartFolderTask: Task<Void, Never>?

    @ObservationIgnored var smartFolderGeneration = 0

    var smartFolderRefreshing = false

    @ObservationIgnored var qualityFindings: [URL: Set<QualityCheck>] = [:]
    @ObservationIgnored var qualityScanned: Set<URL> = []
    var qualityMask = 0
    var qualityPaused = false
    @ObservationIgnored var qualityTask: Task<Void, Never>?
    @ObservationIgnored var qualityGeneration = 0
    @ObservationIgnored let qualityRefresh = DebouncedTask()

    @ObservationIgnored let derivedRefresh = DebouncedTask()

    var storage = StorageIndex()

    /// Every imported photo/discarded photo across all folders, used by the analytics board.
    var allPhotos: [Photo] = [] {
        didSet {
            catalogRevision &+= 1
            people.catalogChanged(self)
            scheduleQualityScan()
        }
    }

    let people: PeopleLibrary

    @ObservationIgnored var catalogRevision = 0

    @ObservationIgnored lazy var lightroom = LightroomBridge(store: editStore)

    var allDiscarded: [Photo] = []

    var ledger: StatsLedger

    @ObservationIgnored let ledgerFile: URL

    var exportedPaths: Set<String> = []

    @ObservationIgnored let exportedFile: URL

    @ObservationIgnored let analyticsFile: URL

    @ObservationIgnored let shutterFile: URL

    @ObservationIgnored let analyticsStore = AnalyticsSnapshotStore()

    var analyticsSnapshot: AnalyticsSnapshot?

    var analyticsProgress: JobProgress? {
        get { activity[.analytics] }
        set { activity[.analytics] = newValue }
    }

    var showReport = false


    var showsFootprintMap = false

    var showExport = false

    var exportTargets: [Photo] = []

    var showShortcutReference = false

    var showShutterCount = false

    var showDuplicateFinder = false

    var duplicateResult: DuplicateScanResult?

    var duplicateScanCancelled = false

    var duplicateRemoving = false

    @ObservationIgnored var duplicateTask: Task<Void, Never>?

    @ObservationIgnored var duplicateGeneration = 0

    @ObservationIgnored var duplicateRemovalTask: Task<Void, Never>?

    /// Full-screen slideshow over the current scope or marked selection; nil when not playing.
    var slideshow: SlideshowSession?

    /// Start options awaiting confirmation in the slideshow sheet.
    var slideshowPrompt: SlideshowRequest?

    @ObservationIgnored var analyticsTask: Task<Void, Never>?

    @ObservationIgnored var analyticsGeneration = 0

    @ObservationIgnored var analyticsDirty = true

    @ObservationIgnored let metadataStore: MetadataCacheStore

    let editStore: EditStore

    @ObservationIgnored var positionVersion: [URL: Int] = [:]

    @ObservationIgnored var syncPriority = Set<URL>()

    @ObservationIgnored var lightroomTask: Task<Void, Never>?
    @ObservationIgnored var lightroomPendingAdds: [String] = []
    @ObservationIgnored var lightroomAddsRevision = -1

    var lightroomMembers: [String: Set<String>] = [:]
    var lightroomStatus = "等待 Lightroom Classic 响应"

    var lightroomEnabled = UserDefaults.standard.object(forKey: "lightroomSync") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(lightroomEnabled, forKey: "lightroomSync")
            configureLightroom()
        }
    }

    var lightroomFoldersEnabled = UserDefaults.standard.object(forKey: "lightroomFoldersSync") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(lightroomFoldersEnabled, forKey: "lightroomFoldersSync")
            configureLightroom()
        }
    }

    @ObservationIgnored var metadataRecords = MetadataRecords()

    var shutterReadings: [URL: ShutterReading] = [:]

    var shutterChecked: Set<URL> = []

    var shutterFailures: [URL: String] = [:]

    var shutterBodies: [ShutterBody] = []

    var shutterSkippedCount = 0

    var shutterScanning = false

    var shutterScanError: String?

    @ObservationIgnored var shutterRequests: Set<URL> = []

    @ObservationIgnored var shutterTasks: [URL: Task<Void, Never>] = [:]

    @ObservationIgnored var shutterScanTask: Task<Void, Never>?

    @ObservationIgnored var shutterScanGeneration = 0

    @ObservationIgnored var metadataLoaded = false

    @ObservationIgnored let metadataSave = DebouncedTask()

    var marked = Set<URL>() { didSet { markedResults = nil } }

    @ObservationIgnored var markedResults: [Photo]?

    var selecting = false

    var readingRatings = false

    @ObservationIgnored var anchor: Int?

    let activity: BackgroundActivity
    let card: CardTransfer
    let backup: BackupManager

    var showCard = false

    var insertedDevice: CardTransfer.Device?

    var scanProgress: JobProgress? {
        get { activity[.scan] }
        set { activity[.scan] = newValue }
    }

    var cacheProgress: JobProgress? {
        get { activity[.cache] }
        set { activity[.cache] = newValue }
    }

    var metadataProgress: JobProgress? {
        get { activity[.metadata] }
        set { activity[.metadata] = newValue }
    }

    @ObservationIgnored var warmTask: Task<Void, Never>?

    var editingExport = false

    var exportOptions = ExportOptions()

    var addressRequest: AddressRequest?

    var dateTimeRequest: DateTimeRequest?

    var dateTimeOverrides: [URL: String] = [:]

    var gpxMatchRequest: GPXMatchRequest?

    var gpxTracks: [GPXArchivedTrack] = []

    @ObservationIgnored let gpxTracksFile: URL

    var gpsProgress: JobProgress? {
        get { activity[.gps] }
        set { activity[.gps] = newValue }
    }

    var gpxUndo: GPXUndoBatch?

    @ObservationIgnored var gpsTask: Task<Void, Never>?

    var gpsWriting = false

    var footprintRevision = 0

    @ObservationIgnored var footprintPhotoCache: [URL: FootprintPhoto] = [:]

    @ObservationIgnored var footprintBuildGeneration = 0

    @ObservationIgnored var footprintSnapshotCache: FootprintDataset?

    @ObservationIgnored var footprintMapCamera: FootprintMapCamera?

    @ObservationIgnored var footprintIncrementalRebuildCount = 0

    var exporting = false

    var unavailable: Set<URL> = []

    let sessionFile: URL

    @ObservationIgnored let workspaceDatabase: WorkspaceDatabase

    @ObservationIgnored let saveDebouncer = DebouncedTask()

    @ObservationIgnored let workspaceQueue = DispatchQueue(label: "SwiftCull.workspace", qos: .utility)

    @ObservationIgnored var started = false

    @ObservationIgnored var restoringSession = false

    @ObservationIgnored var scanTask: Task<Void, Never>?

    @ObservationIgnored var scanGeneration = 0

    var photos: [Photo] = [] {
        didSet {
            collapsedPhotos = nil
            markedResults = nil
            photoPositions = nil
            pairedPhotos = nil
            lowStarCounts = nil
        }
    }

    @ObservationIgnored var photoPositions: [URL: Int]?

    @ObservationIgnored var collapsedPhotos: [Photo]?

    var discarded: [Photo] = [] { didSet { markedResults = nil } }

    var index = 0

    var inBin = false

    var importing = false

    @ObservationIgnored var fileRevision = 0


    // Restores and RAW cleanup need exclusive access. Queued discards only own their targets.
    var exclusiveMove = false

    var moving: Bool { exclusiveMove || drainingTrash }

    var addressWriting = false

    var dateTimeWriting = false

    var previewRevision = 0

    var pending: [URL: Int] = [:] { didSet { lowStarCounts = nil } }

    var ratings: [URL: Int] = [:] { didSet { lowStarCounts = nil } }

    var labels: [URL: PhotoColorLabel] = [:]

    var pendingLabels: [URL: LabelChange] = [:]

    @ObservationIgnored var labelWriter: Task<Void, Never>?

    @ObservationIgnored var labelVersion: [URL: Int] = [:]

    var flags: [URL: PhotoFlag] = [:]

    var pendingFlags: [URL: FlagChange] = [:]

    @ObservationIgnored var flagWriter: Task<Void, Never>?

    @ObservationIgnored var flagVersion: [URL: Int] = [:]

    var cache: PreviewCache

    var deletion = 0

    /// `.quick` is retained as a compatibility alias for the merged preview workspace.
    enum Mode { case export, preview, quick, dashboard, creation }

    var browsing: Bool { mode == .preview || mode == .quick }

    var autoAdvanceAfterMark = true {
        didSet {
            guard oldValue != autoAdvanceAfterMark else { return }
            UserDefaults.standard.set(autoAdvanceAfterMark, forKey: PhotoEditPreferences.autoAdvanceAfterMarkKey)
        }
    }

    var previewGrid = false

    var exportGrid = true

    var binGrid = true

    var mode = Mode.preview {
        didSet {
            guard mode != oldValue else { return }
            if mode == .dashboard || mode == .creation || mode == .export { showsFootprintMap = false }
            if mode == .dashboard && (analyticsDirty || analyticsSnapshot == nil) && analyticsTask == nil {
                scheduleAnalytics()
            }
            quickFinished = false
            decision = nil
            if !browsing { quickHintPhoto = nil }
            if !browsing && mode != .export { comparison = nil }
            if !grid {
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
        showsFootprintMap = false
        mode = .preview
        if !inBin { toggleBin() }
    }

    var quick: Bool { browsing && !inBin }

    enum Decision: Equatable, Sendable { case discard, keep }

    var history = BrowseHistory()

    var quickFinished = false

    var decision: Decision?

    var quickHintPhoto: URL?

    @ObservationIgnored var quickHintShown = false

    func activateQuickHintIfNeeded() {
        guard browsing, !inBin, !quickHintShown, let selected else { return }
        quickHintShown = true
        quickHintPhoto = selected.id
    }

    func requestDecision(_ action: Decision, animate: Bool) {
        guard canMove, !inBin, !slideshowActive else { return }
        if quick && !comparing && !grid {
            // A second key press commits the outgoing card instead of restarting its animation.
            if decision == .discard, action == .discard {
                discard(animate: false)
                guard canMove else { return }
            }
            decision = action
        } else if action == .discard {
            discard(animate: false)
        } else if action == .keep, items.indices.contains(index + 1) {
            keepCurrentPhoto()
        }
    }

    var cameras = Set<String>()

    var lenses = Set<String>()

    var days = Set<String>()

    var exportPhotos: [Photo] {
        guard selecting else { return currentResults }
        let ids = marked
        let results = currentResults
        guard !ids.isEmpty else { return [] }
        if let markedResults { return markedResults }
        let matches = results.filter { ids.contains($0.id) }
        markedResults = matches
        return matches
    }

    /// Single photo normally, or every marked photo in the active multi-selection.
    var editTargets: [Photo] {
        guard !inBin, !comparing, mode != .dashboard, !showsFootprintMap else { return [] }
        return selecting ? exportPhotos : selected.map { [$0] } ?? []
    }

    var editRating: Int {
        let edits = pending
        let stars = ratings
        return commonEditValue { edits[$0.id] ?? stars[$0.id] ?? 0 } ?? 0
    }

    var editLabel: PhotoColorLabel? {
        let values = labels
        return commonEditValue { values[$0.id] }
    }

    var editFlag: PhotoFlag? {
        let values = flags
        return commonEditValue { values[$0.id] == .unflagged ? nil : values[$0.id] }
    }

    func commonEditValue<Value: Equatable>(_ value: (Photo) -> Value?) -> Value? {
        let targets = editTargets
        guard let first = targets.first, let expected = value(first) else { return nil }
        return targets.dropFirst().allSatisfy { value($0) == expected } ? expected : nil
    }

    var hasEditLabel: Bool { editTargets.contains { labels[$0.id] != nil } }

    var hasEditFlag: Bool { editTargets.contains { flags[$0.id] != nil && flags[$0.id] != .unflagged } }

    var captures: [URL: PhotoFilter.Capture] = [:]

    var filtered: [Photo] = [] { didSet { markedResults = nil } }

    var filter = PhotoFilter() {
        didSet {
            guard oldValue != filter, oldValue.active || filter.active || searchActive else { return }
            let previous = (oldValue.active || searchActive) ? filtered : source
            let id = previous.indices.contains(index) ? previous[index].id : nil
            endSelection()
            rebuild(keeping: id, fallback: 0, replacingQuery: true)
        }
    }

    var deleteCandidates: [Photo] = []

    var deleteCandidate: Photo? { deleteCandidates.first }

    var issue: String?

    var showInspector = true

    var showFilmstrip = true

    // MARK: Search and burst state
    @ObservationIgnored let indexStore: SearchIndexStore

    let semantic: SemanticSearchManager

    @ObservationIgnored var indexTask: Task<Void, Never>?

    @ObservationIgnored var burstTask: Task<Void, Never>?

    @ObservationIgnored var needsBurstAnalysis = false

    @ObservationIgnored var indexGeneration = 0

    var annotations: [URL: SearchAnnotation] = [:]

    var semanticVectors: [URL: [Float]] = [:]

    /// Vision feature prints cached in the search index, kept in memory for fast O(N) burst grouping.
    @ObservationIgnored var featureVectors: [URL: [Float]] = [:]

    var burstProgress: JobProgress? {
        get { activity[.bursts] }
        set { activity[.bursts] = newValue }
    }

    var parsedSearch: SearchQuery?

    var searchFallback = false

    var searchProgress: JobProgress? {
        get { activity[.search] }
        set { activity[.search] = newValue }
    }

    var searchIndexing = false

    var semanticQueryEncoding = false

    @ObservationIgnored var semanticQuery: (text: String, vector: [Float])?

    @ObservationIgnored var semanticQueryTask: Task<Void, Never>?

    var duplicateProgress: JobProgress? {
        get { activity[.duplicates] }
        set { activity[.duplicates] = newValue }
    }

    var duplicateScanning: Bool { duplicateProgress != nil }

    var visualReference: Photo?

    var visualSearching = false

    var visualThreshold: Float = VisualSimilarity.absoluteFloor

    var visualResults: [Photo] = []

    var visualScores: [URL: Float] = [:]

    @ObservationIgnored var visualReferenceVector: [Float]?

    @ObservationIgnored var visualTask: Task<Void, Never>?

    @ObservationIgnored var rankingTask: Task<Void, Never>?

    @ObservationIgnored var visualAutoCompare = false

    var comparison: PhotoComparison?

    var comparing: Bool { comparison != nil }

    @ObservationIgnored var lastSearchRebuild: ContinuousClock.Instant?

    var collapseBursts = (UserDefaults.standard.object(forKey: "collapseBursts") as? Bool ?? true) {
        didSet {
            guard oldValue != collapseBursts else { return }
            UserDefaults.standard.set(collapseBursts, forKey: "collapseBursts")
            let keep = selected?.id
            let changed = updateBurstVisibility()
            if changed { rebuild(keeping: keep, fallback: index) }
        }
    }

    var bursts: [URL: BurstGroup] = [:]

    var burstMembership: [URL: URL] = [:]

    var expandedBursts: Set<URL> = []

    var hiddenBursts: Set<URL> = [] {
        didSet { collapsedPhotos = nil }
    }

    var searchQuery = "" {
        didSet {
            guard oldValue != searchQuery else { return }
            if !searchQuery.isEmpty { clearVisualState() }
            parsedSearch = SearchQuery.parse(searchQuery)
            scheduleSemanticQuery()
            let keep = selected?.id
            rebuild(keeping: keep, fallback: 0, replacingQuery: true)
        }
    }

    var searchActive: Bool { parsedSearch != nil || visualSearchActive }

    var visualSearchActive: Bool { visualReference != nil }

    var searchSummary: String { parsedSearch?.summaryText ?? "" }

    var semanticSearchEngaged: Bool { semanticQuery != nil }

    var currentResults: [Photo] { (filter.active || searchActive) ? filtered : source }

    var burstCollapseApplies: Bool {
        collapseBursts && !inBin && !filter.active && !searchActive && !currentSource.isPeople && !isQualitySource
    }

    @ObservationIgnored var lastPosition = 0

    @ObservationIgnored var readTask: Task<Void, Never>?

    @ObservationIgnored var writer: Task<Void, Never>?

    @ObservationIgnored var written: Set<URL> = []

    init(sessionFile: URL = Workspace.file, disk: DiskCache = DiskCache(),
         indexStore: SearchIndexStore = SearchIndexStore(),
         semantic: SemanticSearchManager = SemanticSearchManager(),
         cardHistoryURL: URL = CardHistoryStore.file,
         photoLibrary: any PhotoLibraryProviding = SystemPhotoLibraryProvider.shared,
         autoAdvanceAfterMark: Bool? = nil) {
        self.photoLibrary = photoLibrary
        self.autoAdvanceAfterMark = autoAdvanceAfterMark
            ?? (UserDefaults.standard.object(forKey: PhotoEditPreferences.autoAdvanceAfterMarkKey) as? Bool ?? true)
        self.sessionFile = sessionFile
        self.photoLibraryCatalog = PhotoLibraryCatalogStore(
            file: sessionFile.deletingLastPathComponent().appending(path: "PhotoLibraryCatalog.plist"))
        self.includeICloudPhotos = sessionFile == Workspace.file ? PhotoLibraryPath.includeICloud : false
        self.workspaceDatabase = WorkspaceDatabase(file: sessionFile)
        self.editStore = EditStore(session: sessionFile)
        let directory = sessionFile.deletingLastPathComponent()
        people = PeopleLibrary(directory: directory)
        let database = CollectionDatabase(file: sessionFile)
        self.collectionDatabase = database
        self.collections = (try? database.load()) ?? []
        let categoryDatabase = CustomSmartCategoryDatabase(file: sessionFile)
        self.customSmartCategoryDatabase = categoryDatabase
        self.customSmartCategories = (try? categoryDatabase.load()) ?? []
        self.gpxTracksFile = directory.appending(path: "GPXTracks.json", directoryHint: .notDirectory)
        let ledgerURL = directory.appending(path: "StatsLedger.json")
        self.ledgerFile = ledgerURL
        self.ledger = StatsLedger.load(from: ledgerURL)
        let exportedURL = sessionFile.deletingLastPathComponent().appending(path: "Exported.json")
        self.exportedFile = exportedURL
        self.analyticsFile = directory.appending(path: "AnalyticsSnapshot.json", directoryHint: .notDirectory)
        let shutterURL = directory.appending(path: "ShutterSnapshot.json", directoryHint: .notDirectory)
        self.shutterFile = shutterURL
        if let data = try? Data(contentsOf: exportedURL),
           let list = try? JSONDecoder().decode([String].self, from: data) {
            self.exportedPaths = Set(list)
        }
        self.indexStore = indexStore
        self.semantic = semantic
        self.metadataStore = MetadataCacheStore(root: disk.root.appending(path: "Metadata", directoryHint: .isDirectory))
        let previewCache = PreviewCache(disk: disk)
        previewCache.disk.photoProvider = photoLibrary
        cache = previewCache
        let activity = BackgroundActivity()
        self.activity = activity
        backup = BackupManager(databaseDirectory: directory, activity: activity)
        card = CardTransfer(ledgerFile: sessionFile.deletingLastPathComponent()
            .appending(path: "CardLedger.json", directoryHint: .notDirectory), historyURL: cardHistoryURL,
            activity: activity)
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
        if let data = try? Data(contentsOf: shutterURL),
           let snapshot = try? JSONDecoder().decode(ShutterSnapshot.self, from: data) {
            self.shutterBodies = ShutterBody.merged(snapshot.bodies)
            self.shutterSkippedCount = snapshot.skippedCount
        }
        activity.setCancelHandler(.quality, control: .pause) { [weak self] in self?.pauseQualityScan() }
        semantic.connectActivity(activity)
        activity.setCancelHandler(.gps) { [weak self] in self?.cancelGPXWrite() }
        activity.setCancelHandler(.card) { [weak self] in self?.card.stop() }
        activity.setCancelHandler(.duplicates) { [weak self] in self?.cancelDuplicateScan() }
        activity.setCancelHandler(.backup) { [weak self] in self?.backup.cancel() }
        activity.setCancelHandler(.shutter) { [weak self] in self?.cancelShutterScan() }
        if let data = UserDefaults.standard.data(forKey: Self.pinnedSidebarKey),
           let pins = try? JSONDecoder().decode([SidebarPin].self, from: data) {
            pinnedSidebar = pins
        }
    }

    var folders: [Workspace.Folder] { workspace.folders }

    var storageLocations: StorageLocations {
        StorageLocations(cacheRoot: cache.disk.root, searchRoot: indexStore.root,
                         supportDirectory: sessionFile.deletingLastPathComponent(),
                         databaseFile: sessionFile, modelsDirectory: semantic.modelsDirectory)
    }

    var title: String {
        if inBin { return "回收站" }
        switch currentSource {
        case .localPhotos:
            return "本机照片"
        case .photoLibrary:
            return "iCloud 照片"
        case .folder(let active):
            return active.lastPathComponent
        case .smartFolder(let id):
            return smartFolderTitle(id)
        case .people(let album):
            return people.snapshot.title(album)
        case .collection(let id):
            return collections.first { $0.id == id }?.name ?? "收藏夹"
        case .allPhotos, .trash:
            break
        }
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

    var matching = false

    @ObservationIgnored var matchTask: Task<Void, Never>?

    @ObservationIgnored var refreshMatchesAfterPass = false

    var selected: Photo? { items.indices.contains(index) ? items[index] : nil }

    var busy: Bool { blockingWork || !pending.isEmpty || !pendingLabels.isEmpty || !pendingFlags.isEmpty }

    /// Long-running file/workspace operations that must block export and slideshow.
    /// In-flight rating/label/flag writes are short, serialized and safe to overlap.
    var blockingWork: Bool { moving || addressWriting || gpsWriting || dateTimeWriting || exporting }

    var canExport: Bool {
        !blockingWork && !inBin && !showsFootprintMap && !slideshowActive && selected != nil && (!selecting || !marked.isEmpty)
            && !(filter.active && readingRatings)
    }

    /// Stable quick-filter availability for toolbar buttons. Pending edit writes for the
    /// current photo finish in milliseconds and should not cause the buttons to flicker.
    var canDecideQuick: Bool {
        guard !comparing, mode != .dashboard, !showsFootprintMap, !slideshowActive, !quickFinished,
              let selected else { return false }
        return !exclusiveMove && !addressWriting && !gpsWriting && !dateTimeWriting && !exporting && !removingIDs.contains(selected.id)
    }

    /// Opens the export sheet with the photos selected before invoking the command.
    func presentExport() {
        guard canExport, !showExport else { return }
        let targets = exportPhotos
        guard !targets.isEmpty else { return }
        exportTargets = targets
        showExport = true
    }

    // Importing runs in the background. Adding, browsing or removing can restart the scan.
    var canImport: Bool { !busy && !exporting && !slideshowActive }

    var canMove: Bool {
        guard !history.isReplaying, !comparing, mode != .dashboard, !showsFootprintMap, !slideshowActive, !quickFinished,
              let selected else { return false }
        return canDiscard(selected)
    }

    func canDiscard(_ photo: Photo) -> Bool {
        !exclusiveMove && !addressWriting && !gpsWriting && !dateTimeWriting && !exporting && !removingIDs.contains(photo.id)
            && pendingLabels[photo.id] == nil && pendingFlags[photo.id] == nil
    }

    var canDeletePermanently: Bool {
        inBin && mode != .dashboard && !slideshowActive && selected != nil
            && (!selecting || !exportPhotos.isEmpty) && !busy && !importing
    }

    func canRate(_ photo: Photo?) -> Bool {
        guard let photo else { return false }
        return canApplyPhotoEdits && !removingIDs.contains(photo.id)
    }

    var canRate: Bool { canEditSelection }

    var canApplyPhotoEdits: Bool {
        !quickFinished && !inBin && !exclusiveMove && !addressWriting && !dateTimeWriting && !exporting && !slideshowActive
    }

    var canEditSelection: Bool {
        canApplyPhotoEdits && !editTargets.isEmpty
    }

    var hasEditTargets: Bool { !editTargets.isEmpty }

    var addressTargets: [Photo] { editTargets }

    var metadataTargets: [Photo] { editTargets }

    @ObservationIgnored var locatedCountCache: (revision: Int, total: Int, value: Int)?

    var footprintLocatedCount: Int {
        let revision = footprintRevision
        let photos = allPhotos
        if let located = locatedCountCache, located.revision == revision, located.total == photos.count {
            return located.value
        }
        let coordinates = workspace.coordinates ?? [:]
        let value = coordinates.isEmpty ? 0 : photos.count { coordinates[$0.id.path] != nil }
        locatedCountCache = (revision, photos.count, value)
        return value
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

    // MARK: - GPX matching and archived tracks
    var gpxMatchTargets: [Photo] {
        guard !inBin else { return [] }
        return allPhotos
    }

    var canUndoGPX: Bool { gpxUndo != nil && !gpsWriting }

    // MARK: - Smart folders and collections
    var isCollectionSource: Bool {
        if case .collection = currentSource { return true }
        return false
    }

    var activeCollectionID: UUID? {
        if case .collection(let id) = currentSource { return id }
        return nil
    }

    var allSmartFolderIDs: [SmartFolderID] {
        SmartFolderID.allCases + customSmartCategories.map { .custom($0.id) }
    }

    var smartFolderThresholds: SmartFolderThresholds {
        SmartFolderPreferences.load()
    }

    var collectionActionTargets: [Photo] {
        if selecting { return exportPhotos }
        return selected.map { [$0] } ?? []
    }

    var copyTargets: [Photo] {
        guard mode != .dashboard, mode != .creation, !showsFootprintMap else { return [] }
        if selecting { return currentResults.filter { marked.contains($0.id) } }
        return selected.map { [$0] } ?? []
    }

    var canCopy: Bool { !copyTargets.isEmpty }

    var labelTargets: [Photo] { metadataTargets }

    var flagTargets: [Photo] { metadataTargets }

    @ObservationIgnored var removedGroups: [URL: BurstGroup] = [:]

    @ObservationIgnored let optionsRefresh = DebouncedTask()

    struct Removal {
        let photo: Photo
        let slot: Int?
        let allSlot: Int?
        let marked: Bool
        let group: BurstGroup?
    }

    @ObservationIgnored var removals: [Removal] = []

    @ObservationIgnored var removingIDs = Set<URL>()

    var drainingTrash = false

    @ObservationIgnored var needsDynamicScopeSync = false

    @ObservationIgnored var pairedPhotos: [Photo]?

    @ObservationIgnored var lowStarCounts: (one: Int, two: Int)?

    var pairs: [Photo] {
        let scoped = photos
        if let pairedPhotos { return pairedPhotos }
        let result = scoped.filter { $0.raw != nil }
        pairedPhotos = result
        return result
    }

    // The toolbar asks for counts on navigation. Materialize targets only on invocation.
    var lowStarRAWCounts: (one: Int, two: Int) {
        guard !inBin else { return (0, 0) }
        let targets = pairs
        guard !targets.isEmpty else { return (0, 0) }
        let edits = pending
        let stars = ratings
        if let lowStarCounts { return lowStarCounts }
        var counts = (one: 0, two: 0)
        for photo in targets {
            switch edits[photo.id] ?? stars[photo.id] {
            case 1: counts.one += 1
            case 2: counts.two += 1
            default: break
            }
        }
        lowStarCounts = counts
        return counts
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
        let ids = marked
        return pairs.filter { ids.contains($0.id) }
    }

    var canCleanupRAW: Bool {
        !inBin && !comparing && mode != .dashboard && !showsFootprintMap && !busy && !importing && !photos.isEmpty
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

    var canRecomputeBursts: Bool {
        !photos.isEmpty && !captures.isEmpty && !importing && !readingRatings
            && !searchIndexing && !busy && burstProgress == nil
    }
}
