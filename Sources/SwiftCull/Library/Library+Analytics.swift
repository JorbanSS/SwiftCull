import AppKit
import Foundation

extension Library {
    func recordExported(_ photos: [Photo]) {
        guard !photos.isEmpty else { return }
        let before = exportedPaths.count
        for photo in photos { exportedPaths.insert(photo.id.path) }
        guard exportedPaths.count != before else { return }
        let list = exportedPaths.sorted()
        let url = exportedFile
        BackgroundTask.launch(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                      withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(list) {
                try? data.write(to: url, options: .atomic)
            }
        }
        refreshDerivedSources()
        scheduleAnalytics()
    }

    // MARK: - Analytics background task
    /// Manual refresh from the dashboard toolbar.
    func refreshAnalytics() {
        scheduleAnalytics()
    }

    static func loadAnalyticsSnapshot(from url: URL) -> AnalyticsSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(AnalyticsSnapshot.self, from: data)
    }

    func saveAnalyticsSnapshot(_ snapshot: AnalyticsSnapshot, version: Int) {
        let url = analyticsFile
        let store = analyticsStore
        BackgroundTask.launch(priority: .utility) {
            await store.save(snapshot, version: version, to: url)
        }
    }

    /// Reuse a completed snapshot across dashboard visits until its inputs change.
    func scheduleAnalytics() {
        analyticsGeneration &+= 1
        let generation = analyticsGeneration
        analyticsTask?.cancel()
        analyticsTask = nil
        analyticsProgress = nil
        analyticsTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, let self, generation == self.analyticsGeneration else { return }
            await self.runAnalytics(generation: generation)
        }
    }

    func runAnalytics(generation: Int) async {
        while importing || readingRatings || moving {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled, generation == analyticsGeneration else { return }
        }
        guard !Task.isCancelled, generation == analyticsGeneration else { return }
        analyticsDirty = false
        analyticsProgress = JobProgress(title: "分析图库", total: 5)
        let built = await AnalyticsBuilder.build(
            kept: photos(for: .allPhotos), discarded: photos(for: .trash),
            captures: captures, ratings: ratings, pending: pending,
            sizes: storage.sizes, annotations: annotations,
            addresses: workspace.addresses ?? [:],
            exportedPaths: exportedPaths,
            ledger: ledger.summary,
            binBytes: storage.bin.bytes, binCount: storage.bin.count,
            scopeTitle: "全图库",
            progress: { [weak self] done, total in
                guard let self, generation == self.analyticsGeneration else { return }
                self.analyticsProgress = JobProgress(title: "分析图库", done: done, total: total)
            })
        guard !Task.isCancelled, generation == analyticsGeneration else { return }
        analyticsSnapshot = built
        analyticsProgress = nil
        analyticsTask = nil
        saveAnalyticsSnapshot(built, version: generation)
    }

    // MARK: - Stats ledger
    func saveLedger() {
        do { try ledger.save(to: ledgerFile) }
        catch { issue = "无法保存清理记录。\n\(error.localizedDescription)" }
    }

    func recordExport(originalBytes: Int64, exportedBytes: Int64, photos: Int, destination: String = "") {
        let saved = ledger.recordExport(originalBytes: originalBytes, exportedBytes: exportedBytes,
                                        photos: photos, destination: destination)
        guard saved > 0 else { return }
        saveLedger()
        scheduleAnalytics()
    }

    func resetStatsLedger() {
        ledger.reset()
        saveLedger()
        scheduleAnalytics()
    }

    /// Switches to the merged preview view with a filter, used by heat-map day and lens drill-downs.
    func applyQuickFilter(_ filter: PhotoFilter) {
        guard !busy, !exporting else { return }
        showsFootprintMap = false
        if inBin { toggleBin() }
        mode = .preview
        searchQuery = ""
        self.filter = filter
    }
}
