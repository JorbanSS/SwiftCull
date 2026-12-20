import AppKit
import Foundation

extension Library {
    func discard(animate: Bool) {
        guard canMove, let photo = selected else { return }
        discard(photo: photo, animate: animate)
    }

    func discard(photo: Photo, animate: Bool = false, replaying: Bool = false) {
        guard canDiscard(photo), !inBin, replaying == history.isReplaying else { return }
        let before = historyPosition
        let slot = photos.indices.contains(index) && photos[index] == photo ? index : photos.firstIndex(of: photo)
        let allSlot = slot.flatMap { allPhotos.indices.contains($0) && allPhotos[$0] == photo ? $0 : nil }
            ?? allPhotos.firstIndex(of: photo)
        guard slot != nil || allSlot != nil else { return }
        optionsRefresh.cancel()
        if storage.scanOrder.isEmpty { storage.scanOrder = allPhotos }
        let wasSelected = selected?.id == photo.id
        let lastQuickPhoto = quick && !comparing && !grid && wasSelected && index + 1 == items.count
        let nextID = wasSelected ? nil : selected?.id
        let wasMarked = marked.remove(photo.id) != nil
        removingIDs.insert(photo.id)
        removals.append(Removal(photo: photo, slot: slot, allSlot: allSlot,
                                marked: wasMarked, group: burstGroup(for: photo)))
        anchor = nil
        if animate { deletion += 1 }
        if let allSlot { allPhotos.remove(at: allSlot) }
        if photo.isPhotoLibraryAsset {
            photoLibraryPhotos.removeAll { $0.id == photo.id }
        }
        if currentSource == .allPhotos { photos = allPhotos }
        else if currentSource == .photoLibrary { photos = includeICloudPhotos ? photoLibraryPhotos : [] }
        else if let slot { photos.remove(at: slot) }
        if !visualResults.isEmpty { visualResults.removeAll { $0.id == photo.id } }
        if visualScores[photo.id] != nil { visualScores.removeValue(forKey: photo.id) }
        removeFromBursts(photo.id)
        removeComparisonPhoto(photo.id)
        if filter.active || searchActive {
            filtered.removeAll { $0.id == photo.id }
        }
        let position = wasSelected ? index : (nextID.flatMap { id in items.firstIndex { $0.id == id } } ?? index)
        select(position, remember: false)
        if matching { updateMatches() }
        quickFinished = lastQuickPhoto && !items.isEmpty
        recordStep(.discard, photo: photo, from: before)
        guard !drainingTrash else { return }
        drainingTrash = true
        let stepID = replayStepID
        Task {
            await drainRemovals()
            historyWriteFinished(stepID, success: storage.kept[photo.id] == nil)
        }
    }

    func discardTargets(_ targets: [Photo]) {
        for photo in targets where canDiscard(photo) {
            discard(photo: photo, animate: false)
        }
    }

    func discardActionTargets() {
        discardTargets(collectionActionTargets)
    }

