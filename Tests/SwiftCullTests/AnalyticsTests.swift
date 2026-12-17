import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import SwiftCull

@Test func statsLedgerAccumulatesPersistsAndCalibrates() throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCull-Ledger-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "StatsLedger.json")
    let date = Date(timeIntervalSince1970: 1_700_000_000)

    var ledger = StatsLedger()
    #expect(ledger.recordDeletion(bytes: 1_000_000_000, folder: "/Photos/Trip", count: 3, date: date) == 1_000_000_000)
    #expect(ledger.recordExport(originalBytes: 500_000_000, exportedBytes: 200_000_000,
                                photos: 4, destination: "/Exports", date: date) == 300_000_000)
    #expect(ledger.recordExport(originalBytes: 100, exportedBytes: 100, photos: 1, date: date) == 0)
    #expect(ledger.summary.deletedCount == 3)
    #expect(ledger.summary.deletedBytes == 1_000_000_000)
    #expect(ledger.summary.exportSavedBytes == 300_000_000)
    #expect(ledger.summary.exportCount == 1)
    #expect(ledger.totalFreedBytes == 1_300_000_000)
    #expect(ledger.entries.count == 2)
    #expect(ledger.entries.first?.location == "/Photos/Trip")

    try ledger.save(to: file)
    let loaded = StatsLedger.load(from: file)
    #expect(loaded == ledger)

    var resetLedger = loaded
    resetLedger.reset()
    #expect(resetLedger.totalFreedBytes == 0)
    #expect(resetLedger.entries.isEmpty)
}

