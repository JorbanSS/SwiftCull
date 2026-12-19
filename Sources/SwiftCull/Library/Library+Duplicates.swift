import AppKit
import Foundation

extension Library {
    var canFindDuplicates: Bool {
        !inBin && !allPhotos.isEmpty && !busy && !importing && !exporting
    }

    /// Opens the duplicate finder and starts a scan when no result is available.
    func findDuplicateFiles() {
        guard canFindDuplicates else { return }
        showDuplicateFinder = true
        if duplicateResult == nil && !duplicateScanning && !duplicateRemoving {
            startDuplicateScan()
        }
    }

    func startDuplicateScan() {
        duplicateTask?.cancel()
        duplicateGeneration &+= 1
        let generation = duplicateGeneration
        let files = allPhotos.flatMap(\.files)
        duplicateResult = nil
        duplicateScanCancelled = false
        duplicateProgress = JobProgress(title: "检测重复照片", total: 0, detail: "正在读取文件大小")
        duplicateTask = Task { [weak self] in
            await self?.performDuplicateScan(files: files, generation: generation)
        }
    }

    private func performDuplicateScan(files: [URL], generation: Int) async {
        do {
            let result = try await BackgroundTask.run(priority: .utility) { [weak self] in
                try DuplicateScanner.scan(files: files) { done, total, detail in
                    Task { @MainActor in
                        guard let self, generation == self.duplicateGeneration,
                              self.duplicateProgress != nil else { return }
                        self.duplicateProgress = JobProgress(title: "检测重复照片",
                                                             done: done, total: total, detail: detail)
                    }
                }
            }
            guard !Task.isCancelled, generation == duplicateGeneration else { return }
            duplicateResult = result
            duplicateProgress = nil
            duplicateTask = nil
        } catch is CancellationError {
            guard generation == duplicateGeneration else { return }
            duplicateProgress = nil
            duplicateTask = nil
        } catch {
            guard generation == duplicateGeneration else { return }
            duplicateProgress = nil
            duplicateTask = nil
            issue = "检测重复照片失败。\n\(error.localizedDescription)"
        }
    }

    func cancelDuplicateScan() {
        guard duplicateTask != nil || duplicateProgress != nil else { return }
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateGeneration &+= 1
        duplicateProgress = nil
        duplicateScanCancelled = true
    }

    func resetDuplicateScan() {
        duplicateTask?.cancel()
        duplicateTask = nil
        duplicateRemovalTask?.cancel()
        duplicateRemovalTask = nil
        duplicateGeneration &+= 1
        duplicateProgress = nil
        duplicateResult = nil
        duplicateScanCancelled = false
        duplicateRemoving = false
    }

    /// Resolves duplicate file URLs back to library photos. Primary file targets
    /// remove the whole photo; RAW-only targets keep the JPEG companion.
    func removeDuplicateFiles(_ urls: [URL]) {
        guard !urls.isEmpty, !busy, !importing, !exporting, !inBin, !duplicateRemoving else { return }
        let targets = Set(urls.map(PhotoPath.canonical))
        var primary: [Photo] = []
        var rawOnly: [Photo] = []
        for photo in allPhotos where storage.kept[photo.id] != nil {
            if targets.contains(PhotoPath.canonical(photo.id)) {
                primary.append(photo)
            } else if let raw = photo.raw, targets.contains(PhotoPath.canonical(raw)) {
                rawOnly.append(photo)
            }
        }
        let primaryIDs = Set(primary.map(\.id))
        rawOnly.removeAll { primaryIDs.contains($0.id) }
        guard !primary.isEmpty || !rawOnly.isEmpty else { return }
        duplicateRemoving = true
        duplicateRemovalTask?.cancel()
        duplicateRemovalTask = Task { [weak self] in
            guard let self else { return }
            if !primary.isEmpty {
                self.discardTargets(primary)
                while self.moving || !self.removingIDs.isEmpty {
                    if Task.isCancelled { break }
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
            if !rawOnly.isEmpty, !Task.isCancelled {
                let remaining = rawOnly.filter { self.storage.kept[$0.id] != nil && $0.raw != nil }
                if !remaining.isEmpty {
                    while self.busy || self.exclusiveMove {
                        if Task.isCancelled { break }
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                    if !Task.isCancelled {
                        self.cleanupRAW(remaining)
                        try? await Task.sleep(for: .milliseconds(40))
                        while self.exclusiveMove || self.moving {
                            if Task.isCancelled { break }
                            try? await Task.sleep(for: .milliseconds(20))
                        }
                    }
                }
            }
            self.duplicateRemovalTask = nil
            self.duplicateRemoving = false
            if !Task.isCancelled, self.showDuplicateFinder {
                self.startDuplicateScan()
            }
        }
    }
}
