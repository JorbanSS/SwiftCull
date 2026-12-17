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
    private let queue = DispatchQueue(label: "SwiftCull.disk-cache", qos: .utility)
    private var generations: [Kind: Int] = [:]
    private var writes: [Kind: Int] = [:]
    private struct Request: Hashable {
        let url: URL
        let kind: Kind
        let generation: Int
    }
    private var loading: [Request: Task<Preview?, Never>] = [:]
    private var encoding = 0
    private(set) var hits: [Kind: Int] = [:]

    init(root: URL = URL.cachesDirectory.appending(path: Workspace.appDirectory)) {
        self.root = root
    }

    // Grid, comparison, indexer and import warming can request the same decode concurrently.
    func load(_ url: URL, kind: Kind) async -> Preview? {
        guard !Task.isCancelled else { return nil }
        let request = Request(url: url, kind: kind, generation: generations[kind, default: 0])
        if let task = loading[request] { return await task.value }
        let task = Task { await decode(url, kind: kind, generation: request.generation) }
        loading[request] = task
        defer { loading[request] = nil }
        return await task.value
    }

    private func decode(_ url: URL, kind: Kind, generation: Int) async -> Preview? {
        let directory = root.appending(path: kind.rawValue, directoryHint: .isDirectory)
        guard let result = await Self.read(url, directory: directory, small: kind == .thumbnails),
              !Task.isCancelled else { return nil }
        if result.hit { hits[kind, default: 0] += 1 }
        guard generation == generations[kind, default: 0], !result.hit,
              let file = result.file, result.preview.image != nil else { return result.preview }

        // Bound outstanding full-resolution encodes when paging through a large shoot.
        if kind == .previews {
            guard encoding < 5 else { return result.preview }
            encoding += 1
        }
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
            if kind == .previews { Task { @MainActor in self.encoding -= 1 } }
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
    func missing(_ photos: [Photo]) async -> [Missing] {
        let thumbnails = root.appending(path: Kind.thumbnails.rawValue, directoryHint: .isDirectory)
        let previews = root.appending(path: Kind.previews.rawValue, directoryHint: .isDirectory)
        let fm = FileManager.default
        var result: [Missing] = []
        for photo in photos {
            guard !Task.isCancelled else { return [] }
            let url = photo.id
            guard let fingerprint = FileFingerprint.read(url) else { continue }
            func absent(_ directory: URL, small: Bool) -> Bool {
                let key = Self.key(for: url, fingerprint: fingerprint, small: small)
                let file = directory.appending(path: key + ".scache", directoryHint: .notDirectory)
                return !fm.fileExists(atPath: file.path)
            }
            let thumbnail = absent(thumbnails, small: true)
            let preview = absent(previews, small: false)
            if thumbnail || preview { result.append(Missing(url: url, thumbnail: thumbnail, preview: preview)) }
        }
        return result
    }

    func warm(_ url: URL, kind: Kind) async {
        let directory = root.appending(path: kind.rawValue, directoryHint: .isDirectory)
        let generation = generations[kind, default: 0]
        let hit = await Task.detached(priority: .utility) {
            guard let key = Self.key(for: url, small: kind == .thumbnails) else { return true }
            return FileManager.default.fileExists(atPath: directory.appending(path: key + ".scache").path)
        }.value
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
    private static func read(_ url: URL, directory: URL, small: Bool) async -> Result? {
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            let file = key(for: url, small: small).map { directory.appending(path: $0 + ".scache", directoryHint: .notDirectory) }
            if let file, let bytes = try? Data(contentsOf: file), let preview = Preview(record: bytes) {
                return Result(preview: preview, file: file, hit: true)
            }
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