@Test func analyticsBuilderAggregatesFunnelLensExposureAndTime() async {
    let a = Photo(preview: URL(filePath: "/tmp/a.jpg"))
    let b = Photo(preview: URL(filePath: "/tmp/b.jpg"))
    let c = Photo(preview: URL(filePath: "/tmp/c.jpg"))
    let captures: [URL: PhotoFilter.Capture] = [
        a.id: .init(camera: "Sony", lens: "FE 35mm F1.4 GM", day: "2026-05-01",
                    taken: "2026:05:01 17:30:00", focalLength: 35, aperture: 1.4, exposureTime: 0.001, iso: 100),
        b.id: .init(camera: "Sony", lens: "FE 70-200mm", day: "2026-05-01",
                    taken: "2026:05:01 09:00:00", focalLength: 135, aperture: 8, exposureTime: 1, iso: 3200),
        c.id: .init(camera: "Sony", lens: "FE 35mm F1.4 GM", day: "2026-05-02",
                    taken: "2026:05:02 08:15:00", focalLength: 35, aperture: 1.4, exposureTime: 0.001, iso: 200)
    ]
    let ratings: [URL: Int] = [a.id: 5, b.id: 2]
    let sizes: [URL: Int64] = [a.id: 1000, b.id: 2000, c.id: 3000]
    let annotations: [URL: SearchAnnotation] = [a.id: SearchAnnotation(labels: ["sunset": 0.9], text: "sunset")]
    var ledger = StatsLedger()
    ledger.recordDeletion(bytes: 500_000_000, folder: "/Photos", count: 2)

    let addresses: [String: PhotoAddress] = [
        a.id.path: PhotoAddress(formatted: "中国浙江省湖州市南浔区南浔镇东塘路"),
        b.id.path: PhotoAddress(formatted: "Apple Park Way, Cupertino, CA 95014, United States")
    ]
    let snapshot = await AnalyticsBuilder.build(
        kept: [a, b], discarded: [c], captures: captures, ratings: ratings, pending: [:],
        sizes: sizes, annotations: annotations, addresses: addresses, ledger: ledger.summary,
        binBytes: 3000, binCount: 1, scopeTitle: "测试")

    #expect(snapshot.funnel.totalCount == 3)
    #expect(snapshot.funnel.keptCount == 2)
    #expect(snapshot.funnel.premiumCount == 1)
    #expect(snapshot.funnel.totalBytes == 6000)
    #expect(abs(snapshot.funnel.retention - 2.0 / 3.0) < 0.0001)
    #expect(snapshot.binCount == 1)

    #expect(snapshot.topFocal?.label == "35mm")
    #expect(snapshot.topFocal?.count == 2)
    let focal35 = snapshot.focal.first { $0.label == "35mm" }
    #expect(focal35?.personality.contains("人文") == true)

    let lens35 = snapshot.lenses.first { $0.name == "FE 35mm F1.4 GM" }
    #expect(lens35?.count == 2)
    #expect(abs((lens35?.survival ?? 0) - 0.5) < 0.0001)
    #expect(abs((lens35?.hitRate ?? 0) - 0.5) < 0.0001)
    #expect(abs((lens35?.avgStars ?? 0) - 5.0) < 0.0001)
    let lens70 = snapshot.lenses.first { $0.name == "FE 70-200mm" }
    #expect(abs((lens70?.survival ?? 0) - 1.0) < 0.0001)
    #expect(abs((lens70?.hitRate ?? 0) - 0.0) < 0.0001)

    #expect(snapshot.aperture.first { $0.label == "ƒ≤1.8" }?.count == 2)
    #expect(snapshot.aperture.first { $0.label == "ƒ4.5–8" }?.count == 1)
    #expect(snapshot.iso.first { $0.label == "ISO≤200" }?.count == 2)
    #expect(snapshot.iso.first { $0.label == "1601–3200" }?.count == 1)
    #expect(snapshot.shutter.first { $0.label == "≥1/500s" }?.count == 2)
    #expect(snapshot.shutter.first { $0.label == "<1/4s" }?.count == 1)

    #expect(snapshot.hours[17].count == 1)
    #expect(snapshot.hours[9].count == 1)
    #expect(snapshot.hours[8].count == 1)
    #expect(snapshot.days.first { $0.day == "2026-05-01" }?.count == 2)
    #expect(snapshot.days.first { $0.day == "2026-05-01" }?.topPhoto == a.id)
    #expect(snapshot.days.first { $0.day == "2026-05-01" }?.topStars == 5)
    #expect(snapshot.days.first { $0.day == "2026-05-02" }?.topPhoto == nil)
    #expect(snapshot.topPicks.first == a.id)
    #expect(snapshot.ledger.deletedCount == 2)
    #expect(snapshot.totalBytes == 6000)
    #expect(snapshot.locatedCount == 2)
    #expect(snapshot.countries.first { $0.name == "中国" }?.count == 1)
    #expect(snapshot.countries.first { $0.name == "United States" }?.count == 1)
    #expect(snapshot.provinces.first { $0.name == "浙江省" }?.count == 1)
    #expect(snapshot.cities.first { $0.name == "湖州市" }?.count == 1)
    #expect(snapshot.cities.first { $0.name == "Cupertino" }?.count == 1)
}

@Test func analyticsKeepsAllGeoLocationsAndRepresentativePhoto() async {
    let photos = (0..<11).map { Photo(preview: URL(filePath: "/tmp/geo-\($0).jpg")) }
    var addresses: [String: PhotoAddress] = [:]
    for (index, photo) in photos.enumerated() {
        let sharedLocation = index < 2
        let latitude = sharedLocation ? 24.438 : 24.6 + Double(index - 2) * 0.1
        let longitude = sharedLocation ? 118.1 : 118.3 + Double(index - 2) * 0.1
        addresses[photo.id.path] = PhotoAddress(
            name: "地点 \(index)", formatted: "中国福建省厦门市思明区",
            latitude: latitude, longitude: longitude)
    }
    let snapshot = await AnalyticsBuilder.build(
        kept: photos, discarded: [], captures: [:], ratings: [photos[1].id: 5], pending: [:],
        sizes: [photos[1].id: 5000], annotations: [:], addresses: addresses,
        ledger: StatsLedger().summary, binBytes: 0, binCount: 0, scopeTitle: "测试")
    #expect(snapshot.geoPoints.count == 10)
    let shared = snapshot.geoPoints.first { $0.count == 2 }
    #expect(shared?.name == "地点 0")
    #expect(shared?.photo == photos[1].id)
}

