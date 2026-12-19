import CoreGraphics
import ImageIO
import Foundation
import Testing
@testable import SwiftCullKit

private func writeTinyTokenizer(_ folder: URL) throws {
    let vocab: [String: Int] = [
        "<pad>": 0, "<eos>": 1, "<unk>": 2,
        "▁": 3, "a": 4, "b": 5, "ab": 6, "▁ab": 9, "c": 10
    ]
    let payload: [String: Any] = [
        "model": [
            "vocab": vocab,
            "merges": [["a", "b"], ["▁", "ab"]]
        ]
    ]
    let data = try JSONSerialization.data(withJSONObject: payload)
    try data.write(to: folder.appending(path: "tokenizer.json"))
}

@Test func semanticTokenizerUsesBPEMergesAndCache() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCullTokenizer-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try writeTinyTokenizer(folder)

    let tokenizer = try SemanticTokenizer(tokenizerFolder: folder, contextLength: 4)
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "tokenizer-index.bin").path))
    #expect(tokenizer.tokenize("ab") == [6, 1, 0, 0])
    #expect(tokenizer.tokenize(" ab") == [9, 1, 0, 0])
    #expect(tokenizer.tokenize("x") == [2, 1, 0, 0])

    // A second instance should reuse the compact cache, not require tokenizer.json.
    try FileManager.default.removeItem(at: folder.appending(path: "tokenizer.json"))
    let cached = try SemanticTokenizer(tokenizerFolder: folder, contextLength: 4)
    #expect(cached.tokenize(" ab") == [9, 1, 0, 0])
}

@Test func semanticTokenizerMatchesSigLIPGoldensWhenAvailable() throws {
    let candidates = [
        ProcessInfo.processInfo.environment["SWIFTCULL_TOKENIZER_PATH"],
        SemanticModelDownloader.defaultModelsDir
            .appending(path: SemanticModelManifest.siglip2.identifier)
            .appending(path: "tokenizer").path
    ].compactMap { $0 }
    guard let folder = candidates.first(where: {
        FileManager.default.fileExists(atPath: URL(filePath: $0).appending(path: "tokenizer.json").path)
    }) else { return }

    let tokenizer = try SemanticTokenizer(tokenizerFolder: URL(filePath: folder), contextLength: 64)
    let cases: [(String, [Int32])] = [
        ("a photo of a dog running on a beach",
         [235250, 2686, 576, 476, 5929, 5327, 611, 476, 8318, 1]),
        ("A CAT", [235280, 33862, 1]),
        ("shot of the bridge at sunset, golden hour",
         [23902, 576, 573, 12261, 696, 22097, 235269, 13658, 6370, 1]),
        ("café exterior with neon sign", [81453, 17236, 675, 27247, 2035, 1]),
        ("cafe\u{0301} exterior with neon sign",
         [51344, 236703, 17236, 675, 27247, 2035, 1]),
        ("the    quick   brown\tfox",
         [1175, 141, 31080, 140, 24797, 226, 17383, 1]),
        ("don't stop believin'", [7589, 235303, 235251, 4673, 3438, 2964, 235303, 1]),
        ("搜索海港的镜头", [43944, 235878, 236832, 235370, 108705, 1])
    ]
    for (text, expected) in cases {
        let ids = tokenizer.tokenize(text)
        #expect(ids.count == 64)
        #expect(Array(ids.prefix(expected.count)) == expected, "Tokenizer mismatch for \(text)")
        #expect(ids.dropFirst(expected.count).allSatisfy { $0 == 0 })
    }
}

@Test func semanticVectorMathNormalizesAndScores() throws {
    let vector = SemanticVectors.normalize([3, 4])
    #expect(abs(vector[0] - 0.6) < 0.0001)
    #expect(abs(vector[1] - 0.8) < 0.0001)
    #expect(abs(SemanticVectors.dot([1, 0], [1, 0]) - 1) < 0.0001)
    #expect(SemanticVectors.cutoff(top: 0.05) == nil)
    let cutoff = try #require(SemanticVectors.cutoff(top: 0.3))
    #expect(abs(cutoff - 0.3 * 0.82) < 0.0001)
    #expect(SemanticVectors.vector(from: SemanticVectors.data([0.5, -0.25])) == [0.5, -0.25])
}

