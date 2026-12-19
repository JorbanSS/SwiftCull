import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func fixedDate(_ year: Int, _ month: Int, _ day: Int, calendar: Calendar) -> Date {
    var components = DateComponents()
    components.year = year
    components.month = month
    components.day = day
    components.hour = 12
    return calendar.date(from: components)!
}

private func testJPEG(_ url: URL, width: Int = 96, height: Int = 64, seed: CGFloat = 0.4) throws {
    let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: seed, green: 0.45, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
}

@Test func naturalLanguageChineseQueryParsing() throws {
    let calendar = utcCalendar()
    let now = fixedDate(2026, 12, 16, calendar: calendar)
    let query = try #require(SearchQuery.parse("去年秋天在厦门海边拍的日落", now: now, calendar: calendar))
    #expect(query.date?.start == "2025-09-01")
    #expect(query.date?.end == "2025-11-30")
    let tokens = query.requirements.map(\.text)
    #expect(tokens.contains("厦门"))
    #expect(tokens.contains("海边"))
    #expect(tokens.contains("日落"))
    #expect(query.requirements.first { $0.text == "海边" }?.tags["beach"] != nil)
    #expect(query.requirements.first { $0.text == "日落" }?.tags["sunset_sunrise"] != nil)
    #expect(query.summaryText.contains("2025年秋"))
}

@Test func searchQueryParsesDatesAndRatings() throws {
    let calendar = utcCalendar()
    let now = fixedDate(2026, 12, 16, calendar: calendar)

    let day = try #require(SearchQuery.parse("2026-12-15 五星 海边", now: now, calendar: calendar))
    #expect(day.date?.start == "2026-12-15" && day.date?.end == "2026-12-15")
    #expect(day.exactRating == 5)
    #expect(day.minimumRating == nil)
    #expect(day.requirements.map(\.text) == ["海边"])

    let month = try #require(SearchQuery.parse("2026年5月 四星以上", now: now, calendar: calendar))
    #expect(month.date?.start == "2026-05-01" && month.date?.end == "2026-05-31")
    #expect(month.minimumRating == 4)
    #expect(month.exactRating == nil)

    let recent = try #require(SearchQuery.parse("最近30天", now: now, calendar: calendar))
    #expect(recent.date?.start == "2026-11-17" && recent.date?.end == "2026-12-16")
    #expect(recent.requirements.isEmpty)

    let monthOnly = try #require(SearchQuery.parse("12月 猫", now: now, calendar: calendar))
    #expect(monthOnly.date?.months == [12])
    #expect(monthOnly.requirements.map(\.text) == ["猫"])
    #expect(monthOnly.requirements.first?.tags["cat"] != nil)

    let english = try #require(SearchQuery.parse("beach May 2025", now: now, calendar: calendar))
    #expect(english.date?.start == "2025-05-01" && english.date?.end == "2025-05-31")
    #expect(english.requirements.map(\.text) == ["beach"])
    #expect(english.requirements.first?.tags["beach"] != nil)

    #expect(SearchQuery.parse("   ", now: now, calendar: calendar) == nil)
}

@Test func searchMatcherScoresTagsAndMetadata() throws {
    let query = try #require(SearchQuery.parse("海边 日落"))
    var document = SearchDocument(name: "IMG_0001.jpg", metadata: "Nikon", day: "2025-10-01",
                                  stars: 4, labels: ["beach": 0.9, "sunset_sunrise": 0.7])
    let complete = SearchMatcher.evaluate(query, document: document)
    #expect(complete.isComplete && complete.matched == 2)

    document.labels["sunset_sunrise"] = 0.05
    let partial = SearchMatcher.evaluate(query, document: document)
    #expect(partial.isPartial && partial.matched == 1)

    let fromOCR = SearchDocument(ocr: "厦门大学 芙蓉湖")
    let ocrQuery = try #require(SearchQuery.parse("厦门大学"))
    #expect(SearchMatcher.evaluate(ocrQuery, document: fromOCR).isComplete)

    let dated = try #require(SearchQuery.parse("2025年10月"))
    #expect(SearchMatcher.evaluate(dated, document: document).isComplete)
    document.day = "2025-11-01"
    #expect(!SearchMatcher.evaluate(dated, document: document).constraintsOK)

    let rated = try #require(SearchQuery.parse("四星以上"))
    document.stars = 3
    #expect(!SearchMatcher.evaluate(rated, document: document).constraintsOK)
    document.stars = 4
    #expect(SearchMatcher.evaluate(rated, document: document).isComplete)
}

