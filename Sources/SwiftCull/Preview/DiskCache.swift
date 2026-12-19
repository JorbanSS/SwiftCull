import Foundation

/// Reads and decodes run concurrently. Writes, size checks and cleanup share one FIFO.
@MainActor
final class DiskCache {
    enum Kind: String, CaseIterable, Sendable {
        case thumbnails = "Thumbnails"
        case previews = "Previews"

        var limit: Int64 { self == .thumbnails ? 512 << 20 : 4 << 30 }
        var title: String { self == .thumbnails ? "缩略图" : "预览缓存" }
    }

    let root: URL
    /// Supplies thumbnails/previews for virtual Photos library assets.
    var photoProvider: (any PhotoLibraryProviding)?
    private let queue = DispatchQueue(label: "SwiftCull.disk-cache", qos: .utility)
    private var generations: [Kind: Int] = [:]
    private var writes: [Kind: Int] = [:]
    private struct Request: Hashable {
        let url: URL
        let kind: Kind
        let generation: Int
    }
    private var loading: [Request: [UUID: CheckedContinuation<Preview?, Never>]] = [:]
    private var waiting: [Kind: [Request]] = [:]
    private var active: [Kind: Int] = [:]
    private var encoding: [Kind: Int] = [:]
    private(set) var hits: [Kind: Int] = [:]

    init(root: URL = URL.cachesDirectory.appending(path: Workspace.appDirectory)) {
        self.root = root
    }

