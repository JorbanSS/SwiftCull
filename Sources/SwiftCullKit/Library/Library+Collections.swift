import AppKit
import Foundation

struct CollectionCacheKey: Equatable {
    let revision: Int
    let collections: [PhotoCollection]
}

extension Library {
    func collectionCount(_ id: UUID) -> Int {
        collectionCounts[id] ?? 0
    }

    func refreshCollectionCache() {
        guard !collections.isEmpty else {
            collectionPhotosCache = [:]
            collectionCounts = [:]
            collectionCacheKey = nil
            return
        }
        // Ratings, labels, flags and addresses call refreshDerivedSources often;
        // collection membership only changes with the catalog or the collections.
        let key = CollectionCacheKey(revision: catalogRevision, collections: collections)
        guard collectionCacheKey != key else { return }
        var byPath: [String: Photo] = [:]
        byPath.reserveCapacity(allPhotos.count)
        for photo in allPhotos {
            byPath[PhotoPath.canonicalPath(for: photo)] = photo
        }
        var cache: [UUID: [Photo]] = [:]
        var counts: [UUID: Int] = [:]
        for collection in collections {
            var seen = Set<String>()
            let list = collection.paths.compactMap { path -> Photo? in
                let key = PhotoPath.canonical(path)
                guard seen.insert(key).inserted else { return nil }
                return byPath[key]
            }
            cache[collection.id] = list
            counts[collection.id] = list.count
        }
        collectionPhotosCache = cache
        collectionCounts = counts
        collectionCacheKey = key
    }

    func refreshDerivedSources(sync: Bool = true) {
        refreshSmartFolderSets()
        refreshCollectionCache()
        if sync { syncDynamicScope() }
    }