@Test func burstDetectorGroupsConsecutiveFrames() {
    let photos = (0..<6).map { Photo(preview: URL(filePath: "/tmp/burst-\($0).jpg")) }
    func capture(_ second: String, camera: String = "Camera") -> PhotoFilter.Capture {
        PhotoFilter.Capture(camera: camera, lens: "Lens", day: "2026-12-15",
                            taken: "2026:12:15 13:30:\(second)")
    }
    var captures: [URL: PhotoFilter.Capture] = [
        photos[0].id: capture("50"),
        photos[1].id: capture("59.0"),
        photos[2].id: capture("59.3"),
        photos[3].id: capture("59.6"),
        photos[4].id: capture("59.9", camera: "Other"),
        photos[5].id: capture("05.0")
    ]
    let groups = BurstDetector.groups(photos: photos, captures: captures)
    #expect(groups.count == 1)
    #expect(groups.first?.members.map(\.id) == [photos[1].id, photos[2].id, photos[3].id])

    let vectors: [URL: [Float]] = [
        photos[1].id: [1, 0],
        photos[2].id: [0, 1],
        photos[3].id: [1, 0]
    ]
    let split = BurstDetector.groups(photos: photos, captures: captures) { vectors[$0] }
    #expect(split.isEmpty)

    captures[photos[2].id] = capture("59.3", camera: "")
    let uncaptured = BurstDetector.groups(photos: photos, captures: captures)
    #expect(uncaptured.isEmpty)

    #expect(BurstDetector.timestamp("not a date") == nil)
    #expect(BurstDetector.timestamp("2026:12:15 13:30:59.25") != nil)
}

@Test func searchIndexStoreRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullIndex-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let file = root.appending(path: "photo.jpg")
    try Data(repeating: 7, count: 128).write(to: file)
    let store = SearchIndexStore(root: root.appending(path: "index"))
    let key = try #require(SearchIndexStore.key(for: file))

    var record = SearchIndexStore.Record()
    record.labels = ["beach": 0.9]
    record.text = "厦门大学"
    record.dimension = 4
    let floats: [Float] = [0.5, 0.5, 0.5, 0.5]
    record.feature = floats.withUnsafeBytes { Data($0) }
    try store.save(record, key: key)

    let loaded = try #require(store.load(key))
    #expect(loaded.labels == record.labels)
    #expect(loaded.text == "厦门大学")
    #expect(loaded.dimension == 4)
    #expect(loaded.vector?.count == 4)
    #expect(abs((loaded.vector?[0] ?? 0) - 0.5) < 0.0001)
    #expect(store.vector(for: file)?.count == 4)
    let refreshed: [Float] = [0.1, 0.2, 0.3, 0.4]
    #expect(store.updateFeature(refreshed, key: key))
    let updated = try #require(store.vector(for: file))
    #expect(updated.count == 4)
    #expect(abs(updated[1] - 0.2) < 0.0001)
    let usage = store.usage()
    #expect(usage.count == 1 && usage.bytes > 0)

    try Data(repeating: 8, count: 256).write(to: file)
    #expect(SearchIndexStore.key(for: file) != key)

    try store.clear()
    #expect(store.usage().count == 0)
}

@Test func visionAnnotationProducesFeaturePrint() async throws {
    let context = try #require(CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.15, green: 0.5, blue: 0.8, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
    context.setFillColor(red: 0.95, green: 0.8, blue: 0.2, alpha: 1)
    context.fillEllipse(in: CGRect(x: 60, y: 60, width: 120, height: 120))
    let image = try #require(context.makeImage())
    let record = await SearchAnnotationBuilder.build(from: image)
    #expect(record.version == SearchIndexStore.Record.currentVersion)
    #expect(record.dimension > 0)
    #expect(record.vector?.count == record.dimension)
    let vector = try #require(SearchAnnotationBuilder.featureVector(from: image))
    let finite = vector.allSatisfy(\.isFinite)
    #expect(vector.count == 768)
    #expect(finite)
}

