import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private func makeCompareJPEG(_ url: URL, seed: CGFloat) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: seed, green: 0.45, blue: 0.55, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(
        url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
}

@MainActor
private func makeCompareLibrary(_ root: URL, count: Int = 5) async throws -> Library {
    let photos = root.appending(path: "photos", directoryHint: .isDirectory)
    for index in 0..<count {
        try makeCompareJPEG(photos.appending(path: "p\(index).jpg"), seed: 0.2 + CGFloat(index) * 0.12)
    }
    let defaults = UserDefaults(suiteName: "SwiftCullCompare-\(UUID().uuidString)")!
    let library = Library(sessionFile: root.appending(path: "Edits.sqlite"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(
                            modelsDir: root.appending(path: "models"), defaults: defaults))
    library.open(photos, recursive: false)
    let deadline = ContinuousClock.now + .seconds(10)
    while library.importing || library.busy || library.readingRatings {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    return library
}

@Test @MainActor func comparisonSupportsUpToFourPhotosPinningAndCycling() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullCompare-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeCompareLibrary(root)
    defer { library.finish() }
    let photos = library.photos
    #expect(photos.count == 5)
    library.select(4)

    library.startComparison(photos)
    #expect(library.comparing)
    #expect(library.mode == .preview)
    #expect(library.comparison?.count == 4)
    #expect(library.comparison?.photos.count == 4)
    #expect(library.comparisonCanAdvance)

    let initial = library.comparison?.photos.map(\.id) ?? []
    #expect(initial == [photos[0].id, photos[1].id, photos[2].id, photos[3].id])
    library.requestDecision(.discard, animate: false)
    library.discardFromComparison(photos[4])
    library.rate(4)
    #expect(library.pending.isEmpty)
    #expect(library.photos == photos)
    #expect(!library.canRate)
    library.advanceComparison(by: 1)
    #expect(library.comparison?.photos.map(\.id) == [photos[1].id, photos[2].id, photos[3].id, photos[4].id])
    #expect(library.comparisonPositionText == "2 / 5")

    // Pin a fixed baseline; cycling replaces only the other panes.
    let baseline = photos[1]
    library.toggleComparisonPin(baseline)
    #expect(library.comparison?.pinned == baseline.id)
    #expect(library.comparison?.photos.first?.id == baseline.id)
    let firstCandidate = library.comparison?.photos.dropFirst().first?.id
    library.advanceComparison(by: 1)
    #expect(library.comparison?.pinned == baseline.id)
    #expect(library.comparison?.photos.first?.id == baseline.id)
    #expect(library.comparison?.photos.dropFirst().first?.id != firstCandidate)

    library.toggleComparisonKeep(baseline)
    #expect(library.comparison?.kept.contains(baseline.id) == true)
    library.toggleComparisonKeep(baseline)
    #expect(library.comparison?.kept.contains(baseline.id) == false)

    library.undoBrowseAction()
    #expect(library.comparison?.kept == [baseline.id])
    library.undoBrowseAction()
    #expect(library.comparison?.kept.isEmpty == true)
    library.undoBrowseAction()
    #expect(library.comparison?.photos.dropFirst().first?.id == firstCandidate)
    library.advanceComparison(by: -1)
    #expect(library.undoBrowseActionTitle == "撤销上一张")
    library.undoBrowseAction()
    #expect(library.comparison?.photos.dropFirst().first?.id == firstCandidate)
    #expect(library.selected == photos[4])
    library.redoBrowseAction()
    #expect(library.comparison?.photos.dropFirst().first?.id != firstCandidate)
    library.toggleComparisonKeep(baseline)
    library.moveHistory(to: 0)
    #expect(library.comparison?.kept.isEmpty == true)
    library.moveHistory(to: 2)
    #expect(library.comparison?.kept == [baseline.id])
    library.moveHistory(to: 0)

    let beforeUnpin = Set(library.comparison?.photos.map(\.id) ?? [])
    library.toggleComparisonPin(baseline)
    #expect(library.comparison?.pinned == nil)
    #expect(Set(library.comparison?.photos.map(\.id) ?? []) == beforeUnpin)

    library.exitComparison()
    #expect(!library.comparing)
}

@Test @MainActor func comparisonEntersFromBurstAndVisualSimilarity() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullCompareSources-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeCompareLibrary(root)
    defer { library.finish() }
    let photos = library.photos

    let group = BurstGroup(id: photos[0].id, members: [photos[0], photos[1], photos[2]])
    library.setBursts([group])
    library.startBurstComparison(for: photos[1])
    #expect(library.comparison?.source == .burst(group.id))
    #expect(library.comparison?.photos.map(\.id) == [photos[0].id, photos[1].id, photos[2].id])
    library.exitComparison()

    library.mergeSemanticVectors([
        photos[0].id: [1, 0, 0],
        photos[1].id: [0.99, 0.1, 0],
        photos[2].id: [0.98, 0.2, 0],
        photos[3].id: [0, 1, 0],
        photos[4].id: [0, 1, 0]
    ])
    library.findVisuallySimilar(to: photos[0])
    #expect(library.visualSearchActive)
    library.startVisualComparison()
    #expect(library.comparing)
    #expect(library.comparison?.source == .visualSimilarity)
    #expect(library.comparison?.pinned == photos[0].id)
    #expect(library.comparison?.photos.first?.id == photos[0].id)
    #expect(library.comparison?.photos.count == 3)
    let firstCandidate = library.comparison?.photos.dropFirst().first?.id
    library.advanceComparison(by: 1)
    #expect(library.comparison?.photos.first?.id == photos[0].id)
    #expect(library.comparison?.photos.dropFirst().first?.id != firstCandidate)
}

