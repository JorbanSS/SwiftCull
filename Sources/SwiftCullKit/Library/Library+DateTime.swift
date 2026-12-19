import Foundation

extension Library {
    func dateTime(for photo: Photo) -> String? {
        dateTimeOverrides[photo.id]
    }

    func displayDateTime(for photo: Photo) -> String? {
        dateTimeOverrides[photo.id].flatMap(PhotoDateTime.display)
    }

    func requestDateTime(for photos: [Photo]) {
        guard !photos.isEmpty, !inBin else { return }
        dateTimeRequest = DateTimeRequest(photos: photos)
    }

    func setDateTime(_ date: Date?, timeZone: TimeZone, for photos: [Photo]) async throws {
        let value = date.map { PhotoDateTime.isoString(from: $0, timeZone: timeZone) }
        try await setDateTime(value, for: photos)
    }

    /// Stores an ISO-8601 wall time with offset in Edits.sqlite. An empty/nil value restores original EXIF time.
    func setDateTime(_ iso: String?, for photos: [Photo]) async throws {
        guard !photos.isEmpty else { return }
        guard !inBin else { throw FileIssue("回收站中的照片不能修改日期与时间。") }
        guard !moving, !addressWriting, !dateTimeWriting, !gpsWriting, !importing, !exporting else {
            throw FileIssue("正在处理其他操作，请稍后再试。")
        }
        var normalized: String?
        if let iso {
            let trimmed = iso.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                guard let parsed = PhotoDateTime.parse(trimmed) else {
                    throw FileIssue("日期与时间格式无效。")
                }
                normalized = PhotoDateTime.isoString(from: parsed.date, timeZone: parsed.timeZone)
            }
        }
        dateTimeWriting = true
        defer { dateTimeWriting = false }
        let store = editStore
        let field = normalized ?? ""
        let failedWrites = await BackgroundTask.perform(priority: .userInitiated) {
            let fields = ["dateTime": field]
            return store.writeBatch(photos.map { ($0, fields) }).map {
                (photo: photos[$0.index], message: $0.message)
            }
        }
        let failed = Set(failedWrites.map(\.photo.id))
        var overrides = dateTimeOverrides
        var updatedCaptures = captures
        var changed = false
        for photo in photos where !failed.contains(photo.id) {
            syncPriority.insert(photo.id)
            let key = photo.preview.path
            let current = updatedCaptures[photo.id]
                ?? metadataRecords[key]?.capture
                ?? photoLibraryCaptures[photo.id]
                ?? PhotoFilter.Capture(camera: "", lens: "", day: "")
            if let normalized, let parsed = PhotoDateTime.parse(normalized) {
                overrides[photo.id] = normalized
                updatedCaptures[photo.id] = PhotoDateTime.capture(current, date: parsed.date, timeZone: parsed.timeZone)
            } else {
                overrides.removeValue(forKey: photo.id)
                let original = metadataRecords[key]?.capture ?? photoLibraryCaptures[photo.id]
                if let original {
                    updatedCaptures[photo.id] = current.withDateTime(day: original.day, taken: original.taken)
                } else {
                    updatedCaptures[photo.id] = current
                }
            }
            changed = true
        }
        if changed {
            dateTimeOverrides = overrides
            captures = updatedCaptures
            analyticsDirty = true
            footprintRevision += 1
            refreshOptions()
            refreshDerivedSources()
            if searchActive { rebuild(keeping: selected?.id, fallback: index) }
            else { select(index, remember: false) }
            scheduleBurstUpdate()
        }
        if !failedWrites.isEmpty {
            let failures = failedWrites.map { "\($0.photo.name)：\($0.message)" }
            let prefix = failures.count == photos.count ? "日期与时间未能保存到图库。" : "部分日期与时间未能保存到图库。"
            throw FileIssue(prefix + "\n" + failures.prefix(4).joined(separator: "\n"))
        }
    }
}