@MainActor
private func waitUntilSettled(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while library.importing || library.busy || library.readingRatings || library.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.issue == nil, "\(library.issue ?? "")")
}

@MainActor
private func makeLibrary(root: URL) throws -> Library {
    let state = root.appending(path: ".state/Edits.sqlite")
    let cache = DiskCache(root: root.appending(path: ".cache"))
    let store = SearchIndexStore(root: root.appending(path: ".index"))
    return Library(sessionFile: state, disk: cache, indexStore: store)
}

@Test @MainActor func librarySearchAndRelevance() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullSearch-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in ["a.jpg", "b.jpg", "c.jpg"] {
        try testJPEG(root.appending(path: name))
    }
    let library = try makeLibrary(root: root)
    defer { library.finish() }
    library.open(root, recursive: false)
    try await waitUntilSettled(library)
    let photos = library.photos
    #expect(photos.map(\.name) == ["a.jpg", "b.jpg", "c.jpg"])

    library.mergeAnnotations([
        photos[0].id: SearchAnnotation(labels: ["beach": 0.9, "ocean": 0.8]),
        photos[1].id: SearchAnnotation(labels: ["beach": 0.5]),
        photos[2].id: SearchAnnotation(labels: ["cat": 0.9], text: "厦门大学")
    ])
    library.searchQuery = "海边"
    #expect(library.items.map(\.name) == ["a.jpg", "b.jpg"])
    #expect(!library.searchFallback)
    library.searchQuery = "海边 不存在的词"
    #expect(library.searchFallback)
    #expect(library.items.map(\.name) == ["a.jpg", "b.jpg"])
    library.searchQuery = "厦门大学"
    #expect(library.items.map(\.name) == ["c.jpg"])
    library.searchQuery = "客厅"
    #expect(library.items.isEmpty)
    #expect(library.selected == nil)
    #expect(!library.canExport)
    library.clearSearch()
    #expect(library.items.count == 3)
    #expect(library.selected != nil)
}

@Test @MainActor func libraryBurstCollapseAndExpansion() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullBurst-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for index in 0..<5 { try testJPEG(root.appending(path: "\(index).jpg")) }
    let library = try makeLibrary(root: root)
    defer { library.finish() }
    library.open(root, recursive: false)
    try await waitUntilSettled(library)
    let photos = library.photos
    #expect(photos.count == 5)

    library.select(2)
    let group = BurstGroup(id: photos[1].id, members: [photos[1], photos[2], photos[3]])
    library.setBursts([group])
    #expect(library.items.map(\.id) == [photos[0].id, photos[1].id, photos[4].id])
    #expect(library.selected?.id == photos[1].id)
    #expect(library.exportPhotos.count == 5)
    #expect(library.burstBadge(for: photos[1]) == 3)
    #expect(library.burstBadge(for: photos[2]) == nil)

    library.toggleBurst(group.id)
    #expect(library.items.map(\.id) == photos.map(\.id))
    #expect(library.isBurstExpanded(group.id))
    library.toggleBurst(group.id)
    #expect(library.items.count == 3)

    library.collapseBursts = false
    #expect(library.items.count == 5)
    library.collapseBursts = true
    #expect(library.items.count == 3)

    library.mode = .quick
    #expect(library.items.count == 3)
    library.mode = .preview
    #expect(library.items.count == 3)

    library.searchQuery = "jpg"
    #expect(library.items.count == 5)
    library.clearSearch()
    #expect(library.items.count == 3)
}

