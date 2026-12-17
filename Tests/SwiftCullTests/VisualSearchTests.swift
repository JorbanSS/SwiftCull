import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCull

private func createVisualTestJPEG(_ url: URL, seed: CGFloat) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: seed, green: 0.45, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(
        url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
}

@MainActor
private func waitForVisualLibrary(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while library.importing || library.busy || library.readingRatings || library.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test func visualSimilarityRanksCosineAndFiltersDistantPhotos() throws {
    let a = URL(filePath: "/tmp/visual-a.jpg")
    let b = URL(filePath: "/tmp/visual-b.jpg")
    let c = URL(filePath: "/tmp/visual-c.jpg")
    let d = URL(filePath: "/tmp/visual-d.jpg")
    let reference: [Float] = [1, 0, 0]
    let vectors: [(url: URL, vector: [Float])] = [
        (a, [0.98, 0.15, 0]),
        (b, [0.8, 0.6, 0]),
        (c, [0, 1, 0]),
        (d, [0.99, 0.05, 0]) // also close, but listed after a
    ]
    let ranked = VisualSimilarity.rank(reference: reference, vectors: vectors, excluding: d)
    #expect(ranked.map(\.url) == [a, b])
    #expect(ranked[0].score > ranked[1].score)
    #expect(ranked.allSatisfy { $0.score >= VisualSimilarity.absoluteFloor })

    // Mismatched or invalid vectors are ignored, and a weak top match yields no results.
    let ignored = VisualSimilarity.rank(reference: reference, vectors: [
        (a, [1, 0]),
        (b, [.nan, 0, 0]),
        (c, [0.5, 0.866, 0])
    ])
    #expect(ignored.isEmpty)

    #expect(VisualSimilarity.cutoff(top: 0.4) == nil)
    let cutoff = try #require(VisualSimilarity.cutoff(top: 0.9))
    #expect(abs(cutoff - max(VisualSimilarity.absoluteFloor,
                             0.9 * VisualSimilarity.relativeCutoff)) < 0.0001)

    // An explicit threshold keeps every candidate at or above it without the relative cutoff.
    let thresholded = VisualSimilarity.rank(reference: reference, vectors: vectors,
                                            floor: 0.85, relativeCutoff: 0)
    #expect(thresholded.map(\.url) == [d, a])
}

@Test func visualThresholdUsesLogarithmicSliderMapping() {
    let minimum = VisualSimilarity.minimumThreshold
    #expect(abs(VisualSimilarity.threshold(atPosition: 0) - minimum) < 0.0001)
    #expect(abs(VisualSimilarity.threshold(atPosition: 1) - 1) < 0.0001)
    #expect(abs(Double(VisualSimilarity.threshold(atPosition: 0.5)) - sqrt(Double(minimum))) < 0.001)
    for position in [0.0, 0.2, 0.5, 0.8, 1.0] {
        let threshold = VisualSimilarity.threshold(atPosition: position)
        #expect(abs(VisualSimilarity.position(forThreshold: threshold) - position) < 0.001)
    }
    #expect(VisualSimilarity.position(forThreshold: 0.01) == 0)
    #expect(VisualSimilarity.position(forThreshold: 2) == 1)
}

