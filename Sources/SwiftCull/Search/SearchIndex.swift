import CoreGraphics
import Foundation
import Vision

struct SearchAnnotation: Equatable, Sendable {
    var labels: [String: Float] = [:]
    var text: String = ""
}

/// One cached record per photo in ~/Library/Caches/SwiftCull/Search/.
struct SearchIndexStore: Sendable {
    struct Record: Codable, Sendable {
        static let currentVersion = 1

        var version = currentVersion
        var labels: [String: Float] = [:]
        var text: String = ""
        var feature: Data?
        var dimension: Int = 0
        /// Optional SigLIP 2 image embedding for AI semantic search.
        var semantic: Data?
        var semanticModel: String?

        var annotation: SearchAnnotation { SearchAnnotation(labels: labels, text: text) }

        var vector: [Float]? {
            guard let feature, feature.count >= 4, feature.count % 4 == 0 else { return nil }
            let vector = feature.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard !vector.isEmpty, vector.allSatisfy(\.isFinite) else { return nil }
            return vector
        }

        var semanticVector: [Float]? {
            guard let semantic else { return nil }
            return SemanticVectors.vector(from: semantic)
        }
    }

    static let defaultRoot = URL.cachesDirectory
        .appending(path: Workspace.appDirectory)
        .appending(path: "Search", directoryHint: .isDirectory)
    static let limit: Int64 = 512 << 20

    let root: URL

    init(root: URL = SearchIndexStore.defaultRoot) {
        self.root = root
    }

    /// Shares the thumbnail cache fingerprint so edits or replaces invalidate old annotations.
    static func key(for url: URL) -> String? {
        FileFingerprint.read(url)?.cacheKey(for: url, version: "s\(Record.currentVersion)")
    }

    private func file(for key: String) -> URL {
        root.appending(path: key + ".sindex", directoryHint: .notDirectory)
    }

    func load(_ key: String) -> Record? {
        guard let data = try? Data(contentsOf: file(for: key)),
              let record = try? PropertyListDecoder().decode(Record.self, from: data),
              record.version == Record.currentVersion else { return nil }
        return record
    }

    @discardableResult
    func save(_ record: Record, key: String) throws -> Int {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let data = try PropertyListEncoder().encode(record)
        try data.write(to: file(for: key), options: .atomic)
        return data.count
    }

    /// Replaces the cached Vision feature print while keeping labels, text and semantic data.
    @discardableResult
    func updateFeature(_ vector: [Float], key: String) -> Bool {
        guard !vector.isEmpty, vector.allSatisfy(\.isFinite), var record = load(key) else { return false }
        record.feature = vector.withUnsafeBytes { Data($0) }
        record.dimension = vector.count
        do {
            try save(record, key: key)
            return true
        } catch {
            return false
        }
    }

    @concurrent
    func storedVectors(for photos: [Photo], excluding known: [URL: [Float]], model: String,
                       dimension: Int) async -> [URL: [Float]] {
        var batch: [URL: [Float]] = [:]
        for photo in photos where known[photo.id] == nil {
            guard !Task.isCancelled else { return [:] }
            guard let key = Self.key(for: photo.id), let record = load(key),
                  record.semanticModel == model, let vector = record.semanticVector,
                  vector.count == dimension else { continue }
            batch[photo.id] = vector
        }
        return batch
    }

    func vector(for url: URL) -> [Float]? {
        guard let key = Self.key(for: url), let record = load(key) else { return nil }
        return record.vector
    }

