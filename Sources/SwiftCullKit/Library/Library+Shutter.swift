import Foundation

extension Library {
    /// 单张照片的快门读取状态，供检查器显示。
    func shutterStatus(for photo: Photo) -> ShutterStatus {
        let id = photo.id
        if let reading = shutterReadings[id] { return .reading(reading) }
        if let message = shutterFailures[id] { return .failed(message) }
        if shutterChecked.contains(id) { return .unsupported }
        if shutterRequests.contains(id) { return .loading }
        return .idle
    }

    /// 检查器打开单张照片时按需读取，结果写入内存与元数据缓存。
    func requestShutterCount(for photo: Photo) {
        let id = photo.id
        guard shutterReadings[id] == nil, !shutterChecked.contains(id),
              !shutterRequests.contains(id), shutterFailures[id] == nil else { return }
        if let record = metadataRecords[photo.preview.path], record.shutterChecked == true {
            applyCachedShutter(record, to: photo)
            return
        }
        let request = ShutterCountStore.Request(target: photo.rawSource ?? photo.preview, preview: photo.preview)
        shutterRequests.insert(id)
        let task = Task { [weak self] in
            do {
                let outcome = try await BackgroundTask.run(priority: .utility) {
                    try ShutterCountStore.readBatch([request])
                }
                guard !Task.isCancelled, let self else { return }
                self.absorbShutter(outcome, requests: [request])
                self.shutterTasks[id] = nil
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.failShutter([request], message: error.localizedDescription)
                self.shutterTasks[id] = nil
            }
        }
        shutterTasks[id] = task
    }

    func retryShutterCount(for photo: Photo) {
        shutterFailures.removeValue(forKey: photo.id)
        requestShutterCount(for: photo)
    }

    /// 从缓存的元数据记录恢复快门状态，避免重复启动 ExifTool。
    func applyCachedShutter(_ record: MetadataRecord, to photo: Photo) {
        let id = photo.id
        if let reading = record.shutter {
            if shutterReadings[id] != reading { shutterReadings[id] = reading }
            shutterChecked.remove(id)
            shutterFailures.removeValue(forKey: id)
        } else if record.shutterChecked == true {
            shutterChecked.insert(id)
        }
    }

    /// 把后台读取结果合并到内存与元数据缓存。记录只在文件指纹仍匹配时写入。
    func absorbShutter(_ outcome: ShutterCountStore.Outcome, requests: [ShutterCountStore.Request]) {
        var changedRecords = false
        for request in requests {
            let preview = request.preview
            shutterRequests.remove(preview)
            let reading = outcome.readings[preview]
            let serial = outcome.serials[preview] ?? reading?.serial
            if let reading {
                if shutterReadings[preview] != reading { shutterReadings[preview] = reading }
                shutterChecked.remove(preview)
                shutterFailures.removeValue(forKey: preview)
            } else if outcome.fingerprints[preview] != nil {
                // 读取成功但没有可用读数：该机身不提供快门次数。
                shutterChecked.insert(preview)
                shutterFailures.removeValue(forKey: preview)
            }
            if let serial, !serial.isEmpty, let capture = captures[preview], capture.serial != serial {
                captures[preview] = capture.withSerial(serial)
            }
            guard let fingerprint = outcome.fingerprints[preview],
                  var record = metadataRecords[preview.path],
                  record.fingerprint == fingerprint else { continue }
            var changed = false
            if let serial, !serial.isEmpty, record.capture.serial != serial {
                record.capture = record.capture.withSerial(serial)
                changed = true
            }
            if record.serialChecked != true {
                record.serialChecked = true
                changed = true
            }
            if record.shutter != reading || record.shutterChecked != true {
                record.shutter = reading
                record.shutterChecked = true
                changed = true
            }
            if changed {
                metadataRecords[preview.path] = record
                changedRecords = true
            }
        }
        if changedRecords { saveMetadataCache() }
    }

    func failShutter(_ requests: [ShutterCountStore.Request], message: String) {
        for request in requests {
            shutterRequests.remove(request.preview)
            shutterFailures[request.preview] = message
        }
    }

