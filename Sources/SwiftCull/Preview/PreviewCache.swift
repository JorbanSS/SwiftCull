import Foundation
import CoreGraphics

@MainActor
final class PreviewCache {
    private var nearby: [URL: Preview] = [:]
    private let small = NSCache<NSURL, Preview>()
    private var loading: [URL: Task<Preview?, Never>] = [:]
    let disk: DiskCache

    init(disk: DiskCache = DiskCache()) {
        self.disk = disk
        small.totalCostLimit = 40 * 1024 * 1024
    }

    func cached(_ url: URL, thumbnail: Bool = false) -> Preview? {
        thumbnail ? small.object(forKey: url as NSURL) : nearby[url]
    }

    func focus(_ urls: [URL]) {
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
                return await disk.load(url, kind: .previews)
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

    func moved(from old: URL, to new: URL) {
        if let thumb = small.object(forKey: old as NSURL) {
            small.removeObject(forKey: old as NSURL)
            small.setObject(thumb, forKey: new as NSURL, cost: thumb.image.map { $0.bytesPerRow * $0.height } ?? 0)
        }
        invalidatePreview(old)
    }

    /// Comparison and export may request a frame outside the navigation window.
    func preview(_ url: URL) async -> Preview? {
        if let ready = await load(url) { return ready }
        guard !Task.isCancelled else { return nil }
        return await disk.load(url, kind: .previews)
    }

    func invalidatePreview(_ url: URL) {
        nearby[url] = nil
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
        if kinds.contains(.previews) { nearby.removeAll() }
        return try await disk.usage(removing: kinds)
    }
}