@Test func searchIndexStoreKeepsSemanticEmbedding() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullSemanticStore-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "photo.jpg")
    try Data(repeating: 1, count: 64).write(to: file)
    let store = SearchIndexStore(root: root.appending(path: "index"))
    let key = try #require(SearchIndexStore.key(for: file))

    var record = SearchIndexStore.Record()
    record.labels = ["cat": 0.9]
    record.semanticModel = SemanticModelManifest.siglip2.identifier
    record.semantic = SemanticVectors.data([0.25, 0.5, 0.75, 0.5])
    try store.save(record, key: key)
    let loaded = try #require(store.load(key))
    #expect(loaded.semanticModel == record.semanticModel)
    #expect(loaded.semanticVector?.count == 4)
    #expect(abs((loaded.semanticVector?[2] ?? 0) - 0.75) < 0.0001)

    // Legacy records without semantic fields still decode.
    let legacy = try PropertyListEncoder().encode(SearchIndexStore.Record())
    let decoded = try PropertyListDecoder().decode(SearchIndexStore.Record.self, from: legacy)
    #expect(decoded.semantic == nil)
    #expect(decoded.semanticVector == nil)
}

@Test func semanticModelVerificationAndManagerDefaults() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCullVerify-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let file = folder.appending(path: "payload.bin")
    let bytes = Data("swiftcull".utf8)
    try bytes.write(to: file)
    try SemanticModelDownloader.verify(file, expected: "b97c8a0c542e89bf9371f5635afca4a04d4e21d4230f2c93d428c4ae61ea9acb")
    #expect(throws: SemanticModelError.self) {
        try SemanticModelDownloader.verify(file, expected: "0000")
    }
    let downloader = SemanticModelDownloader(modelsDir: folder.appending(path: "Models"))
    #expect(downloader.installed(for: .siglip2) == nil)
    #expect(downloader.usageBytes(for: .siglip2) == 0)
}

@Test @MainActor func semanticManagerStartsWithoutInstalledModel() {
    let folder = FileManager.default.temporaryDirectory.appending(path: "SwiftCullManager-\(UUID())")
    defer { try? FileManager.default.removeItem(at: folder) }
    let defaults = UserDefaults(suiteName: "SwiftCullSemanticTest-\(UUID().uuidString)")!
    let manager = SemanticSearchManager(modelsDir: folder, defaults: defaults)
    #expect(manager.state == .notInstalled)
    #expect(!manager.enabled)
    #expect(!manager.hasInstalledFiles)
    #expect(manager.downloadSizeText.contains("MB") || manager.downloadSizeText.contains("GB"))
    manager.enable()
    manager.disable()
    manager.cancelDownload()
    #expect(manager.state == .notInstalled)
}

@Test func semanticQueryKeepsNaturalLanguageForModel() throws {
    let calendar = utcCalendarForSemanticTests()
    let now = fixedDateForSemanticTests(2026, 12, 16, calendar: calendar)
    let query = try #require(SearchQuery.parse("去年秋天在厦门海边拍的日落", now: now, calendar: calendar))
    #expect(query.semanticText.contains("厦门海边"))
    #expect(!query.semanticText.contains("去年"))
    #expect(query.semanticText.contains("日落"))
    let dated = try #require(SearchQuery.parse("五星 2026年12月", now: now, calendar: calendar))
    #expect(dated.semanticText.isEmpty)
}

private func utcCalendarForSemanticTests() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func fixedDateForSemanticTests(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = 12
    return calendar.date(from: components)!
}

