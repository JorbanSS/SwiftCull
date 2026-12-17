import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCull

private let utc = TimeZone(secondsFromGMT: 0)!

private func utcDate(_ year: Int, _ month: Int, _ day: Int,
                     _ hour: Int = 0, _ minute: Int = 0, _ second: Int = 0) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    return calendar.date(from: DateComponents(year: year, month: month, day: day,
                                              hour: hour, minute: minute, second: second))!
}

private func wall(_ dateString: String, offset: String? = nil, subsecond: String? = nil) -> GPXWallTime {
    GPXWallTime(dateString: dateString, subsecond: subsecond, offset: offset)!
}

@Test func gpxParsesTracksSegmentsInvalidPointsAndSortsByTime() throws {
    let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">
      <trk>
        <name>Track A</name>
        <trkseg>
          <trkpt lat="25.2" lon="119.2">
            <ele>20</ele>
            <time>2026-01-01T10:30:00Z</time>
          </trkpt>
          <trkpt lat="999" lon="119.0">
            <time>2026-01-01T10:10:00Z</time>
          </trkpt>
          <trkpt lat="25.0" lon="119.0">
            <ele>10</ele>
            <time>2026-01-01T10:00:00Z</time>
          </trkpt>
        </trkseg>
        <trkseg>
          <trkpt lat="25.1" lon="119.1">
            <time>2026-01-01T10:15:00.500Z</time>
          </trkpt>
        </trkseg>
      </trk>
    </gpx>
    """
    let tracks = try GPXParser.parse(data: Data(xml.utf8), sourceName: "track.gpx")
    #expect(tracks.count == 1)
    let track = try #require(tracks.first)
    #expect(track.name == "Track A")
    #expect(track.points.count == 3)
    #expect(track.points.map(\.time) == [
        utcDate(2026, 1, 1, 10, 0, 0),
        utcDate(2026, 1, 1, 10, 15, 0).addingTimeInterval(0.5),
        utcDate(2026, 1, 1, 10, 30, 0)
    ])
    #expect(track.points[0].elevation == 10)
    #expect(track.points[2].elevation == 20)
}

@Test func gpxParsesVersion10RoutePoints() throws {
    let xml = """
    <?xml version="1.0"?>
    <gpx version="1.0" xmlns="http://www.topografix.com/GPX/1/0">
      <rte>
        <name>Route 1</name>
        <rtept lat="25.5" lon="119.5">
          <ele>12.5</ele>
          <time>2026-02-01T08:00:00+08:00</time>
        </rtept>
        <rtept lat="25.6" lon="119.6">
          <time>2026-02-01T00:10:00Z</time>
        </rtept>
      </rte>
    </gpx>
    """
    let tracks = try GPXParser.parse(data: Data(xml.utf8), sourceName: "route.gpx")
    #expect(tracks.count == 1)
    let track = try #require(tracks.first)
    #expect(track.name == "Route 1")
    #expect(track.points.count == 2)
    #expect(track.points[0].elevation == 12.5)
    #expect(track.points[0].time == utcDate(2026, 2, 1, 0, 0, 0))
    #expect(track.points[1].time == utcDate(2026, 2, 1, 0, 10, 0))
}

@Test func gpxRejectsMalformedXMLAndEmptyOrInvalidTracks() {
    #expect(throws: GPXParserError.self) {
        _ = try GPXParser.parse(data: Data("<gpx><trk><trkpt lat='25' lon='119'></trk>".utf8))
    }
    #expect(throws: GPXParserError.noValidPoints("empty.gpx")) {
        _ = try GPXParser.parse(data: Data("<gpx version=\"1.1\"><trk><name>x</name></trk></gpx>".utf8),
                                sourceName: "empty.gpx")
    }
    #expect(throws: GPXParserError.noValidPoints("bad.gpx")) {
        let xml = "<gpx><trk><trkpt lat=\"abc\" lon=\"119\"/><trkpt lat=\"25\" lon=\"200\"/></trk></gpx>"
        _ = try GPXParser.parse(data: Data(xml.utf8), sourceName: "bad.gpx")
    }
}

@Test func gpxTimestampParsingHandlesOffsetsAndFractions() throws {
    let date = try #require(GPXDate.parse("2026-01-01T10:00:00.500+08:00"))
    #expect(date == Date(timeIntervalSince1970: 1_767_225_600 + 7_200 + 0.5))
    #expect(GPXDate.parse("not-a-date") == nil)
}

@Test func timeZoneAndClockOffsetResolution() throws {
    let withOffset = wall("2026:01:01 12:00:00", offset: "+09:00", subsecond: "250")
    let noOffset = wall("2026:01:01 12:00:00", subsecond: "250")
    let fallback = TimeZone(secondsFromGMT: 8 * 3600)!
    let base = 1_767_225_600 // 2026-01-01T00:00:00Z

    var options = GPXMatchOptions(fallbackTimeZone: fallback, clockOffsetSeconds: 90)
    let explicit = try #require(GPXTimeResolver.resolve(withOffset, options: options))
    #expect(abs(explicit.timeIntervalSince1970 - (Double(base) + 3 * 3600 + 90 + 0.25)) < 0.0001)
    #expect(withOffset.hasExplicitOffset)

    let local = try #require(GPXTimeResolver.resolve(noOffset, options: options))
    #expect(abs(local.timeIntervalSince1970 - (Double(base) + 4 * 3600 + 90 + 0.25)) < 0.0001)
    #expect(!noOffset.hasExplicitOffset)

    options.clockOffsetSeconds = -300
    let corrected = try #require(GPXTimeResolver.resolve(noOffset, options: options))
    #expect(abs(corrected.timeIntervalSince1970 - (Double(base) + 4 * 3600 - 300 + 0.25)) < 0.0001)
}

private func trackPoint(_ offset: TimeInterval, from base: Date,
                        latitude: Double, longitude: Double, elevation: Double?) -> GPXPoint {
    GPXPoint(latitude: latitude, longitude: longitude, elevation: elevation,
             time: base.addingTimeInterval(offset))
}

@Test func linearInterpolationAndGapBoundaries() throws {
    let base = utcDate(2026, 3, 1, 10, 0, 0)
    let timeline = GPXTimeline(points: [
        trackPoint(0, from: base, latitude: 0, longitude: 0, elevation: 0),
        trackPoint(600, from: base, latitude: 10, longitude: 20, elevation: 100)
    ])
    let middle = try #require(timeline.location(at: base.addingTimeInterval(300), maxGap: 900))
    #expect(abs(middle.coordinate.latitude - 5) < 0.0001)
    #expect(abs(middle.coordinate.longitude - 10) < 0.0001)
    #expect(abs((middle.elevation ?? -1) - 50) < 0.0001)

    let start = try #require(timeline.location(at: base, maxGap: 900))
    #expect(start.coordinate.latitude == 0 && start.elevation == 0)
    let end = try #require(timeline.location(at: base.addingTimeInterval(600), maxGap: 900))
    #expect(end.coordinate.latitude == 10 && end.elevation == 100)

    #expect(timeline.location(at: base.addingTimeInterval(-1), maxGap: 900) == nil)
    #expect(timeline.location(at: base.addingTimeInterval(601), maxGap: 900) == nil)
    #expect(timeline.location(at: base.addingTimeInterval(300), maxGap: 100) == nil)

    // Exactly at the configured threshold is still interpolated; one second beyond is rejected.
    let boundary = GPXTimeline(points: [
        trackPoint(0, from: base, latitude: 0, longitude: 0, elevation: nil),
        trackPoint(900, from: base, latitude: 9, longitude: 0, elevation: nil)
    ])
    let atBoundary = try #require(boundary.location(at: base.addingTimeInterval(450), maxGap: 900))
    #expect(abs(atBoundary.coordinate.latitude - 4.5) < 0.0001)
    #expect(atBoundary.elevation == nil)
    #expect(boundary.location(at: base.addingTimeInterval(450), maxGap: 899) == nil)

    let wider = GPXTimeline(points: [
        trackPoint(0, from: base, latitude: 0, longitude: 0, elevation: nil),
        trackPoint(901, from: base, latitude: 9, longitude: 0, elevation: nil)
    ])
    #expect(wider.location(at: base.addingTimeInterval(450), maxGap: 900) == nil)
    #expect(wider.location(at: base.addingTimeInterval(450), maxGap: 901) != nil)
}

@Test func planSkipsExistingAndHonorsOverwrite() {
    let base = utcDate(2026, 1, 1, 10, 0, 0)
    let timeline = GPXTimeline(points: [
        trackPoint(0, from: base, latitude: 0, longitude: 0, elevation: 10),
        trackPoint(600, from: base, latitude: 10, longitude: 20, elevation: 110)
    ])
    let existing = PhotoCoordinate(latitude: 25, longitude: 119)!
    let candidates = [
        GPXPhotoCandidate(photo: Photo(preview: URL(filePath: "/tmp/a.jpg")),
                          wallTime: wall("2026:01:01 10:05:00", offset: "Z"), existing: nil, existingLocation: nil),
        GPXPhotoCandidate(photo: Photo(preview: URL(filePath: "/tmp/b.jpg")),
                          wallTime: wall("2026:01:01 10:05:00", offset: "Z"),
                          existing: existing, existingLocation: "Old Place"),
        GPXPhotoCandidate(photo: Photo(preview: URL(filePath: "/tmp/c.jpg")),
                          wallTime: wall("2026:01:01 10:20:00", offset: "Z"), existing: nil, existingLocation: nil),
        GPXPhotoCandidate(photo: Photo(preview: URL(filePath: "/tmp/d.jpg")),
                          wallTime: wall("2026:01:01 10:20:00", offset: "Z"),
                          existing: existing, existingLocation: nil)
    ]

    var options = GPXMatchOptions(fallbackTimeZone: utc, maxGap: 900)
    let skipPlan = GPXMatcher.plan(timeline: timeline, candidates: candidates, options: options)
    #expect(skipPlan.writeCount == 1)
    #expect(skipPlan.skippedCount == 2)
    #expect(skipPlan.unmatchedCount == 1)
    let written = skipPlan.writeItems.first
    #expect(written?.photo.id.path == "/tmp/a.jpg")
    #expect(abs((written?.location?.coordinate.latitude ?? -1) - 5) < 0.0001)
    #expect(skipPlan.items[1].disposition == .skippedExisting)
    #expect(skipPlan.items[1].existingLocation == "Old Place")

    options.overwriteExisting = true
    let overwritePlan = GPXMatcher.plan(timeline: timeline, candidates: candidates, options: options)
    #expect(overwritePlan.writeCount == 2)
    #expect(overwritePlan.skippedCount == 0)
    #expect(overwritePlan.unmatchedCount == 2)
    #expect(overwritePlan.items[1].disposition == .write)
    #expect(overwritePlan.items[3].disposition == .unmatched)
}

private func temporaryJPEG() throws -> (directory: URL, url: URL) {
    let directory = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCull-GPX-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    let url = directory.appending(path: "photo.jpg", directoryHint: .notDirectory)
    let context = try #require(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    #expect(CGImageDestinationFinalize(destination))
    return (directory, url)
}

@Test func gpsSidecarWriteKeepsOriginalHashAndSupportsUndo() throws {
    let fixture = try temporaryJPEG()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let photo = Photo(preview: fixture.url)
    let originalHash = try FileHash.sha256(fixture.url)
    try RatingStore.write(4, to: photo)

    let location = GPXMatchLocation(
        coordinate: PhotoCoordinate(latitude: 25.123456, longitude: 119.654321)!, elevation: 123.4)
    let item = GPXWriteItem(photo: photo, location: location, previous: .empty)
    try GPXSidecarWriter.write(item, includeAltitude: true)

    #expect(try FileHash.sha256(fixture.url) == originalHash)
    let sidecar = SidecarStore.url(for: photo)
    #expect(FileManager.default.fileExists(atPath: sidecar.path))
    let metadata = try SidecarStore.read(at: sidecar)
    #expect(metadata.rating == 4)
    #expect(abs((metadata.latitude ?? 0) - 25.123456) < 0.00001)
    #expect(abs((metadata.longitude ?? 0) - 119.654321) < 0.00001)
    #expect(abs((metadata.altitude ?? 0) - 123.4) < 0.05)
    let packet = try String(contentsOf: sidecar, encoding: .utf8)
    #expect(packet.contains("GPSLatitude"))
    #expect(packet.contains("GPSLongitude"))

    try GPXSidecarWriter.restore(item.previous, to: photo)
    #expect(try FileHash.sha256(fixture.url) == originalHash)
    let restored = try SidecarStore.read(at: sidecar)
    #expect(restored.rating == 4)
    #expect(restored.latitude == nil && restored.longitude == nil && restored.altitude == nil)
}

@Test func footprintFilterExcludesUnlocatedFromPointsButCountsTotal() {
    let a = Photo(preview: URL(filePath: "/tmp/a.jpg"))
    let b = Photo(preview: URL(filePath: "/tmp/b.jpg"))
    let c = Photo(preview: URL(filePath: "/tmp/c.jpg"))
    let captures: [URL: PhotoFilter.Capture] = [
        a.id: PhotoFilter.Capture(camera: "Cam A", lens: "Lens 1", day: "2026-01-01",
                                  taken: "2026:01:01 10:00:00", focalLength: 35, aperture: 2.8),
        b.id: PhotoFilter.Capture(camera: "Cam B", lens: "Lens 2", day: "2026-01-02",
                                  taken: "2026:01:02 10:00:00", focalLength: 50, aperture: 2),
        c.id: PhotoFilter.Capture(camera: "Cam A", lens: "Lens 1", day: "2026-02-01",
                                  taken: "2026:02:01 10:00:00", focalLength: 35, aperture: 2.8)
    ]
    let coordinates = [a.id.path: PhotoCoordinate(latitude: 25, longitude: 119)!,
                       c.id.path: PhotoCoordinate(latitude: 26, longitude: 120)!]
    let ratings = [a.id: 5, b.id: 4, c.id: 3]
    let all = FootprintDataBuilder.build(photos: [a, b, c], captures: captures, ratings: ratings,
                                         coordinates: coordinates, storage: StorageIndex(),
                                         query: FootprintQuery())
    #expect(all.totalCount == 3)
    #expect(all.locatedCount == 2)
    #expect(all.entries.map(\.id) == [a.id, c.id])

    var query = FootprintQuery()
    query.minStars = 4
    query.camera = "Cam A"
    query.startDay = "2026-01-01"
    query.endDay = "2026-01-31"
    let filtered = FootprintDataBuilder.build(photos: [a, b, c], captures: captures, ratings: ratings,
                                              coordinates: coordinates, storage: StorageIndex(), query: query)
    #expect(filtered.totalCount == 1)
    #expect(filtered.entries.map(\.id) == [a.id])
    #expect(filtered.entries.first?.stars == 5)
    #expect(filtered.entries.first?.taken.isEmpty == false)
}

@Test @MainActor func libraryGPXWriteUpdatesIndexAndUndoesCleanly() async throws {
    let fixture = try temporaryJPEG()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    _ = try PhotoMetadata.run([
        "-overwrite_original",
        "-DateTimeOriginal=2026:01:01 10:05:00",
        "-OffsetTimeOriginal=+00:00"
    ], files: [fixture.url])
    let originalHash = try FileHash.sha256(fixture.url)
    let session = fixture.directory.appending(path: ".state/Library.json")
    let library = Library(sessionFile: session,
                          disk: DiskCache(root: fixture.directory.appending(path: ".cache", directoryHint: .isDirectory)),
                          cardHistoryURL: fixture.directory.appending(path: ".state/CardHistory.json"))
    defer { library.finish() }
    library.open(fixture.directory, recursive: false)
    let deadline = ContinuousClock.now + .seconds(20)
    while library.importing || library.busy || library.readingRatings {
        #expect(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let photo = try #require(library.photos.first)
    let base = utcDate(2026, 1, 1, 10, 0, 0)
    let timeline = GPXTimeline(points: [
        trackPoint(0, from: base, latitude: 0, longitude: 0, elevation: 10),
        trackPoint(600, from: base, latitude: 10, longitude: 20, elevation: 110)
    ])
    let plan = GPXMatcher.plan(
        timeline: timeline,
        candidates: [GPXPhotoCandidate(photo: photo,
                                       wallTime: wall("2026:01:01 10:05:00", offset: "+00:00"),
                                       existing: nil, existingLocation: nil)],
        options: GPXMatchOptions(fallbackTimeZone: utc, maxGap: 900))
    #expect(plan.writeCount == 1)
    #expect(library.startGPXWrite(plan: plan))
    while library.busy {
        #expect(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.issue == nil)
    #expect(try FileHash.sha256(fixture.url) == originalHash)
    #expect(library.coordinate(for: photo) != nil)
    #expect(abs((library.coordinate(for: photo)?.latitude ?? 0) - 5) < 0.001)
    let sidecar = SidecarStore.url(for: photo)
    let metadata = try SidecarStore.read(at: sidecar)
    #expect(abs((metadata.latitude ?? 0) - 5) < 0.001)
    #expect(abs((metadata.longitude ?? 0) - 10) < 0.001)
    #expect(try Workspace.read(from: session).coordinates?[photo.id.path] != nil)
    #expect(library.canUndoGPX)

    library.undoGPXMatch()
    while library.busy {
        #expect(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.issue == nil)
    #expect(try FileHash.sha256(fixture.url) == originalHash)
    #expect(library.coordinate(for: photo) == nil)
    #expect(try SidecarStore.read(at: sidecar).latitude == nil)
    #expect(try SidecarStore.read(at: sidecar).longitude == nil)
}

@Test @MainActor func footprintDataCacheReusesUnchangedAndRebuildsOnlyChanged() async throws {
    let fixture = try temporaryJPEG()
    defer { try? FileManager.default.removeItem(at: fixture.directory) }
    let photo = Photo(preview: fixture.url)
    try GPXSidecarWriter.writeGPS(
        location: GPXMatchLocation(coordinate: PhotoCoordinate(latitude: 25, longitude: 119)!, elevation: nil),
        includeAltitude: false, to: photo)
    let session = fixture.directory.appending(path: ".state/Library.json")
    let library = Library(sessionFile: session,
                          disk: DiskCache(root: fixture.directory.appending(path: ".cache", directoryHint: .isDirectory)),
                          cardHistoryURL: fixture.directory.appending(path: ".state/CardHistory.json"))
    defer { library.finish() }
    library.open(fixture.directory, recursive: false)
    let deadline = ContinuousClock.now + .seconds(20)
    while library.importing || library.busy || library.readingRatings {
        #expect(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let first = await library.footprintDataset(for: FootprintQuery())
    #expect(first.locatedCount == 1)
    let initialRebuilds = library.footprintIncrementalRebuildCount
    #expect(initialRebuilds == 1)

    let unchanged = await library.footprintDataset(for: FootprintQuery())
    #expect(unchanged == first)
    #expect(library.footprintIncrementalRebuildCount == initialRebuilds)

    let item = try #require(library.photos.first)
    library.rate(5, for: item)
    while library.busy {
        #expect(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let changed = await library.footprintDataset(for: FootprintQuery())
    #expect(changed.entries.first?.stars == 5)
    #expect(library.footprintIncrementalRebuildCount == initialRebuilds + 1)
}