    private func entries() -> [(url: URL, bytes: Int64, date: Date)] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: Array(keys)) else {
            return []
        }
        return urls.compactMap { url in
            let name = url.deletingPathExtension().lastPathComponent
            guard url.pathExtension == "sindex", name.count == 64, name.allSatisfy(\.isHexDigit) else { return nil }
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, values.isSymbolicLink != true else { return nil }
            return (url, Int64(values.fileSize ?? 0), values.contentModificationDate ?? .distantPast)
        }
    }

    func usage() -> (count: Int, bytes: Int64) {
        let list = entries()
        return (list.count, list.reduce(0) { $0 + $1.bytes })
    }

    func clear() throws {
        let fm = FileManager.default
        let resolved = root.standardizedFileURL
        if let values = try? resolved.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
            throw FileIssue("缓存目录是符号链接，已停止清理。")
        }
        for entry in entries() {
            try fm.removeItem(at: entry.url)
        }
    }

    func trim(limit: Int64 = SearchIndexStore.limit) {
        let list = entries()
        var total = list.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > limit else { return }
        for entry in list.sorted(by: { $0.date < $1.date }) {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.bytes
            if total < limit * 9 / 10 { break }
        }
    }
}

/// Vision requests share a process-wide capacity queue. Running them one at a time
/// avoids stalling when several libraries/tests index images concurrently.
private actor SearchAnnotationQueue {
    static let shared = SearchAnnotationQueue()

    func build(from image: CGImage) -> SearchIndexStore.Record {
        autoreleasepool { SearchAnnotationBuilder.extract(image) }
    }
}

enum SearchAnnotationBuilder {
    @concurrent
    static func build(from image: CGImage) async -> SearchIndexStore.Record {
        await SearchAnnotationQueue.shared.build(from: image)
    }

    nonisolated static func featureVector(from image: CGImage) -> [Float]? {
        autoreleasepool {
            let request = VNGenerateImageFeaturePrintRequest()
            request.revision = VNGenerateImageFeaturePrintRequestRevision2
            request.preferBackgroundProcessing = false
            do {
                try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:]).perform([request])
            } catch {
                return nil
            }
            guard let observation = request.results?.first as? VNFeaturePrintObservation,
                  observation.elementType == .float, observation.elementCount > 0 else { return nil }
            let data = observation.data
            guard data.count == observation.elementCount * MemoryLayout<Float>.stride else { return nil }
            let vector = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            guard vector.allSatisfy(\.isFinite) else { return nil }
            return vector
        }
    }

    nonisolated static func extract(_ image: CGImage) -> SearchIndexStore.Record {
        let classify = VNClassifyImageRequest()
        classify.revision = VNClassifyImageRequestRevision2
        classify.preferBackgroundProcessing = false

        let text = VNRecognizeTextRequest()
        text.revision = VNRecognizeTextRequestRevision3
        text.recognitionLevel = .accurate
        text.usesLanguageCorrection = true
        text.automaticallyDetectsLanguage = true
        text.recognitionLanguages = ["zh-Hans", "en-US"]
        text.preferBackgroundProcessing = false

        let print = VNGenerateImageFeaturePrintRequest()
        print.revision = VNGenerateImageFeaturePrintRequestRevision2
        print.preferBackgroundProcessing = false

        // Analyze each capability independently so an unavailable language pack
        // does not discard scene labels or the feature print.
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
                .perform([classify, print])
        } catch {}
        do {
            try VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
                .perform([text])
        } catch {}

        var record = SearchIndexStore.Record()
        if let observations = classify.results {
            let top = observations.filter { $0.confidence >= 0.05 }
                .sorted { $0.confidence > $1.confidence }
                .prefix(24)
            for observation in top {
                record.labels[observation.identifier] = observation.confidence
            }
        }
        if let observations = text.results {
            var lines: [String] = []
            for observation in observations {
                if let candidate = observation.topCandidates(1).first, !candidate.string.isEmpty {
                    lines.append(candidate.string)
                }
            }
            record.text = String(lines.joined(separator: "\n").prefix(4000))
        }
        if let observation = print.results?.first as? VNFeaturePrintObservation,
           observation.elementType == .float, observation.elementCount > 0 {
            record.feature = observation.data
            record.dimension = observation.elementCount
        }
        return record
    }
}