@Test func semanticModelInstallsAndEmbedsWhenLocalServerProvided() async throws {
    guard let base = ProcessInfo.processInfo.environment["SWIFTCULL_MODEL_HTTP_BASE"],
          let baseURL = URL(string: base) else { return }
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullModelInstall-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let downloader = SemanticModelDownloader(modelsDir: root)
    let installed = try await downloader.install(manifest: .siglip2, baseURL: baseURL)
    #expect(downloader.installed(for: .siglip2) != nil)
    #expect(downloader.usageBytes(for: .siglip2) > 100_000_000)

    let embedder = try SemanticEmbedder(installed: installed, manifest: .siglip2)
    let first = try embedder.encode(text: "a photo of a dog running on a beach")
    let second = try embedder.encode(text: "a close-up of hands typing on a laptop")
    #expect(first.count == 768)
    #expect(second.count == 768)
    #expect(abs(sqrt(first.reduce(0) { $0 + $1 * $1 }) - 1) < 0.01)
    #expect(abs(SemanticVectors.dot(first, second)) < 0.95)

    let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.2, green: 0.55, blue: 0.9, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
    let image = try #require(context.makeImage())
    let embedding = try embedder.encode(image: image)
    #expect(embedding.count == 768)
    #expect(abs(sqrt(embedding.reduce(0) { $0 + $1 * $1 }) - 1) < 0.01)
}


@Test @MainActor func semanticLibrarySearchWhenModelInstalled() async throws {
    guard let modelRoot = ProcessInfo.processInfo.environment["SWIFTCULL_SEMANTIC_MODEL_DIR"] else { return }
    let sunflower = URL(filePath: "/Library/User Pictures/Flowers/Sunflower.heic").resolvingSymlinksInPath()
    let desert = URL(filePath: "/System/Library/Desktop Pictures/.thumbnails/The Desert.heic")
    let sunset = URL(filePath: "/System/Library/Desktop Pictures/.thumbnails/Catalina Sunset.heic")
    guard FileManager.default.fileExists(atPath: sunflower.path),
          FileManager.default.fileExists(atPath: desert.path),
          FileManager.default.fileExists(atPath: sunset.path) else { return }

    let defaults = UserDefaults(suiteName: "SwiftCullIntegration-\(UUID().uuidString)")!
    defaults.set(true, forKey: SemanticSearchManager.enabledDefaultsKey)
    let manager = SemanticSearchManager(modelsDir: URL(filePath: modelRoot), defaults: defaults)
    await manager.prepare()
    #expect(manager.isReady)

    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullSemanticLibrary-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let photos = root.appending(path: "photos", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
    let sources = [("sunflower", sunflower), ("desert", desert), ("sunset", sunset)]
    let space = CGColorSpaceCreateDeviceRGB()
    for (name, sourceURL) in sources {
        let source = try #require(CGImageSourceCreateWithURL(sourceURL as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let context = try #require(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: space,
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        let thumb = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            photos.appending(path: name + ".jpg") as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, thumb, nil)
        try #require(CGImageDestinationFinalize(destination))
    }

    let library = Library(sessionFile: root.appending(path: "Edits.sqlite"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: manager)
    defer { library.finish() }
    library.open(photos, recursive: false)
    let deadline = ContinuousClock.now + .seconds(60)
    while library.importing || library.busy || library.readingRatings || library.searchIndexing
            || library.semanticVectors.count < library.photos.count {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(40))
    }
    #expect(library.semanticVectors.count == 3)
    #expect(library.semanticVectors.values.allSatisfy { $0.count == 768 })

    func search(_ query: String) async throws -> [String] {
        library.searchQuery = query
        let wait = ContinuousClock.now + .seconds(15)
        while library.semanticQueryEncoding || !library.semanticSearchEngaged {
            try #require(ContinuousClock.now < wait)
            try await Task.sleep(for: .milliseconds(20))
        }
        return library.items.map(\.name)
    }
    let flowerResults = try await search("向日葵")
    #expect(flowerResults.first == "sunflower.jpg")
    let desertResults = try await search("沙漠")
    #expect(desertResults.first == "desert.jpg")
    let sunsetResults = try await search("海边的日落")
    #expect(sunsetResults.first == "sunset.jpg")
    let noneResults = try await search("穿红衣服在雨中撑伞的人")
    #expect(noneResults.isEmpty)

    try await library.clearSearchIndex()
    #expect(library.semanticVectors.isEmpty)
}
