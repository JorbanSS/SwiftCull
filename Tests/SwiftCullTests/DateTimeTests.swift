import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private func dateTimeFixture(_ root: URL) throws -> [URL] {
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    var files: [URL] = []
    for index in 0..<2 {
        let url = root.appending(path: "photo-\(index).jpg")
        let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifDateTimeOriginal: "2026:12:15 13:30:59"
        ]] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        files.append(url)
    }
    return files
}

@Test func photoDateTimeRoundTripsOffsetAndCapture() throws {
    var calendar = Calendar(identifier: .gregorian)
    let zone = try #require(TimeZone(identifier: "Asia/Shanghai"))
    calendar.timeZone = zone
    let date = try #require(calendar.date(from: DateComponents(year: 2026, month: 3, day: 4, hour: 5, minute: 6, second: 7)))
    let iso = PhotoDateTime.isoString(from: date, timeZone: zone)
    #expect(iso == "2026-03-04T05:06:07+08:00")
    let parsed = try #require(PhotoDateTime.parse(iso))
    #expect(parsed.date == date)
    #expect(parsed.timeZone.secondsFromGMT(for: date) == 8 * 3600)
    let capture = PhotoDateTime.capture(PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "", taken: ""),
                                        dateTime: iso)
    #expect(capture.day == "2026-03-04")
    #expect(capture.taken == "2026:03:04 05:06:07")
    #expect(PhotoDateTime.date(from: capture, timeZone: zone) == date)
}

@Test @MainActor func dateTimeOverrideAppliesToSingleAndBatchAndPersists() async throws {
    let root = URL.temporaryDirectory.appending(path: "SwiftCullDate-\(UUID())", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "photos", directoryHint: .isDirectory)
    _ = try dateTimeFixture(folder)
    let session = root.appending(path: "Edits.sqlite")
    let defaults = UserDefaults(suiteName: "SwiftCullDate-\(UUID())")!
    let library = Library(sessionFile: session,
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(modelsDir: root.appending(path: "models"), defaults: defaults))
    defer { library.finish() }
    library.open(folder, recursive: false)
    let deadline = ContinuousClock.now + .seconds(20)
    while library.importing || library.readingRatings || library.searchIndexing || library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let photos = library.photos
    #expect(photos.count == 2)
    #expect(photos.allSatisfy { library.captures[$0.id]?.day == "2026-12-15" })
    let zone = try #require(TimeZone(identifier: "Asia/Tokyo"))
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = zone
    let first = try #require(calendar.date(from: DateComponents(year: 2025, month: 7, day: 8, hour: 9, minute: 10, second: 11)))
    try await library.setDateTime(first, timeZone: zone, for: [photos[0]])
    #expect(library.dateTime(for: photos[0]) == "2025-07-08T09:10:11+09:00")
    #expect(library.captures[photos[0].id]?.day == "2025-07-08")
    #expect(library.captures[photos[0].id]?.taken == "2025:07:08 09:10:11")
    #expect(library.displayDateTime(for: photos[0])?.contains("UTC+09:00") == true)
    let second = try #require(calendar.date(from: DateComponents(year: 2024, month: 1, day: 2, hour: 3, minute: 4, second: 5)))
    try await library.setDateTime(second, timeZone: zone, for: photos)
    #expect(library.photos.allSatisfy { library.captures[$0.id]?.day == "2024-01-02"
        && library.captures[$0.id]?.taken == "2024:01:02 03:04:05" })

    let reopened = Library(sessionFile: session,
                           disk: DiskCache(root: root.appending(path: "cache")),
                           indexStore: SearchIndexStore(root: root.appending(path: "index")),
                           semantic: SemanticSearchManager(modelsDir: root.appending(path: "models"), defaults: defaults))
    defer { reopened.finish() }
    reopened.open(folder, recursive: false)
    let reopenDeadline = ContinuousClock.now + .seconds(20)
    while reopened.importing || reopened.readingRatings || reopened.searchIndexing || reopened.busy {
        try #require(ContinuousClock.now < reopenDeadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(reopened.photos.allSatisfy { reopened.captures[$0.id]?.day == "2024-01-02" })
    try await reopened.setDateTime(nil, for: [reopened.photos[0]])
    #expect(reopened.dateTime(for: reopened.photos[0]) == nil)
    #expect(reopened.captures[reopened.photos[0].id]?.day == "2026-12-15")
    #expect(reopened.captures[reopened.photos[0].id]?.taken == "2026:12:15 13:30:59")
}
