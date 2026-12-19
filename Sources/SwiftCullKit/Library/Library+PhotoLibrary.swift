import AppKit
import Foundation

enum PhotoLibraryStatus: Equatable, Sendable {
    case off
    case loading
    case ready
    case denied
    case restricted
    case failed(String)

    var title: String {
        switch self {
        case .off: "未开启"
        case .loading: "正在读取照片图库…"
        case .ready: "已连接照片图库"
        case .denied: "未获得照片图库访问权限"
        case .restricted: "照片图库访问受限制"
        case .failed(let message): message
        }
    }
}

extension Library {
    /// Shows the previous on-disk catalog immediately, then refreshes from PhotoKit
    /// and publishes only additions, deletions and metadata changes.
    func loadPhotoLibrary() {
        photoLibraryTask?.cancel()
        photoLibraryGeneration &+= 1
        let generation = photoLibraryGeneration
        guard includeICloudPhotos else {
            photoLibraryStatus = .off
            photoLibraryPhotos = []
            photoLibraryDiscarded = []
            applyPhotoLibraryChange()
            return
        }
        photoLibraryStatus = .loading
        let provider = photoLibrary
        let store = editStore
        let catalogStore = photoLibraryCatalog
        let libraryID = provider.libraryID
        photoLibraryTask = Task { [weak self] in
            guard let self else { return }

            // 1. Immediate cached list: no PhotoKit round trip and no permission wait.
            if !self.photoLibraryCacheLoaded {
                let cached = await BackgroundTask.perform(priority: .utility) { catalogStore.load() }
                guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
                self.photoLibraryCacheLoaded = true
                if let cached, cached.libraryID == libraryID {
                    let assets = cached.assets.map { $0.asset(libraryID: cached.libraryID) }
                    do {
                        let trashIndex = try await BackgroundTask.run(priority: .utility) {
                            try store.trashIndex()
                        }
                        guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
                        self.publishPhotoLibrary(assets: assets, trashIndex: trashIndex,
                                                 libraryID: libraryID, generation: generation)
                    } catch is CancellationError {
                        return
                    } catch {
                        // Cache failure must not block the live refresh.
                    }
                }
            }

            // 2. Authorization.
            var access = await provider.authorizationStatus()
            if access == .notDetermined {
                access = await provider.requestAuthorization()
            }
            guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
            switch access {
            case .denied, .notDetermined:
                self.clearPhotoLibraryMemory()
                self.photoLibraryStatus = .denied
                self.applyPhotoLibraryChange()
                return
            case .restricted:
                self.clearPhotoLibraryMemory()
                self.photoLibraryStatus = .restricted
                self.applyPhotoLibraryChange()
                return
            case .authorized, .limited:
                break
            }

            // 3. Live refresh: unchanged assets reuse cached filenames, so PhotoKit
            // does not need to inspect every resource again.
            do {
                let cachedMap = self.photoLibraryAssetMap
                async let fetched = provider.fetchAssets(reusing: cachedMap)
                async let trash = BackgroundTask.run(priority: .utility) { try store.trashIndex() }
                let assets = try await fetched
                let trashIndex = try await trash
                guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
                self.publishPhotoLibrary(assets: assets, trashIndex: trashIndex,
                                         libraryID: libraryID, generation: generation)
                self.photoLibraryStatus = .ready
                let records = assets.map(PhotoLibraryAssetRecord.init)
                BackgroundTask.launch(priority: .utility) {
                    catalogStore.save(libraryID: libraryID, records: records)
                }
            } catch is CancellationError {
                return
            } catch {
                guard generation == self.photoLibraryGeneration else { return }
                self.photoLibraryStatus = .failed(error.localizedDescription)
            }
        }
    }

    private func clearPhotoLibraryMemory() {
        photoLibraryPhotos = []
        photoLibraryDiscarded = []
        photoLibraryCaptures = [:]
        photoLibraryCoordinates = [:]
        photoLibrarySizes = [:]
        photoLibraryAssetMap = [:]
        photoLibraryCacheLoaded = false
    }

    /// Computes the difference against the last published catalog and only touches
    /// added/removed/changed virtual entries. Metadata is re-read only for changed photos.
    private func publishPhotoLibrary(assets: [PhotoLibraryAsset], trashIndex: EditStore.TrashIndex,
                                     libraryID: String, generation: Int) {
        guard generation == photoLibraryGeneration else { return }
        let newMap = Dictionary(assets.map { ($0.identifier, $0) },
                                uniquingKeysWith: { _, latest in latest })
        var kept: [Photo] = []
        var discarded: [(order: Int64, photo: Photo)] = []
        for asset in assets {
            let photo = asset.photo
            if let entry = trashIndex[TrashMark.path(photo.id)] {
                discarded.append((entry.order, photo))
            } else {
                kept.append(photo)
            }
        }
        discarded.sort { $0.order > $1.order }
        let newDiscarded = discarded.map(\.photo)

        var captures: [URL: PhotoFilter.Capture] = [:]
        var coordinates: [URL: PhotoCoordinate] = [:]
        var sizes: [URL: Int64] = [:]
        for asset in assets {
            let photo = asset.photo
            captures[photo.id] = asset.capture
            if let latitude = asset.latitude, let longitude = asset.longitude,
               let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                coordinates[photo.id] = coordinate
            }
            sizes[photo.id] = asset.estimatedBytes
        }

