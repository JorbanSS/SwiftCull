import AppKit
import Foundation

extension Library {
    private typealias FilterOptions = (cameras: Set<String>, lenses: Set<String>, days: Set<String>)

    private nonisolated static func filterOptions(_ photos: [Photo], metadata: [URL: PhotoFilter.Capture]) -> FilterOptions {
        var cameras = Set<String>(), lenses = Set<String>(), days = Set<String>()
        for (index, photo) in photos.enumerated() {
            if index.isMultiple(of: 128), Task.isCancelled { break }
            guard let capture = metadata[photo.id] else { continue }
            cameras.insert(capture.camera)
            lenses.insert(capture.lens)
            days.insert(capture.day)
        }
        return (cameras, lenses, days)
    }

    func refreshOptions() {
        optionsRefresh.cancel()
        applyOptions(Self.filterOptions(source, metadata: captures))
    }

    func deferOptionsRefresh() {
        optionsRefresh.schedule(after: .milliseconds(250)) { [weak self] in
            guard let self else { return }
            let photos = source, metadata = captures
            let values = await BackgroundTask.perform { Self.filterOptions(photos, metadata: metadata) }
            guard !Task.isCancelled else { return }
            applyOptions(values)
        }
    }

    private func applyOptions(_ values: FilterOptions) {
        var (newCameras, newLenses, newDays) = values
        if let camera = filter.camera { newCameras.insert(camera) }
        if let lens = filter.lens { newLenses.insert(lens) }
        newDays.formUnion(filter.dates)
        if cameras != newCameras { cameras = newCameras }
        if lenses != newLenses { lenses = newLenses }
        if days != newDays { days = newDays }
    }