@Test @MainActor func comparisonRatesKeepsAndDeletesPhotos() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullCompareActions-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeCompareLibrary(root, count: 3)
    defer { library.finish() }
    let photos = library.photos

    library.startComparison(photos)
    #expect(library.comparison?.photos.count == 3)
    let first = photos[0]
    let second = photos[1]
    #expect(library.comparison?.photos.map(\.id) == [first.id, second.id, photos[2].id])

    library.rate(4, for: first)
    #expect(library.pending[first.id] == 4)

    library.toggleComparisonPin(first)
    let candidateBefore = library.comparison?.photos.dropFirst().first?.id
    #expect(candidateBefore == second.id)
    library.discardFromComparison(second)
    #expect(library.comparison?.photos.first?.id == first.id)
    #expect(library.comparison?.photos.dropFirst().first?.id == photos[2].id)
    #expect(library.comparison?.pool.contains(where: { $0.id == second.id }) == false)
    #expect(library.comparison?.pinned == first.id)

    let deadline = ContinuousClock.now + .seconds(10)
    while library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test @MainActor func comparisonSwitchesPaneCountAndShowsPoolStrip() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullCompareCount-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeCompareLibrary(root, count: 6)
    defer { library.finish() }
    let photos = library.photos

    library.startComparison(photos, count: 2)
    #expect(library.comparison?.count == 2)
    #expect(library.comparison?.photos.count == 2)
    #expect(library.comparisonShowsStrip)
    #expect(library.comparisonCanAdvance)
    let firstWindow = library.comparison?.photos.map(\.id) ?? []
    library.advanceComparison(by: 1)
    #expect(library.comparison?.photos.map(\.id) != firstWindow)

    library.setComparisonCount(4)
    #expect(library.comparison?.count == 4)
    #expect(library.comparison?.photos.count == 4)
    #expect(library.comparisonShowsStrip)

    library.startComparison(Array(photos.prefix(4)), count: 4)
    #expect(library.comparison?.photos.count == 4)
    #expect(!library.comparisonShowsStrip)

    library.startComparison(photos, count: 2)
    let target = photos[5]
    library.focusComparison(on: target)
    #expect(library.comparison?.photos.contains { $0.id == target.id } == true)
    #expect(library.comparisonShowsStrip)
}