        let oldMap = photoLibraryAssetMap
        let oldKeptIDs = photoLibraryPhotos.map(\.id)
        let oldDiscardedIDs = photoLibraryDiscarded.map(\.id)
        let newKeptIDs = kept.map(\.id)
        let newDiscardedIDs = newDiscarded.map(\.id)

        var changedPhotos: [Photo] = []
        for asset in assets {
            guard let old = oldMap[asset.identifier] else {
                changedPhotos.append(asset.photo)
                continue
            }
            let changed = old.photo.id != asset.photo.id
                || old.filename != asset.filename
                || old.creationDate != asset.creationDate
                || old.modificationDate != asset.modificationDate
                || old.latitude != asset.latitude
                || old.longitude != asset.longitude
                || old.pixelWidth != asset.pixelWidth
                || old.pixelHeight != asset.pixelHeight
                || old.burstIdentifier != asset.burstIdentifier
            if changed { changedPhotos.append(asset.photo) }
        }
        let removedIdentifiers = oldMap.keys.filter { newMap[$0] == nil }
        let membershipChanged = oldKeptIDs != newKeptIDs || oldDiscardedIDs != newDiscardedIDs
        let hasChanges = !changedPhotos.isEmpty || !removedIdentifiers.isEmpty || membershipChanged

        photoLibraryCaptures = captures
        photoLibraryCoordinates = coordinates
        photoLibrarySizes = sizes
        photoLibraryAssetMap = newMap
        photoLibraryPhotos = kept
        photoLibraryDiscarded = newDiscarded
        guard hasChanges else { return }

        let previousID = selected?.id
        let oldVirtualDiscarded = Set(allDiscarded.filter(\.isPhotoLibraryAsset).map(\.id))
        let oldVirtual = Set(storage.sizes.keys.filter { PhotoLibraryPath.isVirtual($0) })
        for id in oldVirtual {
            let photo = Photo(preview: id)
            storage.remove(photo, discarded: oldVirtualDiscarded.contains(id))
        }
        storage.scanOrder.removeAll { $0.isPhotoLibraryAsset }

        for identifier in removedIdentifiers {
            if let old = oldMap[identifier] { forget(old.photo) }
        }
        for asset in assets {
            if let old = oldMap[asset.identifier], old.photo.id != asset.photo.id {
                forget(old.photo)
            }
        }