    /// 汇总全图库的机身快门统计。按机型与序列号区分机身，每个机身只读取拍摄时间最新的照片。
    func refreshShutterBodies() {
        shutterScanGeneration &+= 1
        let generation = shutterScanGeneration
        shutterScanTask?.cancel()
        let catalog = allPhotos
        shutterScanError = nil
        guard !catalog.isEmpty else {
            shutterBodies = []
            shutterSkippedCount = 0
            saveShutterSnapshot([], skipped: 0)
            shutterScanning = false
            shutterScanTask = nil
            activity.finish(.shutter)
            return
        }
        shutterScanning = true
        activity.begin(.shutter, "读取相机快门次数")
        shutterScanTask = Task { [weak self] in
            defer {
                if let self, generation == self.shutterScanGeneration {
                    self.shutterScanning = false
                    self.shutterScanTask = nil
                    self.activity.finish(.shutter)
                }
            }
            guard let self else { return }
            // 等首次拍摄信息读取完成，避免与缓存写入竞争。
            while self.readingRatings && !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(80))
            }
            guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }

            // 按机型 + 序列号分组，每个机身选拍摄时间最新的一张。
            let captureMap = self.captures
            let groups = await BackgroundTask.perform(priority: .utility) {
                ShutterCountStore.cameraGroups(photos: catalog, captures: captureMap)
            }
            guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }

            var readings: [URL: ShutterReading] = [:]
            var requests: [ShutterCountStore.Request] = []
            for group in groups {
                let id = group.photo.id
                if let cached = self.shutterReadings[id] {
                    readings[id] = cached
                    continue
                }
                if let record = self.metadataRecords[group.photo.preview.path], record.shutterChecked == true {
                    self.applyCachedShutter(record, to: group.photo)
                    if let cached = self.shutterReadings[id] { readings[id] = cached }
                    continue
                }
                if self.shutterFailures[id] != nil {
                    self.shutterFailures.removeValue(forKey: id)
                }
                requests.append(ShutterCountStore.Request(target: group.photo.rawSource ?? group.photo.preview,
                                                          preview: group.photo.preview))
            }
            let alreadyRead = groups.count - requests.count
            self.activity.update(.shutter, done: alreadyRead, total: groups.count)
            if !requests.isEmpty {
                do {
                    for start in stride(from: 0, to: requests.count, by: 96) {
                        guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }
                        let chunk = Array(requests[start..<min(start + 96, requests.count)])
                        let outcome = try await BackgroundTask.run(priority: .utility) {
                            try ShutterCountStore.readBatch(chunk)
                        }
                        guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }
                        self.absorbShutter(outcome, requests: chunk)
                        self.activity.update(.shutter, done: alreadyRead + start + chunk.count)
                        for request in chunk {
                            if let reading = outcome.readings[request.preview] {
                                readings[request.preview] = reading
                            }
                        }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }
                    self.failShutter(requests, message: error.localizedDescription)
                    self.shutterScanError = error.localizedDescription
                }
            }
            guard !Task.isCancelled, generation == self.shutterScanGeneration else { return }

            var rawBodies: [ShutterBody] = []
            var skipped = 0
            for group in groups {
                let id = group.photo.id
                guard let reading = readings[id] else {
                    if self.shutterChecked.contains(id) || self.shutterFailures[id] != nil { skipped += 1 }
                    continue
                }
                rawBodies.append(ShutterBody(camera: group.camera, serial: reading.serial ?? group.serial,
                                             reading: reading, photoCount: group.photoCount,
                                             firstDay: group.firstDay, lastDay: group.lastDay))
            }
            let bodies = ShutterBody.merged(rawBodies)
            self.shutterBodies = bodies
            self.shutterSkippedCount = skipped
            self.saveShutterSnapshot(bodies, skipped: skipped)
        }
    }

    private func saveShutterSnapshot(_ bodies: [ShutterBody], skipped: Int) {
        let url = shutterFile
        let snapshot = ShutterSnapshot(bodies: bodies, skippedCount: skipped)
        BackgroundTask.launch(priority: .utility) {
            guard let data = try? JSONEncoder().encode(snapshot) else { return }
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                      withIntermediateDirectories: true)
            try? data.write(to: url, options: .atomic)
        }
    }

    func cancelShutterScan() {
        shutterScanGeneration &+= 1
        shutterScanTask?.cancel()
        shutterScanTask = nil
        shutterScanning = false
        activity.finish(.shutter)
    }
}
