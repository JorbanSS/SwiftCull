import AppKit
import Foundation

extension Library {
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
        if currentSource == .allPhotos { photos = allPhotos }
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
        if matching { updateMatches() }
        quickFinished = lastQuickPhoto && !items.isEmpty
        guard !drainingTrash else { return }
        drainingTrash = true
        moving = true
        Task { await drainRemovals() }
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
        defer {
            drainingTrash = false
            moving = false
            refreshDerivedSources()
            deferOptionsRefresh()
            rememberSelection()
        }
        while let removal = removals.first {
            let photo = removal.photo
            do {
                let moved = try await BackgroundTask.run(priority: .userInitiated) { try RecycleBin.discard(photo) }
                removals.removeFirst()
                savedIndices[moved.id] = removal.allSlot
                removedGroups[moved.id] = removal.group
                fileRevision &+= 1
                storage.move(photo, to: moved, restoring: false)
                allDiscarded.insert(moved, at: 0)
                if case .folder = currentSource {
                    if removal.slot != nil { discarded.insert(moved, at: 0) }
                } else {
                    discarded = allDiscarded
                }
                transferState(from: photo, to: moved)
                removePhotoFromCollections(photo)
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

    func lowStarRAWTargets(_ stars: Int) -> [Photo] {
        guard !inBin else { return [] }
        let edits = pending
        let starsByPhoto = ratings
        return pairs.filter { (edits[$0.id] ?? starsByPhoto[$0.id] ?? 0) == stars }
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
                    let outcome = try await BackgroundTask.run(priority: .userInitiated) {
                        try RecycleBin.discardRAW(photo)
                    }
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
            refreshDerivedSources()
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

    func binTargets(_ clicked: Photo?) -> [Photo] {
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
    func processBin(_ targets: [Photo], restoring: Bool) {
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
                        let original = try await BackgroundTask.run(priority: .userInitiated) {
                            try RecycleBin.restore(photo)
                        }
                        restored = acceptRestored(original, from: photo)
                    } else {
                        _ = try await BackgroundTask.run(priority: .userInitiated) { try RecycleBin.delete(photo) }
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
            if !failures.isEmpty { issue = failures.prefix(3).joined(separator: "\n") }
        }
    }

    func acceptRestored(_ original: Photo, from photo: Photo) -> URL {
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

    func forget(_ photo: Photo) {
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
        positionVersion[id] = nil
        syncPriority.remove(id)
        savedIndices[id] = nil
        removedGroups[id] = nil
        invalidateMetadataRecord(for: photo)
    }

    func currentImportPhoto(_ photo: Photo) -> Photo? {
        var current = photo
        while let moved = importMoves[current.id] { current = moved }
        return storage.sizes[current.id] == nil ? nil : current
    }

    func transferState(from old: Photo, to new: Photo) {
        if readingRatings || searchIndexing {
            importMoves[new.id] = nil
            importMoves[old.id] = new
        }
        if syncPriority.remove(old.id) != nil { syncPriority.insert(new.id) }
        positionVersion[new.id] = positionVersion.removeValue(forKey: old.id)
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
}