    func scheduleDerivedRefresh() {
        derivedRefresh.schedule(after: .milliseconds(40)) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.refreshDerivedSources()
        }
    }

    func syncDynamicScope() {
        guard !inBin else { return }
        needsDynamicScopeSync = drainingTrash
        guard !drainingTrash else { return }
        if currentSource.isPeople && people.publishedRevision != catalogRevision { return }
        switch currentSource {
        case .smartFolder, .collection, .people:
            let next = photos(for: currentSource)
            guard next != photos else { return }
            let keep = selected?.id
            let oldIndex = index
            photos = next
            refreshOptions()
            if filter.active || searchActive {
                rebuild(keeping: keep, fallback: oldIndex)
            } else {
                select(restoredIndex(keep, fallback: oldIndex, in: items), remember: false)
            }
        default:
            break
        }
    }

    func reportCollectionError(_ error: Error) {
        issue = "无法保存收藏夹。\n\(error.localizedDescription)"
    }

    func refreshCollectionsAfterMutation(sync: Bool = true) {
        refreshCollectionCache()
        if sync { syncDynamicScope() }
    }

    @discardableResult
    func createCollection(name: String, icon: String = PhotoCollection.defaultIcon,
                          paths: [String] = [], selectAfter: Bool = false) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            issue = "收藏夹名称不能为空。"
            return nil
        }
        var seen = Set<String>()
        let normalized = paths.map(PhotoPath.canonical).filter { seen.insert($0).inserted }
        let symbol = CollectionIconCatalog.normalized(icon) ?? PhotoCollection.defaultIcon
        let collection = PhotoCollection(name: trimmed, icon: symbol, paths: normalized)
        do {
            try collectionDatabase.create(collection)
        } catch {
            reportCollectionError(error)
            return nil
        }
        collections.append(collection)
        refreshCollectionCache()
        if selectAfter { selectSource(.collection(collection.id)) }
        return collection.id
    }

    func renameCollection(_ id: UUID, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            issue = "收藏夹名称不能为空。"
            return
        }
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        do {
            try collectionDatabase.rename(id, name: trimmed)
        } catch {
            reportCollectionError(error)
            return
        }
        collections[index].name = trimmed
        refreshCollectionCache()
    }

    /// Returns a user-facing error message, or nil when the icon was saved.
    @discardableResult
    func setCollectionIcon(_ id: UUID, symbol: String) -> String? {
        guard let normalized = CollectionIconCatalog.normalized(symbol) else {
            return "请选择一个可用的图标。"
        }
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return nil }
        do {
            try collectionDatabase.setIcon(id, symbol: normalized)
        } catch {
            let message = "无法保存收藏夹图标。\n\(error.localizedDescription)"
            issue = message
            return message
        }
        collections[index].icon = normalized
        return nil
    }

    func requestNewCollection(adding photos: [Photo] = [], selectAfter: Bool = false) {
        let paths = photos.filter { storage.kept[$0.id] != nil }.map(PhotoPath.canonicalPath)
        let existing = Set(collections.map(\.name))
        var base = "新收藏夹"
        var suffix = 2
        while existing.contains(base) {
            base = "新收藏夹 \(suffix)"
            suffix += 1
        }
        collectionPrompt = CollectionPrompt(kind: .create(paths: paths, selectAfter: selectAfter),
                                            initialName: base)
    }

    func requestRenameCollection(_ id: UUID) {
        guard let collection = collections.first(where: { $0.id == id }) else { return }
        collectionPrompt = CollectionPrompt(kind: .rename(id), initialName: collection.name)
    }

    func completeCollectionPrompt(_ prompt: CollectionPrompt, name: String, icon: String? = nil) {
        switch prompt.kind {
        case .create(let paths, let selectAfter):
            _ = createCollection(name: name, icon: icon ?? PhotoCollection.defaultIcon,
                                 paths: paths, selectAfter: selectAfter)
        case .rename(let id):
            renameCollection(id, name: name)
            if let icon { _ = setCollectionIcon(id, symbol: icon) }
        }
    }

    func requestDeleteCollection(_ id: UUID) {
        guard collections.contains(where: { $0.id == id }) else { return }
        deleteCollectionCandidate = id
    }

    func deleteCollection(_ id: UUID) {
        do {
            try collectionDatabase.delete(id)
        } catch {
            reportCollectionError(error)
            return
        }
        collections.removeAll { $0.id == id }
        deleteCollectionCandidate = nil
        let wasActive = activeCollectionID == id
        refreshCollectionCache()
        if wasActive {
            selectSource(.allPhotos)
        } else {
            syncDynamicScope()
        }
    }

    func confirmDeleteCollection() {
        guard let id = deleteCollectionCandidate else { return }
        deleteCollection(id)
    }

    func addToCollection(_ id: UUID, photos: [Photo]) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        var existing = Set(collections[index].paths.map(PhotoPath.canonical))
        var added: [String] = []
        for photo in photos where !removingIDs.contains(photo.id) && storage.kept[photo.id] != nil {
            let path = PhotoPath.canonicalPath(for: photo)
            if existing.insert(path).inserted { added.append(path) }
        }
        guard !added.isEmpty else { return }
        do {
            try collectionDatabase.addPaths(id, paths: added)
        } catch {
            reportCollectionError(error)
            return
        }
        collections[index].paths.append(contentsOf: added)
        refreshCollectionsAfterMutation()
    }

    func addPaths(_ paths: [String], toCollection id: UUID) {
        var byPath: [String: Photo] = [:]
        for photo in allPhotos {
            byPath[PhotoPath.canonicalPath(for: photo)] = photo
        }
        let resolved = paths.compactMap { byPath[PhotoPath.canonical($0)] }
        addToCollection(id, photos: resolved)
    }

    func removeFromCollection(_ id: UUID, photos: [Photo]) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        let removing = Set(photos.map(PhotoPath.canonicalPath))
        guard !removing.isEmpty else { return }
        let removedPaths = Set(collections[index].paths.filter { removing.contains(PhotoPath.canonical($0)) })
        guard !removedPaths.isEmpty else { return }
        do {
            try collectionDatabase.removePaths(id, paths: removedPaths)
        } catch {
            reportCollectionError(error)
            return
        }
        collections[index].paths.removeAll { removing.contains(PhotoPath.canonical($0)) }
        refreshCollectionsAfterMutation()
    }

    func removeFromCurrentCollection(_ photos: [Photo]) {
        guard let id = activeCollectionID else { return }
        removeFromCollection(id, photos: photos)
    }

    func removeSelectionFromCollection() {
        removeFromCurrentCollection(collectionActionTargets)
    }

    func contextTargets(for photo: Photo) -> [Photo] {
        if selecting && marked.contains(photo.id) {
            return currentResults.filter { marked.contains($0.id) }
        }
        return [photo]
    }

    func copySelection() {
        copy(copyTargets)
    }

    func copy(_ photos: [Photo]) {
        guard !photos.isEmpty else { return }
        if photos.allSatisfy({ !$0.isPhotoLibraryAsset }) {
            PhotoClipboard.write(photos)
            return
        }
        Task { @MainActor in
            let files = await materialize(photos)
            PhotoClipboard.writeFiles(files)
        }
    }

    func dragPaths(for photo: Photo) -> [String] {
        contextTargets(for: photo).map(PhotoPath.canonicalPath)
    }

    /// Updates derived caches after photos move to the recycle bin. Smart folder
    /// membership is per-photo, so removing entries avoids re-running the whole
    /// engine and prevents the sidebar spinner from flashing after every swipe.
    func removePhotosFromDerivedSources(_ photos: [Photo]) {
        guard !photos.isEmpty else { return }
        let ids = Set(photos.map(\.id))
        let interruptedRefresh = smartFolderTask != nil
        if interruptedRefresh {
            smartFolderTask?.cancel()
            smartFolderTask = nil
            smartFolderGeneration &+= 1
            if smartFolderRefreshing { smartFolderRefreshing = false }
        }
        if photos.count == 1, let photo = photos.first {
            for id in smartFolderSets.keys {
                updateSmartFolder(id, photo: photo, included: false)
            }
        } else {
            for id in smartFolderSets.keys {
                smartFolderSets[id]?.removeAll { ids.contains($0.id) }
                smartFolderCounts[id] = smartFolderSets[id]?.count
            }
        }
        for id in ids { smartFolderOrder[id] = nil }
        if collections.isEmpty {
            collectionCacheKey = nil
        } else if collectionPhotosCache.count == collections.count {
            collectionCacheKey = CollectionCacheKey(revision: catalogRevision, collections: collections)
        }
        // An edit that started a full recompute may no longer match the patched sets.
        if interruptedRefresh { refreshSmartFolderSets() }
    }

    func removeDiscardedFromCollections(_ photos: [Photo]) async {
        guard !collections.isEmpty else { return }
        let ids = Set(photos.map(\.id))
        let pathsToRemove = Set(photos.map(PhotoPath.canonicalPath))
        let database = collectionDatabase
        // Collection edits may arrive while disk I/O is in flight. Only patch the
        // snapshot we examined, and retry against the latest membership if needed.
        while true {
            let snapshot = collections
            let changes = await BackgroundTask.perform {
                snapshot.compactMap { collection -> (UUID, Set<String>)? in
                    let matches = Set(collection.paths.filter { pathsToRemove.contains(PhotoPath.canonical($0)) })
                    return matches.isEmpty ? nil : (collection.id, matches)
                }
            }
            guard snapshot == collections else { continue }
            guard !changes.isEmpty else { return }
            var removed = Set<String>()
            for (id, paths) in changes {
                guard let index = collections.firstIndex(where: { $0.id == id }) else { continue }
                collections[index].paths.removeAll { paths.contains($0) }
                collectionPhotosCache[id]?.removeAll { ids.contains($0.id) }
                collectionCounts[id] = collectionPhotosCache[id]?.count
                removed.formUnion(paths)
            }
            let paths = removed
            do {
                try await BackgroundTask.run { try database.removePathsFromAll(paths) }
            } catch {
                reportCollectionError(error)
            }
            return
        }
    }

    func pruneInvalidCollections() {
        let valid = Set(allPhotos.map(PhotoPath.canonicalPath))
        var changed = false
        for index in collections.indices {
            let before = collections[index].paths
            let filtered = before.filter { valid.contains(PhotoPath.canonical($0)) }
            if filtered != before {
                collections[index].paths = filtered
                changed = true
            }
        }
        guard changed else { return }
        do {
            try collectionDatabase.prune(validPaths: valid)
        } catch {
            reportCollectionError(error)
        }
    }
}
