import AppKit
import Foundation

extension Library {
    func openCard(for device: CardTransfer.Device) {
        insertedDevice = nil
        showCard = true
        if !card.copying { card.scan(device) }
    }

    func configureLightroom() {
        guard sessionFile == Workspace.file else { return }
        lightroomTask?.cancel()
        lightroomMembers = [:]
        lightroomPendingAdds = []
        lightroomAddsRevision = -1
        let bridge = lightroom
        lightroomStatus = lightroomEnabled ? "等待 Lightroom Classic 响应" : "同步已关闭"
        lightroomTask = Task { [weak self] in
            await bridge.stop()
            while !Task.isCancelled, self?.lightroomEnabled == true {
                await self?.syncLightroom(bridge)
                do { try await Task.sleep(for: .milliseconds(300)) } catch { break }
            }
        }
    }

    func followLightroom(_ url: URL) {
        guard canImport, lightroomEnabled, lightroomFoldersEnabled,
              let files = lightroomMembers[PhotoPath.canonical(url)],
              let i = workspace.folders.firstIndex(where: { $0.id == url && !$0.recursive }),
              !workspace.folders.contains(where: { $0.recursive && url.pathComponents.starts(with: $0.id.pathComponents) }) else { return }
        workspace.folders[i].lightroomFiles = files
        if workspace.lightroomKnown == nil { workspace.lightroomKnown = [:] }
        workspace.lightroomKnown?[PhotoPath.canonical(url)] = files
        lightroomAddsRevision = -1
        scan(analyze: false, lightroomRefresh: true)
    }

    func retryLightroom(_ url: URL) {
        guard canImport, lightroomEnabled, lightroomFoldersEnabled else { return }
        workspace.clearLightroomRemoved(under: url)
        lightroomAddsRevision = -1
        scan(analyze: false, lightroomRefresh: true)
    }

    func hasLightroomRemoved(under url: URL) -> Bool {
        workspace.hasLightroomRemoved(under: url)
    }