@Test func burstDetectorAnchorPreventsChainDrift() {
    let photos = (0..<5).map { Photo(preview: URL(filePath: "/tmp/anchor-\($0).jpg")) }
    func capture(_ second: String) -> PhotoFilter.Capture {
        PhotoFilter.Capture(camera: "Z5", lens: "50mm", day: "2026-12-15",
                            taken: "2026:12:15 13:30:\(second)", make: "Nikon", focalLength: 50)
    }
    let captures: [URL: PhotoFilter.Capture] = [
        photos[0].id: capture("00.0"),
        photos[1].id: capture("00.3"),
        photos[2].id: capture("00.6"),
        photos[3].id: capture("00.9"),
        photos[4].id: capture("01.2")
    ]
    let vectors: [URL: [Float]] = [
        photos[0].id: [0, 0],
        photos[1].id: [0.40, 0],
        photos[2].id: [0.70, 0],
        photos[3].id: [1.00, 0],
        photos[4].id: [1.35, 0]
    ]
    let groups = BurstDetector.groups(photos: photos, captures: captures) { vectors[$0] }
    // Each consecutive pair is within 0.45, but frames beyond 0.60 from the anchor start a new group.
    #expect(groups.map { $0.members.map(\.id) } == [
        [photos[0].id, photos[1].id],
        [photos[2].id, photos[3].id]
    ])
    #expect(BurstDetector.distance([0, 0], [3, 4]) == 5)
}

@Test func burstDetectorHardFiltersGearLensAndFocalLength() {
    let photos = (0..<6).map { Photo(preview: URL(filePath: "/tmp/filter-\($0).jpg")) }
    func capture(_ second: String, lens: String = "24-70", focal: Double = 50) -> PhotoFilter.Capture {
        PhotoFilter.Capture(camera: "Z5", lens: lens, day: "2026-12-15",
                            taken: "2026:12:15 13:30:\(second)", make: "Nikon", focalLength: focal)
    }
    let captures: [URL: PhotoFilter.Capture] = [
        photos[0].id: capture("00.0"),
        photos[1].id: capture("00.2"),
        photos[2].id: capture("00.4", lens: "70-200"),
        photos[3].id: capture("00.6", lens: "70-200"),
        photos[4].id: capture("00.8", lens: "70-200", focal: 53),
        photos[5].id: capture("01.0", lens: "70-200", focal: 50)
    ]
    let groups = BurstDetector.groups(photos: photos, captures: captures)
    #expect(groups.map { $0.members.map(\.id) } == [
        [photos[0].id, photos[1].id],
        [photos[2].id, photos[3].id]
    ])

    var otherMake = captures
    otherMake[photos[1].id] = PhotoFilter.Capture(camera: "Z5", lens: "24-70", day: "2026-12-15",
                                                 taken: "2026:12:15 13:30:00.2", make: "Other", focalLength: 50)
    #expect(BurstDetector.groups(photos: photos, captures: otherMake).map { $0.members.map(\.id) } == [
        [photos[2].id, photos[3].id]
    ])
    #expect(BurstDetector.groups(photos: Array(photos.prefix(2)), captures: otherMake).isEmpty)
}

@Test func burstDetectorSortsByTimeAndFallsBackToNaturalFilename() throws {
    let names = ["IMG_0010.JPG", "IMG_0001.JPG", "IMG_0002.JPG"]
    let photos = names.map { Photo(preview: URL(filePath: "/tmp/\($0)")) }
    var captures: [URL: PhotoFilter.Capture] = [:]
    for photo in photos {
        captures[photo.id] = PhotoFilter.Capture(camera: "Z5", lens: "50mm", day: "2026-12-15",
                                                 taken: "2026:12:15 13:30:05", make: "Nikon", focalLength: 50)
    }
    let groups = BurstDetector.groups(photos: photos, captures: captures)
    #expect(groups.count == 1)
    #expect(groups.first?.members.map(\.name) == ["IMG_0001.JPG", "IMG_0002.JPG", "IMG_0010.JPG"])

    let base = try #require(BurstDetector.timestamp("2026:12:15 13:30:05"))
    let fraction = try #require(BurstDetector.timestamp("2026:12:15 13:30:05.25"))
    #expect(abs(fraction - base - 0.25) < 0.0001)
    #expect(BurstDetector.parseTimestamp("2026:12:15 13:30:05")?.hasFraction == false)
    #expect(BurstDetector.parseTimestamp("2026:12:15 13:30:05.25")?.hasFraction == true)
}

