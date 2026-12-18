import AppKit
import Foundation

extension Library {
    // MARK: - Burst groups
    @discardableResult
    func updateBurstVisibility() -> Bool {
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

    func coverOrdered(_ members: [Photo]) -> [Photo] {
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
            let members = coverOrdered(source.members.filter { storage.kept[$0.id] != nil && !removingIDs.contains($0.id) })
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
        burstTask = BackgroundTask.launch(priority: .utility) { [weak self] in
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

    func publishBurstRecomputeBatch(_ features: [URL: [Float]], done: Int, total: Int) async {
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
    func reattach(_ previous: BurstGroup) {
        let members = previous.members.filter { storage.kept[$0.id] != nil }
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

    func removeFromBursts(_ photoID: URL) {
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

    nonisolated static func groupBursts(_ photos: [Photo], captures: [URL: PhotoFilter.Capture],
                                                features: [URL: [Float]]) -> [BurstGroup] {
        // Keep the cover and its members in the same folder when switching scopes.
        let folders = Dictionary(grouping: photos) { $0.preview.deletingLastPathComponent() }
        return folders.values.flatMap { batch in
            BurstDetector.groups(photos: batch, captures: captures) { features[$0] }
        }
    }

    func scheduleBurstUpdate() {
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
        burstTask = BackgroundTask.launch(priority: .utility) { [weak self] in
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