    func syncLightroom(_ bridge: LightroomBridge) async {
        guard !busy, !importing, !readingRatings else { return }
        let revision = catalogRevision
        do {
            if lightroomFoldersEnabled, lightroomAddsRevision != revision {
                let snapshot = workspace
                let photos = allPhotos
                let index = storage
                let additions = try await BackgroundTask.run(priority: .utility) {
                    snapshot.lightroomAdditions(for: photos, storage: index)
                }
                guard !Task.isCancelled, revision == catalogRevision, !busy, !importing, !exporting else { return }
                lightroomPendingAdds = additions
                lightroomAddsRevision = revision
            }
            let ids = Array(syncPriority.prefix(64))
            let priority = ids.compactMap { storage.kept[$0] }
            let result = try await bridge.poll(photos: allPhotos, revision: revision,
                selected: inBin ? nil : selected, priority: priority,
                syncFolders: lightroomFoldersEnabled, additions: lightroomPendingAdds)
            guard !Task.isCancelled, revision == catalogRevision else { return }
            if lightroomStatus != result.status { lightroomStatus = result.status }
            syncPriority.subtract(result.submitted)
            for id in ids where storage.kept[id] == nil { syncPriority.remove(id) }
            var changed = false
            var positionsChanged = false
            for (photo, edit) in result.changes where storage.kept[photo.id] == photo {
                let id = photo.id
                let values = edit.applying()
                if pending[id] == nil, !syncPriority.contains(id), let rating = values.rating, ratings[id] != rating {
                    ratings[id] = rating
                    changed = true
                }
                if pendingLabels[id] == nil, !syncPriority.contains(id), edit.values["label"] != nil, labels[id] != values.colorLabel {
                    labels[id] = values.colorLabel
                    changed = true
                }
                let flag = values.flag == .unflagged ? nil : values.flag
                if pendingFlags[id] == nil, !syncPriority.contains(id), flags[id] != flag {
                    flags[id] = flag
                    changed = true
                }
                guard !addressWriting, !gpsWriting, !dateTimeWriting, !syncPriority.contains(id) else { continue }
                let coordinate = values.latitude.flatMap { lat in
                    values.longitude.flatMap { PhotoCoordinate(latitude: lat, longitude: $0) }
                }
                let old = address(for: photo)
                var address = values.address
                if old?.formatted == address?.formatted { address?.name = old?.name ?? "" }
                if self.coordinate(for: photo) != coordinate || old != address {
                    if workspace.addresses == nil { workspace.addresses = [:] }
                    if workspace.coordinates == nil { workspace.coordinates = [:] }
                    workspace.addresses?[id.path] = address
                    workspace.coordinates?[id.path] = coordinate
                    positionsChanged = true
                }
            }
            if positionsChanged {
                scheduleWorkspaceSave()
                previewRevision &+= 1
                scheduleDerivedRefresh()
            }
            if changed || positionsChanged {
                analyticsDirty = true
                footprintRevision &+= 1
                indexContentsChanged()
            }
            if !result.addResults.isEmpty {
                let handled = Set(result.addResults.map { $0.path })
                lightroomPendingAdds.removeAll { handled.contains($0) }
            }
            if result.members != nil || !result.addResults.isEmpty {
                lightroomAddsRevision = -1
            }
            if lightroomFoldersEnabled, let folders = result.folders, !busy, !importing, !exporting {
                let snapshot = workspace
                let generation = scanGeneration
                let discarded = allDiscarded
                let previousMembers = lightroomMembers
                let skipped = result.addResults.filter(\.skipped).map { $0.path }
                let update = try await BackgroundTask.run(priority: .utility) {
                    var copy = snapshot
                    let protected = Set(discarded.map { PhotoPath.canonical($0.id.deletingLastPathComponent()) })
                    let outcome = copy.syncLightroomFolders(folders, members: result.members,
                                                            keepingTrashIn: protected, skipped: skipped)
                    return (workspace: copy, outcome: outcome, inventoryChanged: result.members != previousMembers)
                }
                guard !Task.isCancelled, lightroomEnabled, lightroomFoldersEnabled, !busy, !importing,
                      !exporting, generation == scanGeneration, revision == catalogRevision else { return }
                if update.inventoryChanged, let members = result.members { lightroomMembers = members }
                guard update.outcome.changed else { return }
                workspace.folders = update.workspace.folders
                workspace.lightroomFolders = update.workspace.lightroomFolders
                workspace.lightroomKnown = update.workspace.lightroomKnown
                workspace.lightroomRemoved = update.workspace.lightroomRemoved
                if workspace.active != nil, workspace.sources.isEmpty {
                    workspace.active = nil
                    currentSource = .allPhotos
                    sourceBeforeTrash = .allPhotos
                }
                if update.outcome.needsScan {
                    lightroomAddsRevision = -1
                    scan(analyze: false, lightroomRefresh: true)
                } else { scheduleWorkspaceSave() }
            }
        } catch is CancellationError {
            return
        } catch {
            lightroomStatus = "同步失败。" + error.localizedDescription
            await bridge.stop()
        }
    }

    func start(arguments: [String]) {
        guard !started else { return }
        started = true
        configureLightroom()
        if includeICloudPhotos { beginObservingPhotoLibrary() }
        do {
            workspace = try workspaceDatabase.load()
        } catch {
            issue = "无法读取图库记录。\n\(error.localizedDescription)"
            return
        }
        if sessionFile == Workspace.file {
            let database = sessionFile
            BackgroundTask.launch(priority: .utility) {
                try? WorkspaceBackup.backupIfNeeded(database: database)
            }
        }
        backup.reload()
        if sessionFile == Workspace.file {
            backup.scheduleAutomaticDataBackup()
        }
        let restoredSource: PhotoSource = browsePosition.inBin
            ? .trash
            : (workspace.active.map { .folder($0) } ?? .allPhotos)
        currentSource = restoredSource
        sourceBeforeTrash = workspace.active.map { .folder($0) } ?? .allPhotos
        inBin = restoredSource == .trash
        if includeICloudPhotos { loadPhotoLibrary() }
        restoringSession = true
        Task {
            await semantic.prepare()
            restoringSession = false
            if semantic.isReady { prepareSmartCategoryPrototypes() }
        }
        let urls = arguments.indices.compactMap { i -> URL? in
            guard arguments[i] == "--folder", arguments.indices.contains(i + 1) else { return nil }
            return URL(filePath: arguments[i + 1], directoryHint: .isDirectory)
        }
        if !urls.isEmpty { open(urls, recursive: arguments.contains("--recursive")) }
        else if !folders.isEmpty { scan(analyze: false) }
    }