@Test @MainActor func libraryCachesVisionFeaturePrintsForBursts() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullFeatures-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in ["a.jpg", "b.jpg"] { try testJPEG(root.appending(path: name)) }
    let library = try makeLibrary(root: root)
    defer { library.finish() }
    library.open(root, recursive: false)
    let deadline = ContinuousClock.now + .seconds(12)
    while library.featureVectors.count < 2, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.featureVectors.count == 2)
    for photo in library.photos {
        let vector = try #require(library.featureVectors[photo.id])
        #expect(vector.count == 768)
        #expect(vector.contains { $0 != 0 })
    }
}

@Test func burstCaptureMetadataIncludesMakeFocalAndSubsecond() throws {
    let capture = PhotoFilter.Capture(row: [
        "IFD0:Make": "NIKON CORPORATION",
        "IFD0:Model": "NIKON Z 5",
        "ExifIFD:LensModel": "NIKKOR Z 24-70mm f/4 S",
        "ExifIFD:FocalLength": "50.0 mm",
        "ExifIFD:DateTimeOriginal": "2026:12:15 13:30:59",
        "ExifIFD:SubSecTimeOriginal": "25"
    ])
    #expect(capture.make == "NIKON CORPORATION")
    #expect(capture.camera == "NIKON Z 5")
    #expect(capture.lens == "NIKKOR Z 24-70mm f/4 S")
    #expect(capture.focalLength == 50)
    #expect(capture.taken == "2026:12:15 13:30:59.25")
    let timestamp = try #require(BurstDetector.timestamp(capture))
    #expect(abs(timestamp - (BurstDetector.timestamp("2026:12:15 13:30:59") ?? 0) - 0.25) < 0.0001)
}

@Test func burstDetectorLimitsAnchorWindowSpan() {
    let offsets = stride(from: 0.0, through: 15.4, by: 1.4).map { $0 }
    let photos = offsets.indices.map { Photo(preview: URL(filePath: "/tmp/span-\($0).jpg")) }
    var captures: [URL: PhotoFilter.Capture] = [:]
    let vectors = Dictionary(uniqueKeysWithValues: photos.map { ($0.id, [Float](repeating: 1, count: 8)) })
    for (index, photo) in photos.enumerated() {
        let seconds = String(format: "13:30:%04.1f", offsets[index])
        captures[photo.id] = PhotoFilter.Capture(camera: "Z5", lens: "50mm", day: "2026-12-15",
                                                 taken: "2026:12:15 \(seconds)", make: "Nikon", focalLength: 50)
    }
    let groups = BurstDetector.groups(photos: photos, captures: captures) { vectors[$0] }
    #expect(groups.count == 1)
    #expect(groups.first?.members.count == 11)
    #expect(groups.first?.members.last?.id == photos[10].id)
}

@Test @MainActor func libraryRecomputesBurstFeatures() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCullRecompute-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try testJPEG(root.appending(path: "a.jpg"))
    try testJPEG(root.appending(path: "b.jpg"))
    let state = root.appending(path: ".state/Edits.sqlite")
    let store = SearchIndexStore(root: root.appending(path: ".index"))
    let library = Library(sessionFile: state, disk: DiskCache(root: root.appending(path: ".cache")), indexStore: store)
    defer { library.finish() }
    library.open(root, recursive: false)
    try await waitUntilSettled(library)
    let deadline = ContinuousClock.now + .seconds(12)
    while !library.canRecomputeBursts, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.canRecomputeBursts)
    let photo = try #require(library.photos.first)
    let key = try #require(SearchIndexStore.key(for: photo.id))
    var record = try #require(store.load(key))
    record.feature = Data(count: 768 * MemoryLayout<Float>.stride)
    record.dimension = 768
    try store.save(record, key: key)

    library.recomputeBursts()
    #expect(library.burstProgress != nil)
    let finish = ContinuousClock.now + .seconds(12)
    while library.burstProgress != nil, ContinuousClock.now < finish {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.burstProgress == nil)
    let refreshed = try #require(store.vector(for: photo.id))
    #expect(refreshed.count == 768)
    #expect(refreshed.contains { $0 != 0 })
    #expect(library.featureVectors[photo.id]?.count == 768)
}
