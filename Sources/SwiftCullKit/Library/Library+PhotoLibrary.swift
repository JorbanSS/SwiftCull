import AppKit
import Foundation

private struct PhotoLibraryUpdate: Sendable {
    let assetsByIdentifier: [String: PhotoLibraryAsset]
    let kept: [Photo]
    let discarded: [Photo]
    let captures: [URL: PhotoFilter.Capture]
    let coordinates: [URL: PhotoCoordinate]
    let sizes: [URL: Int64]
    let changedPhotos: [Photo]
    let removedIdentifiers: Set<String>
    let forgottenPhotos: [Photo]
    let membershipChanged: Bool
    let mapChanged: Bool
    let storageRemovals: [(photo: Photo, discarded: Bool)]
    let storageUpserts: [(photo: Photo, bytes: Int64, discarded: Bool)]
    let storageResizes: [(photo: Photo, bytes: Int64)]

    var hasChanges: Bool {
        !changedPhotos.isEmpty || !removedIdentifiers.isEmpty || membershipChanged
            || !storageRemovals.isEmpty || !storageUpserts.isEmpty || !storageResizes.isEmpty
    }
}

private enum PhotoLibraryUpdateBuilder {
    @concurrent
    static func build(assets: [PhotoLibraryAsset], trashIndex: EditStore.TrashIndex,
                      oldMap: [String: PhotoLibraryAsset], oldKept: [Photo],
                      oldDiscarded: [Photo]) async -> PhotoLibraryUpdate {
        var newMap: [String: PhotoLibraryAsset] = [:]
        newMap.reserveCapacity(assets.count)
        var kept: [Photo] = []
        var discarded: [(order: Int64, photo: Photo)] = []
        var captures: [URL: PhotoFilter.Capture] = [:]
        var coordinates: [URL: PhotoCoordinate] = [:]
        var sizes: [URL: Int64] = [:]
        kept.reserveCapacity(assets.count)
        captures.reserveCapacity(assets.count)
        coordinates.reserveCapacity(assets.count)
        sizes.reserveCapacity(assets.count)

        for (index, asset) in assets.enumerated() {
            if index.isMultiple(of: 256), Task.isCancelled { break }
            newMap[asset.identifier] = asset
            let photo = asset.photo
            if let entry = trashIndex[TrashMark.path(photo.id)] {
                discarded.append((entry.order, photo))
            } else {
                kept.append(photo)
            }
            captures[photo.id] = asset.capture
            if let latitude = asset.latitude, let longitude = asset.longitude,
               let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                coordinates[photo.id] = coordinate
            }
            sizes[photo.id] = asset.estimatedBytes
        }
        discarded.sort { $0.order > $1.order }
        let newDiscarded = discarded.map(\.photo)
        let membershipChanged = oldKept.map(\.id) != kept.map(\.id)
            || oldDiscarded.map(\.id) != newDiscarded.map(\.id)
        var mapChanged = membershipChanged
        var changedPhotos: [Photo] = []
        for asset in assets {
            if Task.isCancelled { break }
            guard let old = oldMap[asset.identifier] else {
                changedPhotos.append(asset.photo)
                mapChanged = true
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
            if changed {
                changedPhotos.append(asset.photo)
                mapChanged = true
            }
        }
        let removedIdentifiers = Set(oldMap.keys.filter { newMap[$0] == nil })
        if !removedIdentifiers.isEmpty { mapChanged = true }
        var forgottenPhotos = oldMap.compactMap { entry -> Photo? in
            guard let updated = newMap[entry.key], entry.value.photo.id != updated.photo.id else { return nil }
            return entry.value.photo
        }
        forgottenPhotos.append(contentsOf: removedIdentifiers.compactMap { oldMap[$0]?.photo })
        let oldDiscardedIDs = Set(oldDiscarded.map(\.id))
        let newDiscardedIDs = Set(newDiscarded.map(\.id))
        var storageRemovals: [(photo: Photo, discarded: Bool)] = []
        var storageUpserts: [(photo: Photo, bytes: Int64, discarded: Bool)] = []
        var storageResizes: [(photo: Photo, bytes: Int64)] = []
        for (identifier, old) in oldMap {
            guard let updated = newMap[identifier] else {
                storageRemovals.append((old.photo, oldDiscardedIDs.contains(old.photo.id)))
                continue
            }
            let oldID = old.photo.id
            let newID = updated.photo.id
            let wasDiscarded = oldDiscardedIDs.contains(oldID)
            let isDiscarded = newDiscardedIDs.contains(newID)
            if oldID != newID || wasDiscarded != isDiscarded {
                storageRemovals.append((old.photo, wasDiscarded))
                storageUpserts.append((updated.photo, updated.estimatedBytes, isDiscarded))
            } else if old.estimatedBytes != updated.estimatedBytes {
                storageResizes.append((updated.photo, updated.estimatedBytes))
            }
        }
        for (identifier, updated) in newMap where oldMap[identifier] == nil {
            storageUpserts.append((updated.photo, updated.estimatedBytes,
                                   newDiscardedIDs.contains(updated.photo.id)))
        }
        return PhotoLibraryUpdate(assetsByIdentifier: newMap, kept: kept, discarded: newDiscarded,
                                  captures: captures, coordinates: coordinates, sizes: sizes,
                                  changedPhotos: changedPhotos, removedIdentifiers: removedIdentifiers,
                                  forgottenPhotos: forgottenPhotos,
                                  membershipChanged: membershipChanged, mapChanged: mapChanged,
                                  storageRemovals: storageRemovals, storageUpserts: storageUpserts,
                                  storageResizes: storageResizes)
    }
}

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
                        let update = await PhotoLibraryUpdateBuilder.build(
                            assets: assets, trashIndex: trashIndex,
                            oldMap: self.photoLibraryAssetMap, oldKept: self.photoLibraryPhotos,
                            oldDiscarded: self.photoLibraryDiscarded)
                        guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
                        self.publishPhotoLibrary(update: update, generation: generation)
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
                let oldMap = self.photoLibraryAssetMap
                let oldKept = self.photoLibraryPhotos
                let oldDiscarded = self.photoLibraryDiscarded
                let update = await PhotoLibraryUpdateBuilder.build(
                    assets: assets, trashIndex: trashIndex, oldMap: oldMap,
                    oldKept: oldKept, oldDiscarded: oldDiscarded)
                guard !Task.isCancelled, generation == self.photoLibraryGeneration else { return }
                self.publishPhotoLibrary(update: update, generation: generation)
                self.photoLibraryStatus = .ready
                BackgroundTask.launch(priority: .utility) {
                    let records = assets.map(PhotoLibraryAssetRecord.init)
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

    /// Publishes a background-built diff while leaving the previous catalog visible
    /// until the complete update is ready.
    private func publishPhotoLibrary(update: PhotoLibraryUpdate, generation: Int) {
        guard generation == photoLibraryGeneration else { return }
        let oldKept = photoLibraryPhotos
        let oldDiscarded = photoLibraryDiscarded
        photoLibraryAssetMap = update.assetsByIdentifier
        photoLibraryCaptures = update.captures
        photoLibraryCoordinates = update.coordinates
        photoLibrarySizes = update.sizes
        if oldKept != update.kept { photoLibraryPhotos = update.kept }
        if oldDiscarded != update.discarded { photoLibraryDiscarded = update.discarded }
        guard update.hasChanges else { return }

        let previousID = selected?.id
        for removal in update.storageRemovals {
            storage.remove(removal.photo, discarded: removal.discarded)
        }
        for upsert in update.storageUpserts {
            storage.add(upsert.photo, bytes: upsert.bytes, discarded: upsert.discarded)
        }
        for resize in update.storageResizes {
            storage.resize(resize.photo, bytes: resize.bytes)
        }
        let changedStorageIDs = Set(update.storageRemovals.map { $0.photo.id })
        if !changedStorageIDs.isEmpty {
            storage.scanOrder.removeAll { changedStorageIDs.contains($0.id) }
        }
        storage.scanOrder.append(contentsOf: update.storageUpserts.map(\.photo))
        for photo in update.forgottenPhotos { forget(photo) }

        if update.membershipChanged {
            let localKept = allPhotos.filter { !$0.isPhotoLibraryAsset }
            let localDiscarded = allDiscarded.filter { !$0.isPhotoLibraryAsset }
            let include = includeICloudPhotos
            allPhotos = localKept + (include ? update.kept : [])
            allDiscarded = localDiscarded + (include ? update.discarded : [])
            refreshPhotoLibraryScope(preserving: previousID, mapChanged: update.mapChanged)
        }
        for photo in update.changedPhotos { qualityFindings[photo.id] = nil }
        if includeICloudPhotos, !update.changedPhotos.isEmpty {
            if readingRatings {
                pendingPhotoLibraryRatings.append(contentsOf: update.changedPhotos)
            } else {
                loadRatings(update.changedPhotos)
            }
        }
    }

    private func refreshPhotoLibraryScope(preserving previousID: URL?, mapChanged: Bool = true) {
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
        deferOptionsRefresh()
        updateBurstVisibility()
        analyticsDirty = true
        if mapChanged { footprintRevision &+= 1 }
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
        var scanOrderIDs = Set(storage.scanOrder.map(\.id))
        for photo in allPhotos where photo.isPhotoLibraryAsset {
            if storage.sizes[photo.id] == nil {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: false)
            }
            if scanOrderIDs.insert(photo.id).inserted {
                storage.scanOrder.append(photo)
            }
        }
        for photo in allDiscarded where photo.isPhotoLibraryAsset {
            if storage.sizes[photo.id] == nil {
                storage.add(photo, bytes: photoLibrarySizes[photo.id] ?? 0, discarded: true)
            }
            if scanOrderIDs.insert(photo.id).inserted {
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
