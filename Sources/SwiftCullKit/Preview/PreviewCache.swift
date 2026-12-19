import Foundation
import CoreGraphics

@MainActor
final class PreviewCache {
    private var nearby: [URL: Preview] = [:]
    private let small = NSCache<NSURL, Preview>()
    private let frames = NSCache<NSURL, Preview>()
    private var loading: [URL: Task<Preview?, Never>] = [:]
    private var prefetching: Set<URL> = []
    private var generation = 0
    let disk: DiskCache
    let quality: PhotoQualityAnalyzer
    var onQualityResult: ((Photo, PhotoTransform, Set<QualityCheck>, Set<QualityCheck>) -> Void)?

    init(disk: DiskCache = DiskCache()) {
        self.disk = disk
        quality = PhotoQualityAnalyzer(root: PhotoQualityAnalyzer.cacheRoot(disk.root))
        small.totalCostLimit = 40 * 1024 * 1024
        frames.totalCostLimit = 192 * 1024 * 1024
    }

    private func cost(_ preview: Preview) -> Int {
        preview.image.map { $0.bytesPerRow * $0.height } ?? 0
    }

    private func storeFrame(_ preview: Preview, for url: URL) {
        frames.setObject(preview, forKey: url as NSURL, cost: cost(preview))
    }

    func cached(_ url: URL, thumbnail: Bool = false) -> Preview? {
        if thumbnail { return small.object(forKey: url as NSURL) }
        return nearby[url] ?? frames.object(forKey: url as NSURL)
    }

    var cardPixelLimit: Int?

    func focus(_ urls: [URL], prepareCards: Bool = false) {
        let wanted = Set(urls)
        nearby = nearby.filter { wanted.contains($0.key) }
        for (url, task) in loading where !wanted.contains(url) {
            task.cancel()
            loading.removeValue(forKey: url)
        }
        for (offset, url) in urls.enumerated() where loading[url] == nil && cached(url) == nil {
            let task = Task(priority: offset == 0 ? .userInitiated : .utility) { [disk] () -> Preview? in
                if offset > 0 { try? await Task.sleep(for: .milliseconds(12 * offset)) }
                guard !Task.isCancelled else { return nil }
                guard let preview = await disk.load(url, kind: .previews), !Task.isCancelled else { return nil }
                guard prepareCards else { return preview }
                let limit = self.cardPixelLimit
                return await BackgroundTask.perform(priority: Task.currentPriority) { preview.preparingCard(pixelLimit: limit) }
            }
            loading[url] = task
            Task {
                let value = await task.value
                guard !task.isCancelled else { return }
                nearby[url] = value
                loading[url] = nil
            }
        }
    }

    func load(_ url: URL) async -> Preview? {
        if let ready = cached(url) { return ready }
        return await loading[url]?.value
    }

    /// Comparison and export may request a frame outside the navigation window.
    func preview(_ url: URL) async -> Preview? {
        if let ready = await load(url) { return ready }
        guard !Task.isCancelled else { return nil }
        let snapshot = generation
        let result = await disk.load(url, kind: .previews)
        guard !Task.isCancelled else { return result }
        if let result, snapshot == generation { storeFrame(result, for: url) }
        return result
    }

    /// Keeps nearby comparison candidates warm so toggling two/four panes does not reload disk frames.
    func prefetch(_ urls: [URL]) {
        for url in urls where cached(url) == nil && !prefetching.contains(url) {
            prefetching.insert(url)
            let snapshot = generation
            Task(priority: .utility) { [weak self] in
                guard let self else { return }
                let result = await self.disk.load(url, kind: .previews)
                self.prefetching.remove(url)
                guard snapshot == self.generation else { return }
                if let result { self.storeFrame(result, for: url) }
            }
        }
    }

    func invalidatePreview(_ url: URL) {
        nearby[url] = nil
        frames.removeObject(forKey: url as NSURL)
        loading[url]?.cancel()
        loading[url] = nil
    }

    func thumbnail(_ url: URL) async -> CGImage? {
        if let ready = cached(url, thumbnail: true) { return ready.image }
        guard let value = await disk.load(url, kind: .thumbnails), !Task.isCancelled else { return nil }
        let cost = value.image.map { $0.bytesPerRow * $0.height } ?? 0
        small.setObject(value, forKey: url as NSURL, cost: cost)
        return value.image
    }

    func clear(_ kinds: Set<DiskCache.Kind>) async throws -> [DiskCache.Kind: Int64] {
        if kinds.contains(.thumbnails) { small.removeAllObjects() }
        if kinds.contains(.previews) {
            generation &+= 1
            nearby.removeAll()
            frames.removeAllObjects()
            prefetching.removeAll()
        }
        return try await disk.usage(removing: kinds)
    }
}