    // Grid, comparison, indexer and import warming can request the same decode concurrently.
    func load(_ url: URL, kind: Kind) async -> Preview? {
        guard !Task.isCancelled else { return nil }
        let request = Request(url: url, kind: kind, generation: generations[kind, default: 0])
        let consumer = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let first = loading[request] == nil
                loading[request, default: [:]][consumer] = continuation
                if first {
                    waiting[kind, default: []].append(request)
                    startNext(kind)
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel(request, consumer: consumer) }
        }
    }

    private func cancel(_ request: Request, consumer: UUID) {
        guard let continuation = loading[request]?.removeValue(forKey: consumer) else { return }
        continuation.resume(returning: nil)
        if loading[request]?.isEmpty == true,
           let index = waiting[request.kind]?.firstIndex(of: request) {
            waiting[request.kind]?.remove(at: index)
            loading[request] = nil
        }
    }

    // A fast scroll can retire a whole viewport before ImageIO has a free slot.
    // Keep separate capacity for navigation so thumbnails never block the current frame.
    private func startNext(_ kind: Kind) {
        let limit = kind == .thumbnails ? 4 : 2
        guard active[kind, default: 0] < limit, let request = waiting[kind]?.first else { return }
        waiting[kind]?.removeFirst()
        active[kind, default: 0] += 1
        Task {
            let preview = await decode(request.url, kind: kind, generation: request.generation)
            let consumers = loading.removeValue(forKey: request)
            active[kind, default: 0] -= 1
            startNext(kind)
            if let consumers {
                for consumer in consumers.values { consumer.resume(returning: preview) }
            }
        }
    }

    private func decode(_ url: URL, kind: Kind, generation: Int) async -> Preview? {
        let directory = root.appending(path: kind.rawValue, directoryHint: .isDirectory)
        guard let result = await Self.read(url, directory: directory, small: kind == .thumbnails,
                                          provider: photoProvider),
              !Task.isCancelled else { return nil }
        if result.hit { hits[kind, default: 0] += 1 }
        guard loading[Request(url: url, kind: kind, generation: generation)]?.isEmpty == false,
              generation == generations[kind, default: 0], !result.hit,
              let file = result.file, result.preview.image != nil else { return result.preview }

        // Bound retained decoded images even while the disk writer is busy trimming.
        guard encoding[kind, default: 0] < (kind == .previews ? 5 : 96) else { return result.preview }
        encoding[kind, default: 0] += 1
        writes[kind, default: 0] += 1
        let trim = writes[kind] == 1 || writes[kind, default: 0].isMultiple(of: kind == .previews ? 64 : 512)
        queue.async {
            autoreleasepool {
                if let data = result.preview.encoded(small: kind == .thumbnails) {
                    do {
                        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                        try data.write(to: file, options: .atomic)
                        if trim { try Self.trim(directory, limit: kind.limit) }
                    } catch {
                        // A cache miss must not prevent access to an original on a read-only or full disk.
                        NSLog("SwiftCull cache: %@", error.localizedDescription)
                    }
                }
            }
            Task { @MainActor in self.encoding[kind, default: 0] -= 1 }
        }
        return result.preview
    }

    struct Missing: Sendable {
        let url: URL
        let thumbnail: Bool
        let preview: Bool
    }

    /// One stat per original, off the main actor. A cancelled import stops its scan immediately.
    @concurrent
    func missing(_ photos: [Photo], includePreviews: Bool = true) async -> [Missing] {
        let thumbnails = root.appending(path: Kind.thumbnails.rawValue, directoryHint: .isDirectory)
        let previews = root.appending(path: Kind.previews.rawValue, directoryHint: .isDirectory)
        let fm = FileManager.default
        var result: [Missing] = []
        for photo in photos {
            guard !Task.isCancelled else { return [] }
            let url = photo.id
            // Never warm the whole Photos library: iCloud assets are fetched on demand.
            if PhotoLibraryPath.isVirtual(url) { continue }
            guard let fingerprint = FileFingerprint.read(url) else { continue }
            func absent(_ directory: URL, small: Bool) -> Bool {
                let key = Self.key(for: url, fingerprint: fingerprint, small: small)
                let file = directory.appending(path: key + ".scache", directoryHint: .notDirectory)
                return !fm.fileExists(atPath: file.path)
            }
            let thumbnail = absent(thumbnails, small: true)
            let preview = includePreviews && absent(previews, small: false)
            if thumbnail || preview { result.append(Missing(url: url, thumbnail: thumbnail, preview: preview)) }
        }
        return result
    }

    func warm(_ url: URL, kind: Kind) async {
        let directory = root.appending(path: kind.rawValue, directoryHint: .isDirectory)
        let generation = generations[kind, default: 0]
        let hit = await BackgroundTask.perform(priority: .utility) {
            guard let key = Self.key(for: url, small: kind == .thumbnails) else { return true }
            return FileManager.default.fileExists(atPath: directory.appending(path: key + ".scache").path)
        }
        guard !hit, !Task.isCancelled, generation == generations[kind, default: 0] else { return }
        _ = await load(url, kind: kind)
        // Keep no more than one speculative image waiting for the disk writer.
        await withCheckedContinuation { continuation in queue.async { continuation.resume() } }
    }

    private struct Result: Sendable {
        let preview: Preview
        let file: URL?
        let hit: Bool
    }

    @concurrent
    private static func read(_ url: URL, directory: URL, small: Bool,
                             provider: (any PhotoLibraryProviding)?) async -> Result? {
        guard !Task.isCancelled else { return nil }
        let file = key(for: url, small: small).map { directory.appending(path: $0 + ".scache", directoryHint: .notDirectory) }
        if let file, let bytes = try? Data(contentsOf: file), let preview = Preview(record: bytes) {
            return Result(preview: preview, file: file, hit: true)
        }
        if PhotoLibraryPath.isVirtual(url) {
            let preview = await provider?.preview(for: url, small: small) ?? Preview()
            guard !Task.isCancelled else { return nil }
            return Result(preview: preview, file: file, hit: false)
        }
        return autoreleasepool {
            return Result(preview: Preview(url: url, small: small), file: file, hit: false)
        }
    }

    private nonisolated static func key(for url: URL, small: Bool) -> String? {
        FileFingerprint.read(url).map { key(for: url, fingerprint: $0, small: small) }
    }

    private nonisolated static func key(for url: URL, fingerprint: FileFingerprint, small: Bool) -> String {
        fingerprint.cacheKey(for: url, version: small ? "v3" : "v2")
    }

    private nonisolated static func files(_ folder: URL) throws -> [(url: URL, bytes: Int64, date: Date)] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return [] }
        for component in [folder.deletingLastPathComponent(), folder] {
            guard try component.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw FileIssue("缓存目录是符号链接，已停止清理。")
            }
        }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)).compactMap { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "scache", name.count == 64, name.allSatisfy(\.isHexDigit) else { return nil }
            let values = try url.resourceValues(forKeys: keys)
            guard values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }

    private nonisolated static func trim(_ folder: URL, limit: Int64) throws {
        let entries = try files(folder)
        var total = entries.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > limit else { return }
        for entry in entries.sorted(by: { $0.date < $1.date }) {
            try FileManager.default.removeItem(at: entry.url)
            total -= entry.bytes
            if total < limit * 9 / 10 { break }
        }
    }

    func usage(removing kinds: Set<Kind> = []) async throws -> [Kind: Int64] {
        // Older decodes may finish later, but must not put cleared files back.
        for kind in kinds { generations[kind, default: 0] += 1 }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [root] in
                do {
                    var sizes: [Kind: Int64] = [:]
                    for kind in Kind.allCases {
                        let entries = try Self.files(root.appending(path: kind.rawValue, directoryHint: .isDirectory))
                        if kinds.contains(kind) {
                            for entry in entries { try FileManager.default.removeItem(at: entry.url) }
                            sizes[kind] = 0
                        } else {
                            sizes[kind] = entries.reduce(0) { $0 + $1.bytes }
                        }
                    }
                    continuation.resume(returning: sizes)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }

    func flush() { queue.sync {} }
}
