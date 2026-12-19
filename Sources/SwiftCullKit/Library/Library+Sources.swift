import AppKit
import Foundation

extension Library {
    func addCopiedFolder(_ url: URL) {
        let folder = URL(filePath: url.path, directoryHint: .isDirectory)
        guard !folders.contains(where: { $0.id == folder }) else { return }
        let previousActive = workspace.active
        let previousPosition = browsePosition
        workspace.add([folder], recursive: false)
        workspace.active = previousActive
        browsePosition = previousPosition
        save()
        let sources = workspace.folders
        let lightroomRemoved = workspace.lightroomRemoved ?? [:]
        let generation = scanGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                let store = editStore
                let excluded = workspace.excluded ?? []
                var catalog: Catalog
                while true {
                    let revision = fileRevision
                    catalog = try await BackgroundTask.run(priority: .utility) {
                        try Catalog.scan(sources, excluded: excluded, store: store, lightroomRemoved: lightroomRemoved)
                    }
                    while importing || busy { try await Task.sleep(for: .milliseconds(40)) }
                    if revision == fileRevision { break }
                }
                guard generation == self.scanGeneration,
                      self.folders.contains(where: { $0.id == folder }) else { return }
                let existing = Set(self.photos.map(\.id))
                let added = catalog.photos.filter { !existing.contains($0.id) }
                let existingAll = Set(self.allPhotos.map(\.id))
                let addedAll = catalog.allPhotos.filter { !existingAll.contains($0.id) }
                let existingDiscarded = Set(self.allDiscarded.map(\.id))
                self.storage = catalog.storage
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                self.discarded = catalog.discarded
                self.allDiscarded.append(contentsOf: catalog.allDiscarded.filter { !existingDiscarded.contains($0.id) })
                self.unavailable = catalog.unavailable
                self.allPhotos.append(contentsOf: addedAll)
                self.mergePhotoLibraryStorage()
                switch self.currentSource {
                case .smartFolder, .collection, .people:
                    self.refreshDerivedSources()
                case .allPhotos, .localPhotos, .folder, .trash:
                    self.photos.append(contentsOf: added)
                    self.refreshDerivedSources(sync: false)
                case .photoLibrary:
                    self.refreshDerivedSources(sync: false)
                }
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
        selectSource(folder.map { .folder($0.id) } ?? .allPhotos)
    }

    func browseBin() {
        selectSource(.trash)
    }

    func browseFootprintMap() {
        guard !busy, !exporting else { return }
        if mode != .preview && mode != .quick { mode = .preview }
        endSelection()
        comparison = nil
        clearSearch()
        filter = PhotoFilter()
        showsFootprintMap = true
    }

    var showsPeople: Bool { browsing && !showsFootprintMap && currentSource == .people(.overview) }

    func browsePeople(_ album: PeopleAlbum = .overview) {
        guard !busy, !exporting, !slideshowActive,
              album == .overview || (people.publishedRevision == catalogRevision && people.snapshot.albums[album] != nil) else { return }
        if !browsing { mode = .preview }
        selectSource(.people(album))
        if album != .overview { grid = true }
    }

    func browseSmartFolder(_ id: SmartFolderID) {
        if id.isCustom, customSmartCategory(for: id) == nil { return }
        refreshDerivedSources(sync: false)
        selectSource(.smartFolder(id))
    }

    func browseCollection(_ id: UUID) {
        guard collections.contains(where: { $0.id == id }) else { return }
        refreshDerivedSources(sync: false)
        selectSource(.collection(id))
    }

    /// Unified entry point for every source in the app.
    func selectSource(_ source: PhotoSource) {
        guard !busy else { return }
        showsFootprintMap = false
        let previousActive = workspace.active
        switch source {
        case .trash:
            if currentSource != .trash { sourceBeforeTrash = .allPhotos }
            workspace.active = nil
        case .folder(let url):
            sourceBeforeTrash = source
            workspace.active = url
        case .allPhotos, .localPhotos, .photoLibrary, .smartFolder, .collection, .people:
            sourceBeforeTrash = source
            workspace.active = nil
            if case .photoLibrary = source, includeICloudPhotos, photoLibraryStatus == .off {
                loadPhotoLibrary()
            }
        }
        browsePosition.inBin = source == .trash
        currentSource = source
        inBin = source == .trash
        guard !importing || source.isPeople else {
            if workspace.active != previousActive { scheduleWorkspaceSave() }
            return // The pending scan applies the latest scope.
        }
        endSelection()
        comparison = nil
        clearSearch()
        filter = PhotoFilter()
        applyScope()
        refreshOptions()
        rememberSelection()
        if workspace.active != previousActive { scheduleWorkspaceSave() }
    }

    func photos(for source: PhotoSource) -> [Photo] {
        switch source {
        case .allPhotos:
            return allPhotos
        case .localPhotos:
            return allPhotos.filter { !$0.isPhotoLibraryAsset }
        case .photoLibrary:
            return includeICloudPhotos ? photoLibraryPhotos : []
        case .folder(let root):
            return allPhotos.filter { storage.includes($0, root: root) }
        case .smartFolder(let id):
            return smartFolderSets[id] ?? []
        case .people(let album):
            guard people.publishedRevision == catalogRevision else { return [] }
            return people.snapshot.albums[album] ?? []
        case .collection(let id):
            return collectionPhotosCache[id] ?? []
        case .trash:
            return allDiscarded
        }
    }

