import Foundation

extension Library {
    var isQualitySource: Bool {
        if case .smartFolder(let id) = currentSource { return id.isQuality }
        return false
    }

    func connectQualityCache() {
        let owner = cache
        owner.onQualityResult = { [weak self, weak owner] photo, transform, checks, findings in
            guard let self, let owner, self.cache === owner, !self.importing,
                  self.qualityMask != 0, checks == QualityCheck.selected(self.qualityMask),
                  self.storage.kept[photo.id] != nil, self.transform(for: photo) == transform else { return }
            if self.qualityFindings[photo.id] ?? [] != findings {
                self.qualityFindings[photo.id] = findings.isEmpty ? nil : findings
                self.scheduleDerivedRefresh()
            }
        }
    }

    func configureQualityScan(mask: Int) {
        connectQualityCache()
        let mask = mask & QualityCheck.all
        guard qualityMask != mask else { return }
        qualityMask = mask
        qualityScanned = []
        qualityPaused = false
        cancelQualityScan()
        if mask == 0 {
            qualityFindings = [:]
        }
        refreshSmartFolderSets()
        scheduleQualityScan()
    }

    func qualityTransformsChanged(_ targets: [Photo]) {
        guard qualityMask != 0 else { return }
        for photo in targets {
            qualityFindings[photo.id] = nil
            qualityScanned.remove(photo.id)
        }
        refreshSmartFolderSets()
        scheduleQualityScan()
    }

    func cancelQualityScan() {
        qualityRefresh.cancel()
        qualityGeneration &+= 1
        qualityTask?.cancel()
        qualityTask = nil
        activity.finish(.quality)
    }

    func pauseQualityScan() {
        qualityPaused = true
        cancelQualityScan()
    }

    func resumeQualityScan() {
        qualityPaused = false
        scheduleQualityScan()
    }

    func scheduleQualityScan() {
        guard qualityMask != 0, !qualityPaused else { return }
        cancelQualityScan()
        guard !allPhotos.isEmpty else { return }
        activity.begin(.quality, "质量检查", detail: "正在准备照片…")
        qualityRefresh.schedule(after: .milliseconds(400)) { [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.startQualityScan()
        }
    }

    private func startQualityScan() {
        guard qualityMask != 0, !qualityPaused, !importing else {
            activity.finish(.quality)
            return
        }
        let generation = qualityGeneration
        let revision = catalogRevision
        let photos = allPhotos
        let scanned = qualityScanned
        let transforms = workspace.transforms ?? [:]
        let checks = QualityCheck.selected(qualityMask)
        let analyzer = cache.quality
        activity.begin(.quality, "质量检查", detail: "正在准备照片…")
        qualityTask = BackgroundTask.launch { [weak self] in
            let local = photos.filter { !$0.isPhotoLibraryAsset && !scanned.contains($0.id) }
            let total = local.count
            var batch: [URL: Set<QualityCheck>] = [:]
            var last = ContinuousClock.now
            for (index, photo) in local.enumerated() {
                guard !Task.isCancelled else { return }
                let findings = await analyzer.inspectFile(photo.id, transform: transforms[photo.id.path] ?? .init(), checks: checks)
                guard !Task.isCancelled else { return }
                batch[photo.id] = findings
                let done = index + 1
                if done == total || last.duration(to: .now) >= .seconds(1) {
                    let payload = batch
                    batch.removeAll(keepingCapacity: true)
                    await self?.publishQualityBatch(payload, done: done, total: total, generation: generation, revision: revision)
                    last = .now
                }
            }
            guard !Task.isCancelled else { return }
            await self?.finishQualityScan(generation: generation, revision: revision)
        }
    }

    private func publishQualityBatch(_ batch: [URL: Set<QualityCheck>], done: Int, total: Int,
                                     generation: Int, revision: Int) {
        guard qualityGeneration == generation, catalogRevision == revision, !Task.isCancelled else { return }
        qualityScanned.formUnion(batch.keys)
        var changed = false
        for (url, findings) in batch where qualityFindings[url] ?? [] != findings {
            qualityFindings[url] = findings.isEmpty ? nil : findings
            changed = true
        }
        activity.update(.quality, done: done, total: total, detail: "本地照片", progressText: "\(done.formatted()) / \(total.formatted()) 张")
        if changed { refreshSmartFolderSets() }
    }

    private func finishQualityScan(generation: Int, revision: Int) {
        guard qualityGeneration == generation, catalogRevision == revision, !Task.isCancelled else { return }
        qualityTask = nil
        activity.finish(.quality)
        refreshSmartFolderSets()
    }
}
