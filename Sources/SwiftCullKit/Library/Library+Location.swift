import AppKit
import Foundation
import UniformTypeIdentifiers

extension Library {
    func address(for photo: Photo) -> PhotoAddress? {
        workspace.addresses?[photo.id.path]
    }

    func coordinate(for photo: Photo) -> PhotoCoordinate? {
        workspace.coordinates?[photo.id.path]
    }

    func footprintDataset(for query: FootprintQuery) async -> FootprintDataset {
        let photos = allPhotos
        if query == FootprintQuery() {
            return await footprintDatasetIncremental(photos: photos)
        }
        let captures = self.captures
        var mergedRatings = self.ratings
        for (url, value) in pending { mergedRatings[url] = value }
        let ratings = mergedRatings
        let coordinates = workspace.coordinates ?? [:]
        let storage = self.storage
        return await BackgroundTask.perform(priority: .userInitiated) {
            FootprintDataBuilder.build(photos: photos, captures: captures, ratings: ratings,
                                       coordinates: coordinates, storage: storage, query: query)
        }
    }

    func cachedFootprintSnapshot() -> FootprintDataset? {
        footprintSnapshotCache
    }

    func footprintDatasetIncremental(photos: [Photo]) async -> FootprintDataset {
        let revision = footprintRevision
        footprintBuildGeneration &+= 1
        let generation = footprintBuildGeneration
        let result = await FootprintDataBuilder.incremental(
            photos: photos, captures: captures, ratings: ratings, pending: pending,
            coordinates: workspace.coordinates ?? [:], previous: footprintPhotoCache)
        guard !Task.isCancelled, revision == footprintRevision, generation == footprintBuildGeneration else {
            return footprintSnapshotCache ?? result.dataset
        }
        footprintIncrementalRebuildCount += result.rebuilt
        footprintPhotoCache = result.cache
        footprintSnapshotCache = result.dataset
        return result.dataset
    }

    func requestAddress(for photos: [Photo]) {
        guard !photos.isEmpty else { return }
        addressRequest = AddressRequest(photos: photos)
    }