@Test func geoAddressParserExtractsCountryProvinceAndCity() throws {
    let lake = try #require(GeoAddressParser.parse("中国浙江省湖州市南浔区南浔镇东塘路"))
    #expect(lake.country == "中国")
    #expect(lake.province == "浙江省")
    #expect(lake.city == "湖州市")

    let beijing = try #require(GeoAddressParser.parse("北京市朝阳区建国门外大街 1 号"))
    #expect(beijing.country == "中国")
    #expect(beijing.province == "北京市")
    #expect(beijing.city == "北京市")

    let us = try #require(GeoAddressParser.parse("Apple Park Way, Cupertino, CA 95014, United States"))
    #expect(us.country == "United States")
    #expect(us.province == "CA")
    #expect(us.city == "Cupertino")

    #expect(GeoAddressParser.parse("") == nil)
}

@Test @MainActor func reportTemplatesRenderPNGAtExpectedSize() async throws {
    let photo = Photo(preview: URL(filePath: "/tmp/report.jpg"))
    let capture = PhotoFilter.Capture(camera: "Sony", lens: "FE 35mm F1.4 GM", day: "2026-05-01",
                                      taken: "2026:05:01 17:30:00", focalLength: 35, aperture: 1.4,
                                      exposureTime: 0.002, iso: 100)
    let snapshot = await AnalyticsBuilder.build(
        kept: [photo], discarded: [], captures: [photo.id: capture], ratings: [photo.id: 5],
        pending: [:], sizes: [photo.id: 8_000_000], annotations: [:],
        ledger: StatsLedger().summary, binBytes: 0, binCount: 0, scopeTitle: "测试")
    for style in ReportStyle.allCases {
        let canvas = ReportCanvas(style: style, snapshot: snapshot, images: [], date: .now)
            .frame(width: 1080, height: style.canvasHeight)
        let renderer = ImageRenderer(content: canvas)
        renderer.scale = 1
        let image = try #require(renderer.cgImage, "\(style.rawValue) 渲染失败")
        #expect(image.width == 1080)
        #expect(image.height == Int(style.canvasHeight))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(
            data as CFMutableData, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        #expect(CGImageDestinationFinalize(destination))
        #expect(data.length > 1000)
    }
}

@Test @MainActor func permanentDeleteWritesLedgerAndSurvivesRestart() async throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCull-LedgerLib-\(UUID())", directoryHint: .isDirectory)
    let photos = root.appending(path: "Photos", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    for name in ["a.jpg", "b.jpg"] {
        let url = photos.appending(path: name)
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.4, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
    }
    let session = root.appending(path: ".state/Library.json")
    let cache = root.appending(path: ".cache", directoryHint: .isDirectory)
    let library = Library(sessionFile: session, disk: DiskCache(root: cache))
    library.open(photos, recursive: false)
    try await settleAnalytics(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    let analyticsDeadline = ContinuousClock.now + .seconds(3)
    while library.analyticsSnapshot == nil {
        try #require(ContinuousClock.now < analyticsDeadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.analyticsSnapshot?.funnel.totalCount == 2)
    #expect(library.allPhotos.count == 2)
    library.discard(animate: false)
    try await settleAnalytics(library)
    #expect(library.discarded.count == 1)
    #expect(library.allPhotos.count == 1)
    #expect(library.allDiscarded.count == 1)
    let bytes = library.storage.bin.bytes
    #expect(bytes > 0)
    library.toggleBin()
    let target = try #require(library.selected)
    library.deletePermanently(target)
    try await settleAnalytics(library)
    #expect(library.ledger.summary.deletedCount == 1)
    #expect(library.ledger.summary.deletedBytes == bytes)
    #expect(library.ledger.entries.first?.location == photos.path)
    #expect(library.allDiscarded.isEmpty)
    library.finish()

    let reopened = Library(sessionFile: session, disk: DiskCache(root: cache))
    defer { reopened.finish() }
    #expect(reopened.ledger.summary.deletedCount == 1)
    #expect(reopened.ledger.summary.deletedBytes == bytes)
    #expect(reopened.ledger.entries.first?.location == photos.path)
}

@MainActor
private func settleAnalytics(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while library.importing || library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue == nil, "\(library.issue ?? "")")
}