        let localKept = allPhotos.filter { !$0.isPhotoLibraryAsset }
        let localDiscarded = allDiscarded.filter { !$0.isPhotoLibraryAsset }
        let include = includeICloudPhotos
        allPhotos = localKept + (include ? kept : [])
        allDiscarded = localDiscarded + (include ? newDiscarded : [])
        if include {
            for photo in kept {
                storage.add(photo, bytes: sizes[photo.id] ?? 0, discarded: false)
                storage.scanOrder.append(photo)
            }
            for photo in newDiscarded {
                storage.add(photo, bytes: sizes[photo.id] ?? 0, discarded: true)
                storage.scanOrder.append(photo)
            }
        }
        for photo in changedPhotos { qualityFindings[photo.id] = nil }
        refreshPhotoLibraryScope(preserving: previousID)
        if include, !changedPhotos.isEmpty {
            if readingRatings {
                pendingPhotoLibraryRatings.append(contentsOf: changedPhotos)
            } else {
                loadRatings(changedPhotos)
            }
        }
    }

    private func refreshPhotoLibraryScope(preserving previousID: URL?) {
        if case .trash = currentSource {
            let underlying = sourceBeforeTrash == .trash ? .allPhotos : sourceBeforeTrash
            photos = photos(for: underlying)
            discarded = allDiscarded
            if let previousID, let i = items.firstIndex(where: { $0.id == previousID }) {
                select(i, remember: false)
            } else {
                applyScope()
            }
        } else {
            applyScope()
            if let previousID, let i = items.firstIndex(where: { $0.id == previousID }) {
                select(i, remember: false)
            }
        }
        refreshDerivedSources(sync: false)
        refreshOptions()
        updateBurstVisibility()
        analyticsDirty = true
        footprintRevision &+= 1
    }

    func schedulePhotoLibraryRefresh() {
        guard includeICloudPhotos else { return }
        photoLibraryRefresh.schedule(after: .milliseconds(450)) { [weak self] in
            guard let self, self.includeICloudPhotos else { return }
            self.loadPhotoLibrary()
        }
    }

    func beginObservingPhotoLibrary() {
        let provider = photoLibrary
        provider.startObserving { [weak self] in
            Task { @MainActor in self?.schedulePhotoLibraryRefresh() }
        }
    }

    /// Removes all virtual entries from the aggregate arrays and storage index.
    /// Used when the Photos mirror is switched off or permission is denied.
    func applyPhotoLibraryChange() {
        let previousID = selected?.id
        let oldVirtualDiscarded = Set(allDiscarded.filter(\.isPhotoLibraryAsset).map(\.id))
        let oldVirtual = Set(storage.sizes.keys.filter { PhotoLibraryPath.isVirtual($0) })
        for id in oldVirtual {
            let photo = Photo(preview: id)
            storage.remove(photo, discarded: oldVirtualDiscarded.contains(id))
        }
        storage.scanOrder.removeAll { $0.isPhotoLibraryAsset }

        let localKept = allPhotos.filter { !$0.isPhotoLibraryAsset }
        let localDiscarded = allDiscarded.filter { !$0.isPhotoLibraryAsset }
        let include = includeICloudPhotos
        allPhotos = localKept + (include ? photoLibraryPhotos : [])
        allDiscarded = localDiscarded + (include ? photoLibraryDiscarded : [])
        if include {
            for photo in photoLibraryPhotos {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: false)
                storage.scanOrder.append(photo)
            }
            for photo in photoLibraryDiscarded {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: true)
                storage.scanOrder.append(photo)
            }
        }
        refreshPhotoLibraryScope(preserving: previousID)
    }

    /// Re-adds virtual Photos entries after a local catalog scan replaced StorageIndex.
    func mergePhotoLibraryStorage() {
        guard includeICloudPhotos else { return }
        for photo in allPhotos where photo.isPhotoLibraryAsset {
            if storage.sizes[photo.id] == nil {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: false)
            }
            if !storage.scanOrder.contains(where: { $0.id == photo.id }) {
                storage.scanOrder.append(photo)
            }
        }
        for photo in allDiscarded where photo.isPhotoLibraryAsset {
            if storage.sizes[photo.id] == nil {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: true)
            }
            if !storage.scanOrder.contains(where: { $0.id == photo.id }) {
                storage.scanOrder.append(photo)
            }
        }
    }

    /// Keeps the persisted catalog in sync after a successful Photos deletion.
    func forgetPhotoLibraryCache(identifiers: Set<String>) {
        guard !identifiers.isEmpty else { return }
        for identifier in identifiers { photoLibraryAssetMap.removeValue(forKey: identifier) }
        let store = photoLibraryCatalog
        let libraryID = photoLibrary.libraryID
        BackgroundTask.launch(priority: .utility) {
            guard let file = store.load(), file.libraryID == libraryID else { return }
            let records = file.assets.filter { !identifiers.contains($0.identifier) }
            store.save(libraryID: libraryID, records: records)
        }
    }

    var localPhotoCount: Int {
        allPhotos.filter { !$0.isPhotoLibraryAsset }.count
    }

    var photoLibraryCount: Int {
        includeICloudPhotos ? photoLibraryPhotos.count : 0
    }

    var allPhotoCount: Int { allPhotos.count }

    func openPhotoLibrarySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") else { return }
        NSWorkspace.shared.open(url)
    }

    func clearPhotoLibraryMaterializedCache() {
        let root = PhotoLibraryPath.root
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        do {
            try FileManager.default.removeItem(at: root)
        } catch {
            issue = "无法清除照片图库缓存。\n\(error.localizedDescription)"
        }
    }

    /// Materializes virtual Photos assets for file-based operations (copy, share,
    /// Quick Look, external editors) without ever touching the Photos library itself.
    func materialize(_ photos: [Photo]) async -> [URL] {
        var files: [URL] = []
        for photo in photos {
            guard !Task.isCancelled else { break }
            if !photo.isPhotoLibraryAsset {
                files.append(contentsOf: photo.files)
                continue
            }
            do {
                files.append(try await photoLibrary.materialize(photo))
            } catch {
                issue = "\(photo.name)：\(error.localizedDescription)"
            }
        }
        return files
    }

    func materialize(_ photo: Photo) async -> URL? {
        (await materialize([photo])).first
    }

    func deletePhotoLibraryAssets(_ photos: [Photo]) async throws {
        let identifiers = photos.compactMap { PhotoLibraryPath.assetID(from: $0.id) }
        guard identifiers.count == photos.count else { throw PhotoLibraryProviderError.assetUnavailable }
        try await photoLibrary.deleteAssets(identifiers)
    }
}