    func setAddress(_ address: PhotoAddress?, for photos: [Photo]) async throws {
        guard !photos.isEmpty else { return }
        if let address, address.formatted.isEmpty { throw FileIssue("地址不能为空。") }
        guard !inBin else { throw FileIssue("回收站中的照片不能修改地址。") }
        guard !moving, !addressWriting, !dateTimeWriting, !gpsWriting, !importing, !exporting else {
            throw FileIssue("正在处理其他操作，请稍后再试。")
        }
        addressWriting = true
        defer { addressWriting = false }
        let store = editStore
        let failedWrites = await BackgroundTask.perform(priority: .userInitiated) {
            let fields = CatalogEdit.address(address)
            return store.writeBatch(photos.map { ($0, fields) }).map { (photo: photos[$0.index], message: $0.message) }
        }
        var values = workspace.addresses ?? [:]
        var coordinates = workspace.coordinates ?? [:]
        let failed = Set(failedWrites.map(\.photo.id))
        var changed = false
        for photo in photos where !failed.contains(photo.id) {
            positionVersion[photo.id, default: 0] += 1
            syncPriority.insert(photo.id)
            if let address {
                values[photo.id.path] = address
                if let latitude = address.latitude, let longitude = address.longitude,
                   let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                    coordinates[photo.id.path] = coordinate
                } else {
                    coordinates.removeValue(forKey: photo.id.path)
                }
            } else {
                values.removeValue(forKey: photo.id.path)
                coordinates.removeValue(forKey: photo.id.path)
            }
            changed = true
        }
        if changed {
            workspace.addresses = values.isEmpty ? nil : values
            workspace.coordinates = coordinates.isEmpty ? nil : coordinates
            analyticsDirty = true
            footprintRevision += 1
            save()
            previewRevision += 1
            refreshDerivedSources()
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            else { select(index, remember: false) }
        }
        if !failedWrites.isEmpty {
            let failures = failedWrites.map { "\($0.photo.name)：\($0.message)" }
            let prefix = failures.count == photos.count ? "地址未能保存到图库。" : "部分地址未能保存到图库。"
            throw FileIssue(prefix + "\n" + failures.prefix(4).joined(separator: "\n"))
        }
    }

    func removeAddress(for photo: Photo) {
        Task {
            do { try await setAddress(nil, for: [photo]) }
            catch { issue = error.localizedDescription }
        }
    }

    func chooseGPXFiles() {
        guard !inBin, !busy, !importing, !exporting else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        var types: [UTType] = [.commaSeparatedText, .tabSeparatedText]
        if let gpx = UTType(filenameExtension: "gpx") { types.append(gpx) }
        panel.allowedContentTypes = types
        panel.message = "选择 GPX 轨迹或 CSV 足迹文件"
        panel.prompt = "继续"
        guard panel.runModal() == .OK else { return }
        presentGPXMatch(urls: panel.urls)
    }

    func presentGPXMatch(urls: [URL]) {
        guard !inBin else { return }
        guard !busy, !importing, !exporting else {
            issue = "正在处理其他操作，请稍后再试。"
            return
        }
        let supported: Set<String> = ["gpx", "csv", "tsv"]
        let files = urls.filter { $0.isFileURL && supported.contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else {
            issue = "请选择 .gpx 轨迹或 .csv 足迹文件。"
            return
        }
        let targets = gpxMatchTargets
        guard !targets.isEmpty else {
            issue = "没有可补充位置的照片。"
            return
        }
        gpxMatchRequest = GPXMatchRequest(files: files, targets: targets)
    }

    func archiveGPXTracks(_ parsed: [GPXTrack], source: String) {
        let archived = GPXTrackStore.archive(parsed, source: source)
        guard !archived.isEmpty else { return }
        gpxTracks.append(contentsOf: archived)
        persistGPXTracks()
    }

    func removeGPXTrack(_ id: UUID) {
        let before = gpxTracks.count
        gpxTracks.removeAll { $0.id == id }
        guard gpxTracks.count != before else { return }
        persistGPXTracks()
    }

    func persistGPXTracks() {
        do {
            try GPXTrackStore.save(gpxTracks, to: gpxTracksFile)
        } catch {
            issue = "无法保存 GPX 轨迹存档。\n\(error.localizedDescription)"
        }
    }

    func loadGPXPhotoInfo(for photos: [Photo]) async throws -> [URL: GPXPhotoInfo] {
        _ = await materialize(photos.filter(\.isPhotoLibraryAsset))
        let store = editStore
        return try await BackgroundTask.run(priority: .userInitiated) {
            var info = try GPXPhotoTimingReader.read(photos)
            let records = try store.load()
            for photo in photos {
                guard let key = try? EditStore.Key(photo), let record = records[key] else { continue }
                let meta = record.applying()
                if record.values["gps"] != nil {
                    info[photo.id]?.existing = meta.latitude.flatMap { lat in
                        meta.longitude.flatMap { PhotoCoordinate(latitude: lat, longitude: $0) }
                    }
                }
                if record.values["location"] != nil { info[photo.id]?.existingLocation = meta.location }
            }
            return info
        }
    }

    @discardableResult
    func startGPXWrite(plan: GPXMatchPlan) -> Bool {
        guard !gpsWriting, !moving, !addressWriting, !dateTimeWriting, !importing, !exporting, !inBin,
              pending.isEmpty, pendingLabels.isEmpty, pendingFlags.isEmpty else {
            issue = "正在处理其他操作，请稍后再试。"
            return false
        }
        let entries: [(photo: Photo, location: GPXMatchLocation, fallback: GPXLocationSnapshot)] = plan.writeItems.compactMap { item in
            item.location.map {
                (item.photo, $0, GPXLocationSnapshot(latitude: item.existing?.latitude,
                                                     longitude: item.existing?.longitude,
                                                     altitude: nil,
                                                     location: item.existingLocation))
            }
        }
        guard !entries.isEmpty else { return false }
        let options = plan.options
        let store = editStore
        gpsWriting = true
        gpsProgress = JobProgress(title: "写入位置", total: entries.count)
        gpsTask = Task { [weak self] in
            guard let self else { return }
            var written: [GPXWriteItem] = []
            var failures: [String] = []
            for (index, entry) in entries.enumerated() {
                if Task.isCancelled { break }
                self.gpsProgress = JobProgress(title: "写入位置", done: index, total: entries.count)
                do {
                    let saved = try await BackgroundTask.run(priority: .userInitiated) { () -> GPXWriteItem in
                        let previous = GPXLocationSnapshot(metadata: try store.read(entry.photo).applying())
                        let item = GPXWriteItem(photo: entry.photo, location: entry.location, previous: previous)
                        try store.writeGPS(item, includeAltitude: options.writeAltitude)
                        return item
                    }
                    written.append(saved)
                } catch {
                    failures.append("\(entry.photo.name)：\(error.localizedDescription)")
                }
            }

            var cache = self.workspace.geocodeCache ?? [:]
            var addedLocations: [URL: String] = [:]
            if options.supplementPlaceName, !written.isEmpty, !Task.isCancelled {
                var grouped: [String: [(photo: Photo, coordinate: PhotoCoordinate)]] = [:]
                for item in written {
                    grouped[item.coordinate.geocodeKey, default: []].append((item.photo, item.coordinate))
                }
                let missing = grouped.keys.filter { cache[$0] == nil }.sorted()
                if !missing.isEmpty {
                    let geocoder = PlaceGeocoder()
                    for (index, key) in missing.enumerated() {
                        if Task.isCancelled { break }
                        self.gpsProgress = JobProgress(title: "补充地名", done: index, total: missing.count)
                        guard let coordinate = grouped[key]?.first?.coordinate else { continue }
                        if let name = await geocoder.placeName(for: coordinate) {
                            cache[key] = name
                        }
                    }
                }
                if !Task.isCancelled {
                    let locationEntries = grouped
                        .flatMap { key, values in values.map { (key: key, photo: $0.photo) } }
                        .filter { cache[$0.key] != nil }
                    for (index, entry) in locationEntries.enumerated() {
                        if Task.isCancelled { break }
                        self.gpsProgress = JobProgress(title: "补充地名", done: index, total: locationEntries.count)
                        guard let name = cache[entry.key] else { continue }
                        do {
                            try await BackgroundTask.run(priority: .userInitiated) {
                                try store.write(["location": name], to: entry.photo)
                            }
                            addedLocations[entry.photo.id] = name
                        } catch {
                            failures.append("\(entry.photo.name)：\(error.localizedDescription)")
                        }
                    }
                }
            }

            self.gpsProgress = nil
            self.gpsWriting = false
            self.gpsTask = nil
            if !written.isEmpty {
                var coordinates = self.workspace.coordinates ?? [:]
                var addresses = self.workspace.addresses ?? [:]
                for item in written {
                    let path = item.photo.id.path
                    coordinates[path] = item.coordinate
                    if let existing = addresses[path], !existing.formatted.isEmpty {
                        addresses[path] = PhotoAddress(name: existing.name, formatted: existing.formatted,
                                                       latitude: item.coordinate.latitude,
                                                       longitude: item.coordinate.longitude)
                    }
                    self.positionVersion[item.photo.id, default: 0] += 1
                    self.syncPriority.insert(item.photo.id)
                }
                for item in written {
                    if let name = addedLocations[item.photo.id] {
                        addresses[item.photo.id.path] = PhotoAddress(formatted: name,
                                                                    latitude: item.coordinate.latitude,
                                                                    longitude: item.coordinate.longitude)
                    }
                }
                self.workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                self.workspace.addresses = addresses.isEmpty ? nil : addresses
                self.workspace.geocodeCache = cache.isEmpty ? nil : cache
                self.gpxUndo = GPXUndoBatch(changes: written.map { .init(photo: $0.photo, previous: $0.previous) })
                self.footprintRevision += 1
                self.previewRevision += 1
                self.analyticsDirty = true
                self.save()
                self.refreshDerivedSources()
                if self.searchActive { self.rebuild(keeping: self.selected?.id, fallback: self.index) }
                else { self.select(self.index, remember: false) }
            }
            if !failures.isEmpty {
                let prefix = failures.count == entries.count ? "位置写入失败。" : "部分位置未能写入。"
                self.issue = prefix + "\n" + failures.prefix(4).joined(separator: "\n")
            }
        }
        return true
    }

    func cancelGPXWrite() {
        guard gpsTask != nil else { return }
        gpsTask?.cancel()
        if let progress = gpsProgress {
            gpsProgress = JobProgress(title: progress.title, done: progress.done,
                                      total: progress.total, detail: "正在取消…", progressText: "正在取消…")
        }
    }

    func undoGPXMatch() {
        guard let undo = gpxUndo, !undo.changes.isEmpty,
              !gpsWriting, !moving, !addressWriting, !dateTimeWriting, !importing, !exporting, !inBin,
              pending.isEmpty, pendingLabels.isEmpty, pendingFlags.isEmpty else { return }
        let changes = undo.changes
        let store = editStore
        gpsWriting = true
        gpsProgress = JobProgress(title: "撤销位置写入", total: changes.count)
        gpsTask = Task { [weak self] in
            guard let self else { return }
            var queue = changes
            var restored: [GPXUndoBatch.Change] = []
            var failed: [GPXUndoBatch.Change] = []
            var failures: [String] = []
            while !queue.isEmpty {
                if Task.isCancelled { break }
                let change = queue.removeFirst()
                self.gpsProgress = JobProgress(title: "撤销位置写入",
                                               done: changes.count - queue.count - 1,
                                               total: changes.count)
                do {
                    try await BackgroundTask.run(priority: .userInitiated) {
                        try store.restore(change.previous, to: change.photo)
                    }
                    restored.append(change)
                } catch {
                    failed.append(change)
                    failures.append("\(change.photo.name)：\(error.localizedDescription)")
                }
            }
            self.gpsProgress = nil
            self.gpsWriting = false
            self.gpsTask = nil
            let remaining = queue + failed
            if !restored.isEmpty {
                var coordinates = self.workspace.coordinates ?? [:]
                var addresses = self.workspace.addresses ?? [:]
                for change in restored {
                    let path = change.photo.id.path
                    if let latitude = change.previous.latitude, let longitude = change.previous.longitude,
                       let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                        coordinates[path] = coordinate
                    } else {
                        coordinates.removeValue(forKey: path)
                    }
                    if let location = change.previous.location, !location.isEmpty {
                        addresses[path] = PhotoAddress(formatted: location,
                                                       latitude: change.previous.latitude,
                                                       longitude: change.previous.longitude)
                    } else {
                        addresses.removeValue(forKey: path)
                    }
                    self.positionVersion[change.photo.id, default: 0] += 1
                    self.syncPriority.insert(change.photo.id)
                }
                self.workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                self.workspace.addresses = addresses.isEmpty ? nil : addresses
                self.gpxUndo = remaining.isEmpty ? nil : GPXUndoBatch(changes: remaining)
                self.footprintRevision += 1
                self.previewRevision += 1
                self.analyticsDirty = true
                self.save()
                self.refreshDerivedSources()
                if self.searchActive { self.rebuild(keeping: self.selected?.id, fallback: self.index) }
                else { self.select(self.index, remember: false) }
            }
            if !failures.isEmpty {
                self.issue = "部分位置未能撤销。\n" + failures.prefix(4).joined(separator: "\n")
            }
        }
    }
}