    func drainRemovals() async {
        var removed: [Photo] = []
        var rolledBack = false
        defer {
            drainingTrash = false
            removingIDs.removeAll(keepingCapacity: true)
            removePhotosFromDerivedSources(removed)
            if rolledBack {
                collectionCacheKey = nil
                refreshDerivedSources(sync: false)
            } else if needsDynamicScopeSync {
                syncDynamicScope()
            }
            deferOptionsRefresh()
            rememberSelection()
        }
        let store = editStore
        while !removals.isEmpty {
            let batch = removals.map(\.photo)
            do {
                try await BackgroundTask.run(priority: .userInitiated) {
                    _ = try store.markDiscarded(batch)
                }
                for entry in removals.prefix(batch.count) {
                    let photo = entry.photo
                    if let group = entry.group { removedGroups[photo.id] = group }
                    storage.setDiscarded(true, for: photo)
                }
                allDiscarded.insert(contentsOf: batch.reversed(), at: 0)
                let libraryDiscarded = batch.filter(\.isPhotoLibraryAsset)
                if !libraryDiscarded.isEmpty {
                    photoLibraryDiscarded.insert(contentsOf: libraryDiscarded.reversed(), at: 0)
                }
                if case .folder = currentSource {
                    let local = removals.prefix(batch.count).filter { $0.slot != nil }.map(\.photo)
                    discarded.insert(contentsOf: local.reversed(), at: 0)
                } else if currentSource == .photoLibrary {
                    discarded = includeICloudPhotos ? allDiscarded.filter(\.isPhotoLibraryAsset) : []
                } else { discarded = allDiscarded }
                removals.removeFirst(batch.count)
                removed.append(contentsOf: batch)
                fileRevision &+= 1
                analyticsDirty = true
                await removeDiscardedFromCollections(batch)
            } catch {
                guard let photo = batch.first else { return }
                rolledBack = true
                if !history.isReplaying { history.reset() }
                // Undo uncommitted removals in reverse so their original offsets remain valid.
                for entry in removals.reversed() {
                    if let slot = entry.slot, slot <= photos.count {
                        photos.insert(entry.photo, at: slot)
                    }
                    if let allSlot = entry.allSlot, allSlot <= allPhotos.count {
                        allPhotos.insert(entry.photo, at: allSlot)
                    }
                    if entry.photo.isPhotoLibraryAsset,
                       !photoLibraryPhotos.contains(where: { $0.id == entry.photo.id }) {
                        photoLibraryPhotos.append(entry.photo)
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

    func lowStarRAWTargets(_ stars: Int) -> [Photo] {
        guard !inBin else { return [] }
        let edits = pending
        let starsByPhoto = ratings
        return pairs.filter { (edits[$0.id] ?? starsByPhoto[$0.id] ?? 0) == stars }
    }

    /// Hide only the RAW companion, keeping the JPEG visible.
    func cleanupRAW(_ targets: [Photo]) {
        guard canCleanupRAW else { return }
        let requested = Set(targets.filter { $0.raw != nil && storage.kept[$0.id] != nil }.map(\.id))
        guard !requested.isEmpty else { return }
        if storage.scanOrder.isEmpty { storage.scanOrder = allPhotos }
        let pairs = allPhotos.filter { $0.raw != nil && requested.contains($0.id) }
        guard !pairs.isEmpty else { return }
        let companions = pairs.compactMap { $0.raw.map { Photo(preview: $0) } }
        let store = editStore
        exclusiveMove = true
        Task {
            defer { exclusiveMove = false }
            do {
                let marks = try await BackgroundTask.run(priority: .userInitiated) {
                    try store.markDiscarded(companions, rawOnly: true)
                }
                let ids = Set(pairs.map(\.id))
                for (i, photo) in pairs.enumerated() {
                    let remaining = Photo(preview: photo.preview)
                    invalidateMetadataRecord(for: photo)
                    storage.detachRAW(from: photo, remaining: remaining, discarded: companions[i], rawSize: marks[i].preview.size)
                }
                allPhotos = allPhotos.map { ids.contains($0.id) ? Photo(preview: $0.id) : $0 }
                photos = photos.map { ids.contains($0.id) ? Photo(preview: $0.id) : $0 }
                allDiscarded.insert(contentsOf: companions.reversed(), at: 0)
                discarded.insert(contentsOf: companions.reversed(), at: 0)
                fileRevision &+= 1
                analyticsDirty = true
                refreshDerivedSources()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
                rebuild(keeping: selected?.id, fallback: index)
                rememberSelection()
            } catch { issue = "RAW 未能移入回收站。\n\(error.localizedDescription)" }
        }
    }

    func binTargets(_ clicked: Photo?) -> [Photo] {
        guard inBin else { return [] }
        if let clicked {
            guard currentResults.contains(clicked) else { return [] }
            if !selecting || !marked.contains(clicked.id) { return [clicked] }
        }
        if selecting { return exportPhotos }
        return selected.map { [$0] } ?? []
    }

    var canUndoDiscard: Bool {
        inBin ? canDeletePermanently : !discarded.isEmpty && !busy && !importing
    }

    func undoDiscard() {
        guard canUndoDiscard else { return }
        if inBin { restoreSelection() }
        else if let last = discarded.first { restore(last) }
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

    /// Freeze the targets for the transaction. Failed items stay selected for retry.
    func processBin(_ targets: [Photo], restoring: Bool) {
        guard !busy, !importing, !targets.isEmpty else { return }
        let requested = Set(targets)
        let batch = discarded.filter { requested.contains($0) }
        guard !batch.isEmpty else { return }
        exclusiveMove = true
        let stepID = replayStepID
        Task {
            defer {
                exclusiveMove = false
                historyWriteFinished(stepID, success: storage.kept[batch[0].id] != nil)
            }
            let store = editStore, snapshot = storage
            let localBatch = batch.filter { !$0.isPhotoLibraryAsset }
            let libraryBatch = batch.filter(\.isPhotoLibraryAsset)
            var result = TrashResult(storage: snapshot)
            do {
                if restoring {
                    result = try await BackgroundTask.run(priority: .userInitiated) {
                        var combined = TrashResult(storage: snapshot)
                        if !localBatch.isEmpty {
                            combined = try store.processTrash(localBatch, restoring: true, storage: snapshot)
                        }
                        if !libraryBatch.isEmpty {
                            let virtual = try store.processTrash(libraryBatch, restoring: true, storage: combined.storage)
                            combined.storage = virtual.storage
                            combined.completed += virtual.completed
                            combined.failures += virtual.failures
                            combined.restored += virtual.restored
                            combined.merged += virtual.merged
                        }
                        return combined
                    }
                } else {
                    if !localBatch.isEmpty {
                        result = try await BackgroundTask.run(priority: .userInitiated) {
                            try store.processTrash(localBatch, restoring: false, storage: snapshot)
                        }
                    }
                    if !libraryBatch.isEmpty {
                        do {
                            try await deletePhotoLibraryAssets(libraryBatch)
                            let index = try await BackgroundTask.run(priority: .utility) {
                                try store.trashIndex(for: libraryBatch)
                            }
                            let ids = libraryBatch.compactMap { index[TrashMark.path($0.id)]?.order }
                            try await BackgroundTask.run(priority: .userInitiated) {
                                try store.removeTrashMarks(ids)
                            }
                            for photo in libraryBatch {
                                result.storage.remove(photo, discarded: true)
                            }
                            result.completed += libraryBatch
                            let identifiers = Set(libraryBatch.compactMap { PhotoLibraryPath.assetID(from: $0.id) })
                            forgetPhotoLibraryCache(identifiers: identifiers)
                        } catch {
                            result.failures.append("照片图库删除失败：\(error.localizedDescription)")
                        }
                    }
                }
            } catch {
                issue = error.localizedDescription
                return
            }
            let completed = Set(result.completed.map(\.id))
            var restored = result.completed.last?.id
            if !completed.isEmpty {
                let current = selected?.id
                fileRevision &+= 1
                storage = result.storage
                if restoring {
                    allPhotos = result.restored
                    if includeICloudPhotos {
                        photoLibraryPhotos = result.restored.filter(\.isPhotoLibraryAsset)
                    }
                    for photo in result.completed {
                        if let group = removedGroups.removeValue(forKey: photo.id) { reattach(group) }
                    }
                    for pair in result.merged {
                        invalidateMetadataRecord(for: pair)
                        if let raw = pair.raw {
                            if raw == restored { restored = pair.id }
                            forget(Photo(preview: raw))
                        }
                    }
                } else {
                    for photo in result.completed {
                        ledger.recordDeletion(bytes: snapshot.sizes[photo.id] ?? 0,
                                              folder: photo.id.deletingLastPathComponent().path)
                        forget(photo)
                    }
                }
                discarded.removeAll { completed.contains($0.id) }
                allDiscarded.removeAll { completed.contains($0.id) }
                photoLibraryDiscarded.removeAll { completed.contains($0.id) }
                marked.subtract(completed)
                if marked.isEmpty { endSelection() }
                if restoring {
                    refreshDerivedSources(sync: false)
                    let underlying: PhotoSource
                    if inBin {
                        underlying = sourceBeforeTrash == .trash ? .allPhotos : sourceBeforeTrash
                    } else {
                        underlying = currentSource
                    }
                    photos = photos(for: underlying)
                    lastPosition = restoredIndex(restored, fallback: lastPosition, in: photos)
                } else {
                    pruneInvalidCollections()
                    saveLedger()
                    refreshDerivedSources(sync: false)
                }
                analyticsDirty = true
                refreshOptions()
                if visualSearchActive { refreshVisualMatches(rebuild: false) }
                rebuild(keeping: inBin ? current : restored, fallback: inBin ? index : lastPosition)
                rememberSelection()
            }
            if !result.failures.isEmpty { issue = result.failures.prefix(3).joined(separator: "\n") }
        }
    }

    func forget(_ photo: Photo) {
        let id = photo.id
        workspace.transforms?[id.path] = nil
        workspace.addresses?[id.path] = nil
        if workspace.coordinates?.removeValue(forKey: id.path) != nil { footprintRevision += 1 }
        captures[id] = nil
        annotations[id] = nil
        qualityFindings[id] = nil
        qualityScanned.remove(id)
        semanticVectors[id] = nil
        featureVectors[id] = nil
        ratings[id] = nil
        labels[id] = nil
        flags[id] = nil
        written.remove(id)
        positionVersion[id] = nil
        syncPriority.remove(id)
        cache.invalidatePreview(id)
        removedGroups[id] = nil
        invalidateMetadataRecord(for: photo)
    }

    func currentImportPhoto(_ photo: Photo) -> Photo? {
        storage.sizes[photo.id] == nil ? nil : photo
    }
}