    func schedulePositionSave() {
        guard !backup.restoring else { return }
        saveDebouncer.schedule(after: .milliseconds(200)) { [weak self] in
            guard let self else { return }
            let scope = workspace.positionScope
            let position = browsePosition
            let database = workspaceDatabase
            workspaceQueue.async { [weak self] in
                do { try database.savePosition(position, scope: scope) }
                catch {
                    let message = error.localizedDescription
                    Task { @MainActor in self?.issue = "无法保存图库记录。\n\(message)" }
                }
            }
        }
    }

    func scheduleWorkspaceSave() {
        guard !backup.restoring else { return }
        saveDebouncer.schedule(after: .milliseconds(200)) { [weak self] in
            guard let self else { return }
            let snapshot = workspace
            let database = workspaceDatabase
            workspaceQueue.async { [weak self] in
                do { try database.save(snapshot) }
                catch {
                    let message = error.localizedDescription
                    Task { @MainActor in self?.issue = "无法保存图库记录。\n\(message)" }
                }
            }
        }
    }

    func save() {
        guard !backup.restoring else { return }
        saveDebouncer.cancel()
        let current = workspace
        let database = workspaceDatabase
        do { try workspaceQueue.sync { try database.save(current) } }
        catch { issue = "无法保存图库记录。\n\(error.localizedDescription)" }
    }

    /// Jumps to the given photo in preview, switching to the full library if needed.
    func revealPhoto(_ id: URL) {
        guard !busy, !exporting, !importing else { return }
        showsFootprintMap = false
        if inBin { toggleBin() }
        if filter.active || searchActive {
            searchQuery = ""
            filter = PhotoFilter()
        }
        guard storage.kept[id] != nil else { return }
        if !photos.contains(where: { $0.id == id }) { browse(nil) }
        mode = .preview
        grid = false
        if let group = burstGroup(for: Photo(preview: id)), hiddenBursts.contains(id) { toggleBurst(group.id) }
        if let index = items.firstIndex(where: { $0.id == id }) { select(index) }
    }

    func warmCache(_ batch: [Photo]) {
        guard !batch.isEmpty else { return }
        let disk = cache.disk
        warmTask = Task(priority: .utility) {
            // Avoid generating and immediately evicting thousands of 2880px frames.
            // Budget 2 MiB per frame for speculative work. Navigation still prefetches neighbors.
            let fits = batch.count <= DiskCache.Kind.previews.limit / (2 << 20)
            let targets = await disk.missing(batch, includePreviews: fits)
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
        backup.shutdown()
        lightroomTask?.cancel()
        lightroomTask = nil
        if sessionFile == Workspace.file { Task { [lightroom] in await lightroom.stop() } }
        gpsTask?.cancel()
        gpsTask = nil
        gpsWriting = false
        gpsProgress = nil
        scanTask?.cancel()
        pauseQualityScan()
        cache.onQualityResult = nil
        matchTask?.cancel()
        photoLibraryTask?.cancel()
        photoLibraryRefresh.cancel()
        photoLibrary.stopObserving()
        optionsRefresh.cancel()
        warmTask?.cancel()
        readTask?.cancel()
        indexTask?.cancel()
        burstTask?.cancel()
        burstProgress = nil
        semanticQueryTask?.cancel()
        visualTask?.cancel()
        visualTask = nil
        rankingTask?.cancel()
        indexGeneration &+= 1
        analyticsGeneration &+= 1
        analyticsTask?.cancel()
        analyticsTask = nil
        analyticsProgress = nil
        metadataSave.cancel()
        cancelShutterScan()
        for task in shutterTasks.values { task.cancel() }
        shutterTasks = [:]
        shutterRequests = []
        derivedRefresh.cancel()
        smartPrototypeTask?.cancel()
        smartPrototypeTask = nil
        smartPrototypesSignature = nil
        smartFolderTask?.cancel()
        smartFolderTask = nil
        smartFolderGeneration &+= 1
        smartFolderRefreshing = false
        metadataStore.enqueue(metadataRecords.takeChanges())
        metadataStore.flush()
        card.finish()
        save()
        workspaceQueue.sync {}
        cache.disk.flush()
    }
}
