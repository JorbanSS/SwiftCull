import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private func makeSlideshowJPEG(_ url: URL, seed: CGFloat) throws {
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
private func makeSlideshowLibrary(_ root: URL, count: Int = 5) async throws -> Library {
    let photos = root.appending(path: "photos", directoryHint: .isDirectory)
    for index in 0..<count {
        try makeSlideshowJPEG(photos.appending(path: "p\(index).jpg"), seed: 0.15 + CGFloat(index) * 0.12)
    }
    let defaults = UserDefaults(suiteName: "SwiftCullSlideshow-\(UUID().uuidString)")!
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

private func syntheticPhotos(_ count: Int) -> [Photo] {
    (0..<count).map { Photo(preview: URL(filePath: "/tmp/slideshow-\($0).jpg")) }
}

@MainActor
private func waitUntil(_ deadline: Duration = .seconds(2), _ condition: () -> Bool) async throws {
    let limit = ContinuousClock.now + deadline
    while !condition() {
        try #require(ContinuousClock.now < limit)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func slideshowSessionOrdersAndNavigates() throws {
    let photos = syntheticPhotos(4)
    let session = SlideshowSession(photos: photos, startingAt: photos[1].id)
    #expect(session.order.map(\.id) == photos.map(\.id))
    #expect(session.position == 1)
    #expect(session.current?.id == photos[1].id)
    #expect(session.canGoBack)
    #expect(session.canGoForward)
    #expect(session.upcoming.map(\.id) == [photos[2].id, photos[3].id])

    session.previous()
    #expect(session.position == 0)
    #expect(!session.canGoBack)
    session.previous()
    #expect(session.position == 0)

    session.next()
    #expect(session.position == 1)
    session.next()
    session.next()
    #expect(session.position == 3)
    #expect(!session.canGoForward)
    #expect(session.upcoming.isEmpty)
    session.next()
    #expect(session.position == 3)
    #expect(!session.isFinished)

    // Advancing past the last photo ends the show without looping.
    session.play()
    #expect(session.isPlaying)
    session.advance()
    #expect(session.isFinished)
    #expect(!session.isPlaying)
    #expect(session.position == 3)

    session.replay()
    #expect(session.position == 0)
    #expect(session.isPlaying)
    #expect(!session.isFinished)
    session.stop()
    #expect(!session.isPlaying)
}

@Test @MainActor func slideshowSessionShuffleIsDeterministicAndKeepsCurrent() throws {
    let photos = syntheticPhotos(6)
    let first = SlideshowSession(photos: photos, shuffled: true, interval: 3, seed: 42)
    let second = SlideshowSession(photos: photos, shuffled: true, interval: 3, seed: 42)
    #expect(first.order.map(\.id) == second.order.map(\.id))
    #expect(first.order.count == photos.count)
    #expect(Set(first.order.map(\.id)) == Set(photos.map(\.id)))

    first.next()
    let current = try #require(first.current)
    first.setShuffled(false)
    #expect(first.current?.id == current.id)
    #expect(first.order.map(\.id) == photos.map(\.id))
    #expect(first.position == photos.firstIndex { $0.id == current.id })

    first.setShuffled(true, seed: 7)
    #expect(first.current?.id == current.id)
    #expect(first.order.count == photos.count)
    #expect(Set(first.order.map(\.id)) == Set(photos.map(\.id)))
    #expect(first.isShuffled)

    // Starting from the current photo in shuffled mode shows it first and shuffles the rest.
    let randomFromCurrent = SlideshowSession(photos: photos, shuffled: true,
                                             startingAt: photos[3].id, seed: 11)
    #expect(randomFromCurrent.position == 0)
    #expect(randomFromCurrent.current?.id == photos[3].id)
    #expect(randomFromCurrent.order.count == photos.count)
    #expect(Set(randomFromCurrent.order.map(\.id)) == Set(photos.map(\.id)))
    let repeatShuffle = SlideshowSession(photos: photos, shuffled: true,
                                         startingAt: photos[3].id, seed: 11)
    #expect(randomFromCurrent.order.map(\.id) == repeatShuffle.order.map(\.id))
}

@Test @MainActor func slideshowTimerAdvancesAndPauseStopsIt() async throws {
    let photos = syntheticPhotos(3)
    let session = SlideshowSession(photos: photos, interval: 0.04)
    session.play()
    try await waitUntil { session.position == 1 }
    #expect(session.isPlaying)

    session.setInterval(0.04)
    session.pause()
    #expect(!session.isPlaying)
    let paused = session.position
    try await Task.sleep(for: .milliseconds(120))
    #expect(session.position == paused)

    session.next()
    #expect(session.position == 2)
    session.play()
    try await waitUntil { session.isFinished }
    #expect(!session.isPlaying)
    #expect(session.position == 2)

    // Changing the interval while playing restarts the wait without double advances.
    session.replay()
    session.setInterval(0.04)
    try await waitUntil { session.position == 1 }
    session.stop()
    #expect(!session.isPlaying)
}

@Test @MainActor func slideshowPrefsNormalizeIntervals() {
    for value in SlideshowPreferences.intervals {
        #expect(SlideshowPreferences.normalizedInterval(value) == value)
    }
    #expect(SlideshowPreferences.normalizedInterval(0) == SlideshowPreferences.defaultInterval)
    #expect(SlideshowPreferences.normalizedInterval(7) == SlideshowPreferences.defaultInterval)
}

@Test @MainActor func slideshowStartsOverPickedPhotosAndLeavesLibraryUnchanged() async throws {
    let defaults = UserDefaults.standard
    let savedShuffle = defaults.object(forKey: SlideshowPreferences.shuffleKey)
    let savedInterval = defaults.object(forKey: SlideshowPreferences.intervalKey)
    defaults.set(false, forKey: SlideshowPreferences.shuffleKey)
    defaults.set(5.0, forKey: SlideshowPreferences.intervalKey)
    defer {
        if let savedShuffle { defaults.set(savedShuffle, forKey: SlideshowPreferences.shuffleKey) }
        else { defaults.removeObject(forKey: SlideshowPreferences.shuffleKey) }
        if let savedInterval { defaults.set(savedInterval, forKey: SlideshowPreferences.intervalKey) }
        else { defaults.removeObject(forKey: SlideshowPreferences.intervalKey) }
    }

    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullSlideshow-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try await makeSlideshowLibrary(root)
    defer { library.finish() }
    let photos = library.photos
    #expect(photos.count == 5)

    // No single selection restriction: without multi-selection the whole current scope is offered,
    // and the sheet can choose between from the beginning and from the current photo.
    library.select(2)
    #expect(library.canStartSlideshow)
    library.requestSlideshow()
    var request = try #require(library.slideshowPrompt)
    #expect(request.photos.map(\.id) == photos.map(\.id))
    #expect(request.allowsCurrentStart)
    #expect(request.currentID == photos[2].id)
    #expect(request.scopeTitle == "播放「photos」的全部 5 张照片")
    #expect(!library.canStartSlideshow)
    library.requestSlideshow()
    #expect(library.slideshowPrompt?.id == request.id)

    // Comparing blocks the slideshow.
    library.slideshowPrompt = nil
    library.startComparison(Array(photos.prefix(2)))
    #expect(library.comparing)
    #expect(library.slideshowUnavailableReason == "退出多图对比后再播放幻灯片。")
    #expect(!library.canStartSlideshow)
    library.exitComparison()
    #expect(library.canStartSlideshow)

    // Filter scope limits the slideshow to the current results.
    library.rate(5, for: photos[0])
    try await waitUntil { library.pending.isEmpty && !library.busy }
    library.filter = PhotoFilter(rating: 5)
    try await waitUntil { !library.matching && library.filtered.map(\.id) == [photos[0].id] }
    library.requestSlideshow()
    request = try #require(library.slideshowPrompt)
    #expect(request.photos.map(\.id) == [photos[0].id])
    #expect(request.scopeTitle == "播放当前筛选结果中的 1 张照片")
    library.slideshowPrompt = nil
    library.filter = PhotoFilter()

    // Starting from the current photo in the sheet starts there.
    library.select(2)
    let beforeIndex = library.index
    let beforeMarked = library.marked
    let beforeRatings = library.ratings
    let beforeFlags = library.flags
    let beforeExport = library.exportPhotos.map(\.id)
    library.requestSlideshow()
    request = try #require(library.slideshowPrompt)
    library.startSlideshow(from: request, fromCurrent: true, shuffled: false, interval: 5)
    var session = try #require(library.slideshow)
    #expect(library.slideshowActive)
    #expect(library.slideshowPrompt == nil)
    #expect(session.count == 5)
    #expect(session.current?.id == photos[2].id)
    #expect(!library.canStartSlideshow)
    #expect(!library.canMove)
    #expect(!library.canEditSelection)
    #expect(!library.canSelectAll)
    #expect(!library.canExport)
    session.pause()
    library.endSlideshow()
    #expect(!library.slideshowActive)
    #expect(library.slideshow == nil)
    #expect(library.index == beforeIndex)
    #expect(library.marked == beforeMarked)
    #expect(library.ratings == beforeRatings)
    #expect(library.flags == beforeFlags)
    #expect(library.exportPhotos.map(\.id) == beforeExport)

    // Multi-selection plays only the marked photos from the beginning.
    library.select(2)
    library.beginSelection()
    library.pick(0, modifiers: .command)
    library.pick(2, modifiers: .command)
    library.pick(4, modifiers: .command)
    #expect(library.selecting)
    #expect(library.marked.count == 3)
    #expect(library.slideshowSelection.map(\.id) == [photos[0], photos[2], photos[4]].map(\.id))
    library.requestSlideshow()
    request = try #require(library.slideshowPrompt)
    #expect(request.photos.map(\.id) == [photos[0], photos[2], photos[4]].map(\.id))
    #expect(!request.allowsCurrentStart)
    #expect(request.currentID == nil)
    #expect(request.scopeTitle == "从头播放所选的 3 张照片")
    library.startSlideshow(from: request, fromCurrent: true, shuffled: false, interval: 5)
    session = try #require(library.slideshow)
    #expect(session.count == 3)
    #expect(session.current?.id == photos[0].id)
    session.pause()
    library.endSlideshow()
    library.endSelection()
    #expect(!library.slideshowActive)
    #expect(library.slideshow == nil)
    #expect(library.ratings == beforeRatings)
    #expect(library.flags == beforeFlags)
}