@Test @MainActor func libraryFindsVisuallySimilarPhotosAcrossFolders() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullVisual-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let folderA = root.appending(path: "早春", directoryHint: .isDirectory)
    let folderB = root.appending(path: "深秋", directoryHint: .isDirectory)
    let a = folderA.appending(path: "a.jpg")
    let b = folderB.appending(path: "b.jpg")
    let c = folderB.appending(path: "c.jpg")
    try createVisualTestJPEG(a, seed: 0.2)
    try createVisualTestJPEG(b, seed: 0.24)
    try createVisualTestJPEG(c, seed: 0.85)

    let library = Library(sessionFile: root.appending(path: "Library.json"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(
                            modelsDir: root.appending(path: "models"),
                            defaults: UserDefaults(suiteName: "SwiftCullVisual-\(UUID())")!))
    defer { library.finish() }
    library.open([folderA, folderB], recursive: false)
    try await waitForVisualLibrary(library)
    #expect(library.photos.count == 3)

    // Limit the visible scope to folder A; visual search must still reach folder B.
    library.browse(library.folders[0])
    try await waitForVisualLibrary(library)
    #expect(library.photos.map(\.preview.lastPathComponent) == ["a.jpg"])
    #expect(library.allPhotos.count == 3)

    let photos = library.allPhotos
    let photoA = try #require(photos.first { $0.preview.lastPathComponent == "a.jpg" })
    let photoB = try #require(photos.first { $0.preview.lastPathComponent == "b.jpg" })
    let photoC = try #require(photos.first { $0.preview.lastPathComponent == "c.jpg" })
    library.mergeSemanticVectors([
        photoA.id: [1, 0, 0],
        photoB.id: [0.995, 0.1, 0],
        photoC.id: [0, 1, 0]
    ])

    library.findVisuallySimilar(to: photoA)
    #expect(library.visualSearchActive)
    #expect(!library.visualSearching)
    #expect(library.visualReference?.id == photoA.id)
    #expect(library.items.map(\.id) == [photoB.id])
    #expect(library.currentResults.map(\.id) == [photoB.id])
    #expect(library.selected?.id == photoB.id)
    #expect(library.exportPhotos.map(\.id) == [photoB.id])
    let score = try #require(library.visualScores[photoB.id])
    #expect(score > 0.99)
    // Visual search immediately opens the comparison page with the reference on the left.
    #expect(library.comparing)
    #expect(library.comparison?.source == .visualSimilarity)
    #expect(library.comparison?.pinned == photoA.id)
    #expect(library.comparison?.photos.first?.id == photoA.id)
    #expect(library.comparison?.photos.last?.id == photoB.id)

    library.setVisualThreshold(0.999)
    #expect(library.visualThreshold == 0.999)
    #expect(library.items.isEmpty)
    #expect(!library.comparing)
    library.setVisualThreshold(0.99)
    #expect(library.visualThreshold == 0.99)
    #expect(library.items.map(\.id) == [photoB.id])
    #expect(library.comparing)
    #expect(library.comparison?.photos.first?.id == photoA.id)
    library.setVisualThreshold(0.1)
    #expect(library.visualThreshold == VisualSimilarity.minimumThreshold)
    library.setVisualThreshold(0.99)

    // Leaving comparison returns to single-photo browsing, where cross-folder metadata edits still work.
    library.exitComparison()
    #expect(!library.comparing)
    library.beginSelection(all: true)
    #expect(library.labelTargets == [photoB])
    library.setFlag(.picked, for: library.flagTargets)
    library.toggleLabel(.red)
    let deadlineForWrites = ContinuousClock.now + .seconds(10)
    while library.busy {
        try #require(ContinuousClock.now < deadlineForWrites)
        try await Task.sleep(for: .milliseconds(10))
    }
    let metadata = try SidecarStore.read(at: SidecarStore.url(for: photoB))
    #expect(metadata.flag == .picked)
    #expect(metadata.colorLabel == .red)
    library.endSelection()

    library.clearSearch()
    #expect(!library.visualSearchActive)
    #expect(library.items.map(\.id) == [photoA.id])
}

@Test @MainActor func visualSearchExplainsWhenModelIsUnavailable() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullVisualMissing-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "photos", directoryHint: .isDirectory)
    let a = folder.appending(path: "a.jpg")
    try createVisualTestJPEG(a, seed: 0.3)
    let library = Library(sessionFile: root.appending(path: "Library.json"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(
                            modelsDir: root.appending(path: "models"),
                            defaults: UserDefaults(suiteName: "SwiftCullVisualMissing-\(UUID())")!))
    defer { library.finish() }
    library.open(folder, recursive: false)
    try await waitForVisualLibrary(library)
    let photo = try #require(library.selected)
    library.issue = nil
    library.findVisuallySimilar(to: photo)
    #expect(!library.visualSearchActive)
    #expect(library.issue?.contains("AI 语义搜索") == true)
    #expect(library.items.map(\.preview.lastPathComponent) == ["a.jpg"])
}