    func loadRatings(_ all: [Photo]) {
        guard !all.isEmpty else {
            refreshOptions()
            readingRatings = false
            metadataProgress = nil
            return
        }
        readingRatings = true
        let store = metadataStore
        let catalogStore = editStore
        let positionVersions = positionVersion
        // Capture versions before the first suspension, including cache reads and earlier chunks.
        let labelVersions = labelVersion
        let flagVersions = flagVersion
        readTask = Task {
            var addressesChanged = false
            var coordinates = workspace.coordinates ?? [:]
            var coordinatesChanged = false
            defer {
                if !Task.isCancelled {
                    deferOptionsRefresh()
                    readingRatings = false
                    metadataProgress = nil
                    finishImportReads()
                    for (id, revision) in positionVersion where positionVersions[id] != revision {
                        coordinates[id.path] = workspace.coordinates?[id.path]
                    }
                    if coordinatesChanged {
                        workspace.coordinates = coordinates.isEmpty ? nil : coordinates
                    }
                    if addressesChanged || coordinatesChanged { save() }
                    footprintRevision += 1
                    refreshDerivedSources()
                    if !pendingPhotoLibraryRatings.isEmpty {
                        let pending = pendingPhotoLibraryRatings
                        pendingPhotoLibraryRatings = []
                        loadRatings(pending)
                    }
                }
            }
            if !metadataLoaded {
                let loaded = await BackgroundTask.perform(priority: .utility) { store.load() }
                guard !Task.isCancelled else { return }
                if !metadataLoaded {
                    metadataRecords = MetadataRecords(loaded)
                    metadataLoaded = true
                }
            }
            let edits: [EditStore.Key: CatalogEdit]
            do { edits = try await BackgroundTask.run(priority: .utility) { try catalogStore.load() } }
            catch { issue = error.localizedDescription; return }
            let fingerprints = await FileFingerprint.readBatch(all)
            guard !Task.isCancelled else { return }

            var cachedGroups: [URL: [Photo]] = [:]
            var misses: [Photo] = []
            var missFingerprints: [String: FileFingerprint] = [:]
            for (offset, original) in all.enumerated() {
                if offset.isMultiple(of: 256) {
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                }
                guard let photo = currentImportPhoto(original) else { continue }
                let key = photo.preview.path
                let fingerprint = fingerprints[original.id]
                let edit = edits.isEmpty ? nil : fingerprint.flatMap { edits[EditStore.Key(original, inode: $0.inode)] }
                if let edit, !edit.pending.isEmpty { syncPriority.insert(photo.id) }
                if photo.isPhotoLibraryAsset {
                    guard let fingerprint else { continue }
                    let baseCapture = photoLibraryCaptures[photo.id] ?? PhotoFilter.Capture(camera: "", lens: "", day: "")
                    let values = edit?.applying() ?? SidecarMetadata()
                    let capture = PhotoDateTime.capture(baseCapture, dateTime: values.dateTime)
                    if let dateTime = values.dateTime, !dateTime.isEmpty {
                        dateTimeOverrides[photo.id] = dateTime
                    } else {
                        dateTimeOverrides.removeValue(forKey: photo.id)
                    }
                    let rating = min(5, max(0, values.rating ?? 0))
                    if pending[photo.id] == nil, !written.contains(photo.id) { ratings[photo.id] = rating }
                    if labelVersion[photo.id] == labelVersions[photo.id], pendingLabels[photo.id] == nil {
                        labels[photo.id] = values.colorLabel
                    }
                    if flagVersion[photo.id] == flagVersions[photo.id], pendingFlags[photo.id] == nil {
                        flags[photo.id] = values.flag == .unflagged ? nil : values.flag
                    }
                    captures[photo.id] = capture
                    let assetCoordinate = photoLibraryCoordinates[photo.id]
                    let latitude = values.latitude ?? assetCoordinate?.latitude
                    let longitude = values.longitude ?? assetCoordinate?.longitude
                    if let latitude, let longitude,
                       let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                        if coordinates[photo.id.path] != coordinate {
                            coordinates[photo.id.path] = coordinate
                            coordinatesChanged = true
                        }
                    } else if coordinates.removeValue(forKey: photo.id.path) != nil {
                        coordinatesChanged = true
                    }
                    if let edit, edit.values["location"] != nil || edit.values["gps"] != nil,
                       positionVersions[photo.id] == positionVersion[photo.id] {
                        let old = workspace.addresses?[key]
                        let text = edit.values["location"] ?? old?.formatted ?? ""
                        let address = text.isEmpty ? nil : PhotoAddress(
                            name: old?.formatted == text ? old?.name ?? "" : "",
                            formatted: text, latitude: latitude, longitude: longitude)
                        if old != address {
                            if workspace.addresses == nil { workspace.addresses = [:] }
                            workspace.addresses?[key] = address
                            addressesChanged = true
                        }
                    }
                    let record = MetadataRecord(fingerprint: fingerprint, rating: rating, capture: baseCapture,
                        label: labels[photo.id], flag: flags[photo.id],
                        latitude: latitude, longitude: longitude, coordinatesChecked: true)
                    if let old = metadataRecords[key], old.fingerprint == fingerprint,
                       old.rating == (ratings[photo.id] ?? rating), old.capture.day == baseCapture.day,
                       old.capture.taken == baseCapture.taken, old.label == record.label,
                       old.flag == record.flag, old.latitude == latitude, old.longitude == longitude,
                       old.coordinatesChecked == true {
                        // Cached record already matches the current Photos asset and edits.
                    } else {
                        metadataRecords[key] = record
                        saveMetadataCache()
                    }
                    continue
                }
                if let fingerprint,
                   let record = metadataRecords[key],
                   record.fingerprint == fingerprint,
                   record.coordinatesChecked == true {
                    var record = record
                    if let edit {
                        let values = edit.applying()
                        if let rating = values.rating { record.rating = rating }
                        if edit.values["label"] != nil { record.label = values.colorLabel }
                        if edit.values["pick"] != nil { record.flag = values.flag }
                        if edit.values["gps"] != nil {
                            record.latitude = values.latitude
                            record.longitude = values.longitude
                        }
                        if edit.values["location"] != nil || edit.values["gps"] != nil,
                           positionVersions[photo.id] == positionVersion[photo.id] {
                            let old = workspace.addresses?[key]
                            let text = edit.values["location"] ?? old?.formatted ?? ""
                            let address = text.isEmpty ? nil : PhotoAddress(name: old?.formatted == text ? old?.name ?? "" : "",
                                formatted: text, latitude: record.latitude, longitude: record.longitude)
                            if old != address {
                                if workspace.addresses == nil { workspace.addresses = [:] }
                                workspace.addresses?[key] = address
                                addressesChanged = true
                            }
                        }
                        if let dateTime = values.dateTime, !dateTime.isEmpty {
                            record.capture = PhotoDateTime.capture(record.capture, dateTime: dateTime)
                            dateTimeOverrides[photo.id] = dateTime
                        } else {
                            dateTimeOverrides.removeValue(forKey: photo.id)
                        }
                    } else {
                        dateTimeOverrides.removeValue(forKey: photo.id)
                    }
                    apply(record, to: photo, labelVersionAtStart: labelVersions[photo.id],
                          flagVersionAtStart: flagVersions[photo.id])
                    applyCachedShutter(record, to: photo)
                    if let latitude = record.latitude, let longitude = record.longitude,
                       let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                        if coordinates[photo.id.path] != coordinate {
                            coordinates[photo.id.path] = coordinate
                            coordinatesChanged = true
                        }
                    } else if coordinates.removeValue(forKey: photo.id.path) != nil {
                        coordinatesChanged = true
                    }
                    if !needsBurstAnalysis, let group = record.burstID {
                        cachedGroups[group, default: []].append(photo)
                    }
                } else {
                    misses.append(photo)
                    if let fingerprint { missFingerprints[key] = fingerprint }
                }
            }
            if !cachedGroups.isEmpty {
                var active: [BurstGroup] = []
                for (id, group) in cachedGroups {
                    let members = group.filter { storage.kept[$0.id] != nil && !removingIDs.contains($0.id) }
                    active.append(BurstGroup(id: id, members: members))
                    for moved in group where storage.kept[moved.id] == nil {
                        removedGroups[moved.id] = BurstGroup(id: id, members: group)
                    }
                }
                setBursts(active, persist: false)
            }
            indexContentsChanged()
            guard !misses.isEmpty else { return }