    func applyScope() {
        let resume = browsePosition
        let catalog = storage
        switch currentSource {
        case .allPhotos:
            photos = allPhotos
            discarded = allDiscarded
        case .localPhotos:
            photos = allPhotos.filter { !$0.isPhotoLibraryAsset }
            discarded = allDiscarded.filter { !$0.isPhotoLibraryAsset }
        case .photoLibrary:
            photos = includeICloudPhotos ? photoLibraryPhotos : []
            discarded = includeICloudPhotos ? allDiscarded.filter { $0.isPhotoLibraryAsset } : []
        case .folder(let root):
            photos = allPhotos.filter { catalog.includes($0, root: root) }
            discarded = allDiscarded.filter { catalog.includes($0, root: root) }
        case .smartFolder, .collection, .people:
            photos = photos(for: currentSource)
            discarded = allDiscarded
        case .trash:
            let underlying = sourceBeforeTrash == .trash ? PhotoSource.allPhotos : sourceBeforeTrash
            photos = photos(for: underlying)
            discarded = allDiscarded
        }
        inBin = currentSource == .trash
        updateBurstVisibility()
        lastPosition = restoredIndex(resume.photo, fallback: resume.index, in: photos)
        let id = inBin ? resume.discarded : resume.photo
        select(restoredIndex(id, fallback: inBin ? resume.binIndex : lastPosition, in: items), remember: false)
    }

    func remove(_ folder: Workspace.Folder) {
        guard !busy, !exporting else { return }
        let nested = workspace.folders.contains { $0.id != folder.id && $0.recursive && folder.id.pathComponents.starts(with: $0.id.pathComponents) }
        if nested { workspace.exclude(folder.id) } else { workspace.remove(folder) }
        if case .folder(let url) = currentSource,
           workspace.active == nil || url.pathComponents.starts(with: folder.id.pathComponents) {
            currentSource = .allPhotos
            sourceBeforeTrash = .allPhotos
        }
        unavailable.remove(folder.id)
        scan(analyze: false)
    }

    func refresh() {
        restoringSession = false
        scan(analyze: true)
    }

    func scan(analyze: Bool, lightroomRefresh: Bool = false) {
        guard !busy, !exporting else { return }
        scanTask?.cancel()
        scanGeneration &+= 1
        let generation = scanGeneration
        importing = true
        cancelQualityScan()
        warmTask?.cancel()
        indexTask?.cancel()
        burstTask?.cancel()
        indexGeneration &+= 1
        searchIndexing = false
        searchProgress = nil
        burstProgress = nil
        cacheProgress = nil
        scanProgress = JobProgress(title: "扫描文件夹")
        if lightroomRefresh { scheduleWorkspaceSave() } else { save() }
        let sources = workspace.folders
        let excluded = workspace.excluded ?? []
        let lightroomRemoved = workspace.lightroomRemoved ?? [:]
        let previous = selected?.id
        scanTask = Task {
            defer {
                if generation == self.scanGeneration {
                    let incomplete = importing
                    importing = false
                    if incomplete && !Task.isCancelled { scheduleQualityScan() }
                    scanProgress = nil
                    scanTask = nil
                }
            }
            do {
                var catalog: Catalog
                // Never publish a snapshot taken before a move.
                while true {
                    try Task.checkCancellation()
                    let revision = fileRevision
                    let store = editStore
                    catalog = try await BackgroundTask.run(priority: .utility) { [self] in
                        try Catalog.scan(sources, excluded: excluded, store: store, lightroomRemoved: lightroomRemoved) { count in
                            Task { @MainActor in
                                if self.importing && self.scanGeneration == generation {
                                    self.scanProgress = JobProgress(title: "扫描文件夹", detail: "已扫描 \(count) 个目录")
                                }
                            }
                        }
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
                connectQualityCache()
                qualityFindings = [:]
                qualityScanned = []
                storage = catalog.storage
                if !lightroomRefresh {
                    filter = PhotoFilter()
                    searchQuery = ""
                }
                captures = [:]
                dateTimeOverrides = [:]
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
                resetDuplicateScan()
                searchFallback = false
                allPhotos = catalog.allPhotos + (includeICloudPhotos ? photoLibraryPhotos : [])
                allDiscarded = catalog.allDiscarded + (includeICloudPhotos ? photoLibraryDiscarded : [])
                mergePhotoLibraryStorage()
                analyticsDirty = true
                footprintRevision += 1
                removedGroups = [:]
                ratings = [:]
                labels = [:]
                flags = [:]
                written = []
                positionVersion = [:]
                syncPriority.removeAll()
                if !lightroomRefresh { pruneInvalidCollections() }
                refreshDerivedSources(sync: false)
                applyScope()
                if let navigated, let i = items.firstIndex(where: { $0.id == navigated }) {
                    select(i, remember: false)
                }
                importing = false
                scheduleQualityScan()
                if !currentOffline && !sources.isEmpty { rememberSelection() }
                if !catalog.warnings.isEmpty { issue = catalog.warnings.prefix(3).joined(separator: "\n") }
                needsBurstAnalysis = analyze
                loadRatings(allPhotos + allDiscarded)
                if analyze {
                    warmCache(allPhotos)
                    scheduleAnalytics()
                } else if mode == .dashboard { scheduleAnalytics() }
                startSearchIndex(cachedOnly: !analyze)
                self.backup.recheck(folders: self.workspace.folders.map(\.id))
            } catch is CancellationError {
                return
            } catch {
                if generation == scanGeneration { issue = error.localizedDescription }
            }
        }
    }

    func restoredIndex(_ url: URL?, fallback: Int, in items: [Photo]) -> Int {
        if let url {
            if let i = items.firstIndex(where: { $0.id == url }) { return i }
            if let groupID = burstMembership[url], let group = bursts[groupID],
               let cover = group.members.first, let i = items.firstIndex(where: { $0.id == cover.id }) {
                return i
            }
        }
        return max(0, min(fallback, items.count - 1))
    }
}