            metadataProgress = JobProgress(title: "读取拍摄信息", total: misses.count)
            var done = 0
            for start in stride(from: 0, to: misses.count, by: 96) {
                guard !Task.isCancelled else { return }
                let chunk = misses[start..<min(start + 96, misses.count)].compactMap { currentImportPhoto($0) }
                guard !chunk.isEmpty else { continue }
                let batchURLs = chunk.map(\.preview)
                do {
                    let batch = try await BackgroundTask.run(priority: .utility) { try RatingStore.readBatch(batchURLs) }
                    guard !Task.isCancelled else { return }
                    done += chunk.count
                    metadataProgress = JobProgress(title: "读取拍摄信息", done: done, total: misses.count)
                    var wroteRecords = false
                    for photo in chunk {
                        let source = photo.id
                        let current = currentImportPhoto(photo) ?? photo
                        let url = current.id
                        let inode = missFingerprints[url.path]?.inode ?? missFingerprints[photo.preview.path]?.inode
                        let edit = inode.flatMap { edits[EditStore.Key(photo, inode: $0)] } ?? CatalogEdit()
                        let address = batch.addresses[source]
                        let meta = edit.applying(to: SidecarMetadata(location: address?.location,
                            latitude: address?.latitude, longitude: address?.longitude))
                        if let baseCapture = batch.captures[source] {
                            captures[url] = PhotoDateTime.capture(baseCapture, dateTime: meta.dateTime)
                        }
                        if let dateTime = meta.dateTime, !dateTime.isEmpty {
                            dateTimeOverrides[url] = dateTime
                        } else {
                            dateTimeOverrides.removeValue(forKey: url)
                        }
                        if !written.contains(url) {
                            ratings[url] = min(5, max(0, meta.rating ?? 0))
                        }
                        if labelVersion[source] == labelVersions[source] {
                            labels[url] = meta.colorLabel
                        }
                        if flagVersion[source] == flagVersions[source] {
                            let flag = meta.flag == .unflagged ? nil : meta.flag
                            flags[url] = flag
                        }
                        if positionVersions[source] == positionVersion[source] {
                            if let latitude = meta.latitude, let longitude = meta.longitude,
                               let coordinate = PhotoCoordinate(latitude: latitude, longitude: longitude) {
                                if coordinates[url.path] != coordinate {
                                    coordinates[url.path] = coordinate
                                    coordinatesChanged = true
                                }
                            } else if coordinates.removeValue(forKey: url.path) != nil {
                                coordinatesChanged = true
                            }
                            if edit.values["location"] != nil {
                                let existing = workspace.addresses?[url.path]
                                var merged: PhotoAddress?
                                if let location = meta.location, !location.isEmpty {
                                    merged = PhotoAddress(name: existing?.formatted == location ? existing?.name ?? "" : "",
                                                          formatted: location, latitude: meta.latitude, longitude: meta.longitude)
                                }
                                if merged != existing {
                                    if let merged {
                                        if workspace.addresses == nil { workspace.addresses = [:] }
                                        workspace.addresses?[url.path] = merged
                                    } else {
                                        workspace.addresses?.removeValue(forKey: url.path)
                                        if workspace.addresses?.isEmpty == true { workspace.addresses = nil }
                                    }
                                    addressesChanged = true
                                }
                            }
                        }
                        guard pending[photo.id] == nil, !written.contains(photo.id),
                              pendingLabels[photo.id] == nil, pendingFlags[photo.id] == nil,
                              labelVersion[photo.id] == labelVersions[photo.id],
                              flagVersion[photo.id] == flagVersions[photo.id],
                              positionVersion[photo.id] == positionVersions[photo.id],
                              let fingerprint = missFingerprints[photo.preview.path] ?? missFingerprints[source.path],
                              let capture = batch.captures[source],
                              let rating = ratings[url] else { continue }
                        metadataRecords[url.path] = MetadataRecord(fingerprint: fingerprint, rating: rating,
                            capture: capture, label: labels[url], flag: flags[url],
                            latitude: meta.latitude, longitude: meta.longitude,
                            coordinatesChecked: true, serialChecked: true)
                        wroteRecords = true
                    }
                    if wroteRecords { saveMetadataCache() }
                    indexContentsChanged()
                } catch {
                    if !Task.isCancelled { issue = error.localizedDescription }
                    return
                }
            }
        }
    }

    func apply(_ record: MetadataRecord, to photo: Photo,
                       labelVersionAtStart: Int?, flagVersionAtStart: Int?) {
        captures[photo.id] = record.capture
        if pending[photo.id] == nil, !written.contains(photo.id) {
            ratings[photo.id] = record.rating
        }
        if labelVersion[photo.id] == labelVersionAtStart, pendingLabels[photo.id] == nil {
            labels[photo.id] = record.label
        }
        if flagVersion[photo.id] == flagVersionAtStart, pendingFlags[photo.id] == nil {
            flags[photo.id] = record.flag == .unflagged ? nil : record.flag
        }
    }

    func saveMetadataCache() {
        guard metadataLoaded, !metadataSave.isScheduled else { return }
        metadataSave.schedule(after: .milliseconds(150)) { [weak self] in
            guard let self else { return }
            metadataStore.enqueue(metadataRecords.takeChanges())
        }
    }

    func invalidateMetadataRecord(for photo: Photo) {
        guard metadataLoaded else { return }
        shutterReadings.removeValue(forKey: photo.id)
        shutterChecked.remove(photo.id)
        shutterFailures.removeValue(forKey: photo.id)
        if metadataRecords.removeValue(forKey: photo.preview.path) != nil {
            saveMetadataCache()
        }
    }
}
