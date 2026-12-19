import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import Testing
@testable import SwiftCullKit

private func makeShutterJPEG(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    let context = try #require(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.4, green: 0.5, blue: 0.6, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let image = try #require(context.makeImage())
    let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, image, nil)
    try #require(CGImageDestinationFinalize(destination))
}

private func baseRow(_ model: String, _ make: String) -> [String: Any] {
    ["IFD0:Make": make, "IFD0:Model": model, "ExifIFD:DateTimeOriginal": "2026:01:02 03:04:05"]
}

@Test func shutterRequestArgumentsCoverDecryptionAndConditions() {
    let tags = ShutterCountStore.requestedTags
    // Sony 的条件依赖
    for tag in ["-IFD0:Model", "-IFD0:Software", "-Sony:FlashStatus"] {
        #expect(tags.contains(tag))
    }
    // Pentax 的解密依赖
    for tag in ["-Pentax:Date", "-Pentax:Time"] {
        #expect(tags.contains(tag))
    }
    // 各机型计数标签
    for tag in ["-Nikon:ShutterCount", "-Nikon:MechanicalShutterCount", "-Canon:ShutterCount",
                "-Sony:ShutterCount", "-Sony:ShutterCount2", "-Sony:ShutterCount3",
                "-Pentax:ShutterCount", "-FujiFilm:ImageCount"] {
        #expect(tags.contains(tag))
    }
    // 会随存储卡/固件重置的计数不进入统计
    #expect(!tags.contains("-Canon:ImageCount"))
    #expect(!tags.contains("-Nikon:ImageCount"))
}

@Test func shutterReadingParsesNikon() throws {
    var row = baseRow("NIKON Z 6_2", "NIKON CORPORATION")
    row["Nikon:ShutterCount"] = 12345
    row["Nikon:MechanicalShutterCount"] = 12000
    row["Nikon:SerialNumber"] = "6012345"
    let reading = try #require(ShutterCountStore.reading(in: row))
    #expect(reading.count == 12345)
    #expect(reading.mechanical == 12000)
    #expect(reading.electronic == 345)
    #expect(reading.tag == "Nikon:ShutterCount")
    #expect(reading.serial == "6012345")
    #expect(reading.camera == "NIKON Z 6_2")
    #expect(!reading.isReference)
    #expect(reading.breakdownText?.contains("机械") == true)
    #expect(reading.breakdownText?.contains("电子 345") == true)
}

@Test func shutterReadingRejectsSentinelsAndZeros() {
    var sentinel = baseRow("NIKON D200", "NIKON")
    sentinel["Nikon:ShutterCount"] = 4_294_965_247
    #expect(ShutterCountStore.reading(in: sentinel) == nil)

    var zero = baseRow("NIKON D200", "NIKON")
    zero["Nikon:ShutterCount"] = 0
    #expect(ShutterCountStore.reading(in: zero) == nil)

    var negative = baseRow("NIKON D200", "NIKON")
    negative["Nikon:ShutterCount"] = -5
    #expect(ShutterCountStore.reading(in: negative) == nil)

    var tooLarge = baseRow("NIKON D200", "NIKON")
    tooLarge["Nikon:ShutterCount"] = 99_000_000
    #expect(ShutterCountStore.reading(in: tooLarge) == nil)
}

@Test func shutterReadingSelectsBrandTagsAndSerials() throws {
    var canon = baseRow("Canon EOS R5", "Canon")
    canon["Canon:ShutterCount"] = "54321"
    canon["Canon:InternalSerialNumber"] = "0123456789"
    let canonReading = try #require(ShutterCountStore.reading(in: canon))
    #expect(canonReading.count == 54321)
    #expect(canonReading.serial == "0123456789")

    var sony = baseRow("ILCE-7M4", "SONY")
    sony["Sony:ShutterCount2"] = 777
    sony["ExifIFD:SerialNumber"] = "9999999"
    let sonyReading = try #require(ShutterCountStore.reading(in: sony))
    #expect(sonyReading.count == 777)
    #expect(sonyReading.tag == "Sony:ShutterCount2")
    #expect(sonyReading.serial == "9999999")

    var pentax = baseRow("PENTAX K-1", "RICOH IMAGING COMPANY, LTD.")
    pentax["Pentax:ShutterCount"] = 4321
    pentax["Pentax:Date"] = "2026:01:02"
    pentax["Pentax:Time"] = "03:04:05"
    let pentaxReading = try #require(ShutterCountStore.reading(in: pentax))
    #expect(pentaxReading.count == 4321)
    #expect(pentaxReading.tag == "Pentax:ShutterCount")

    var fuji = baseRow("X-T5", "FUJIFILM")
    fuji["FujiFilm:ImageCount"] = 250
    fuji["FujiFilm:InternalSerialNumber"] = "ABC123"
    let fujiReading = try #require(ShutterCountStore.reading(in: fuji))
    #expect(fujiReading.count == 250)
    #expect(fujiReading.isReference)
    #expect(fujiReading.serial == "ABC123")

    let unsupported = baseRow("iPhone 16 Pro", "Apple")
    #expect(ShutterCountStore.reading(in: unsupported) == nil)
}

@Test func shutterBatchTreatsPlainJPEGAsUnsupported() throws {
    let root = URL.temporaryDirectory.appending(path: "Shutter-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "plain.jpg")
    try makeShutterJPEG(file)
    let outcome = try ShutterCountStore.readBatch([.init(target: file, preview: file)])
    #expect(outcome.readings.isEmpty)
    #expect(outcome.fingerprints[file] != nil)
}

@Test func shutterCameraGroupsPickNewestPhotoPerCamera() throws {
    let a = Photo(preview: URL(filePath: "/tmp/shutter-a.jpg"))
    let b = Photo(preview: URL(filePath: "/tmp/shutter-b.jpg"))
    let c = Photo(preview: URL(filePath: "/tmp/shutter-c.jpg"))
    let captures: [URL: PhotoFilter.Capture] = [
        a.id: .init(camera: "Model X", lens: "", day: "2025-05-01", taken: "2025:05:01 10:00:00"),
        b.id: .init(camera: "Model X", lens: "", day: "2026-01-03", taken: "2026:01:03 08:00:00"),
        c.id: .init(camera: "Model Y", lens: "", day: "2024-02-02", taken: "2024:02:02 09:00:00")
    ]
    let groups = ShutterCountStore.cameraGroups(photos: [a, b, c], captures: captures)
    #expect(groups.map(\.camera) == ["Model X", "Model Y"])
    let x = try #require(groups.first { $0.camera == "Model X" })
    #expect(x.photo.id == b.id)
    #expect(x.photoCount == 2)
    #expect(x.firstDay == "2025-05-01")
    #expect(x.lastDay == "2026-01-03")
    let y = try #require(groups.first { $0.camera == "Model Y" })
    #expect(y.photoCount == 1)
}

@Test func shutterCameraGroupsSeparateBodiesBySerial() throws {
    let a = Photo(preview: URL(filePath: "/tmp/shutter-body-a.jpg"))
    let b = Photo(preview: URL(filePath: "/tmp/shutter-body-b.jpg"))
    let c = Photo(preview: URL(filePath: "/tmp/shutter-body-c.jpg"))
    let d = Photo(preview: URL(filePath: "/tmp/shutter-body-d.jpg"))
    let captures: [URL: PhotoFilter.Capture] = [
        a.id: .init(camera: "Model X", lens: "", day: "2025-05-01", taken: "2025:05:01 10:00:00", serial: "111"),
        b.id: .init(camera: "Model X", lens: "", day: "2026-01-03", taken: "2026:01:03 08:00:00", serial: "111"),
        c.id: .init(camera: "Model X", lens: "", day: "2026-02-01", taken: "2026:02:01 09:00:00", serial: "222"),
        d.id: .init(camera: "Model X", lens: "", day: "2024-01-01", taken: "2024:01:01 09:00:00")
    ]
    let groups = ShutterCountStore.cameraGroups(photos: [a, b, c, d], captures: captures)
    #expect(groups.count == 3)
    let first = try #require(groups.first { $0.serial == "111" })
    #expect(first.photo.id == b.id)
    #expect(first.photoCount == 2)
    let second = try #require(groups.first { $0.serial == "222" })
    #expect(second.photo.id == c.id)
    #expect(second.photoCount == 1)
    let unknown = try #require(groups.first { $0.serial == nil })
    #expect(unknown.photo.id == d.id)
}

@Test func shutterSerialParsesMakerNotesAndExif() {
    var canon = baseRow("Canon EOS R5", "Canon")
    canon["Canon:InternalSerialNumber"] = "0123456789"
    #expect(ShutterCountStore.serial(in: canon) == "0123456789")
    #expect(PhotoFilter.Capture(row: canon).serial == "0123456789")

    var exif = baseRow("ILCE-7M4", "SONY")
    exif["ExifIFD:SerialNumber"] = "9999999"
    #expect(ShutterCountStore.serial(in: exif) == "9999999")
    #expect(PhotoFilter.Capture(row: exif).serial == "9999999")
}

@Test func shutterBodyCoverageIsCappedAndReferenceExcludedFromStats() throws {
    let reading = ShutterReading(count: 100, mechanical: nil, electronic: nil, tag: "Nikon:ShutterCount",
                                 isReference: false, make: "NIKON", camera: "Model X",
                                 serial: "123", capturedAt: "2026:01:03 08:00:00")
    let body = ShutterBody(camera: "Model X", serial: "123", reading: reading,
                           photoCount: 25, firstDay: "2025-01-01", lastDay: "2026-01-01")
    #expect(body.coverage == 0.25)
    let over = ShutterBody(camera: "Model X", serial: nil, reading: reading,
                           photoCount: 500, firstDay: "", lastDay: "")
    #expect(over.coverage == 1)

    let reference = ShutterReading(count: 250, mechanical: nil, electronic: nil, tag: "FujiFilm:ImageCount",
                                   isReference: true, make: "FUJIFILM", camera: "X-T5",
                                   serial: nil, capturedAt: "")
    #expect(reference.isReference)
    #expect(reference.displayCount == "250")
}

@Test func shutterReadingSurvivesMetadataCacheRoundTrip() throws {
    let root = URL.temporaryDirectory.appending(path: "ShutterCache-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MetadataCacheStore(root: root)
    let fingerprint = FileFingerprint(inode: 7, size: 2048, modifiedSeconds: 99, modifiedNanoseconds: 3)
    let reading = ShutterReading(count: 9876, mechanical: 9000, electronic: 876,
                                 tag: "Nikon:ShutterCount", isReference: false,
                                 make: "NIKON CORPORATION", camera: "NIKON Z 8",
                                 serial: "6000001", capturedAt: "2026:02:03 04:05:06")
    let record = MetadataRecord(fingerprint: fingerprint, rating: 3,
                                capture: .init(camera: "NIKON Z 8", lens: "24-70mm", day: "2026-02-03", serial: "6000001"),
                                coordinatesChecked: true, shutter: reading, shutterChecked: true,
                                serialChecked: true)
    var records = MetadataRecords(store.load())
    records["/tmp/shutter.jpg"] = record
    store.enqueue(records.takeChanges())
    store.flush()

    let reopened = MetadataCacheStore(root: root).load()
    let loaded = try #require(reopened["/tmp/shutter.jpg"])
    #expect(loaded.shutter == reading)
    #expect(loaded.shutterChecked == true)
    #expect(loaded.serialChecked == true)
    #expect(loaded.capture.serial == "6000001")
}

@Test @MainActor func shutterLibraryCachesUnsupportedAndReadsOnDemand() async throws {
    let root = URL.temporaryDirectory.appending(path: "ShutterLib-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appending(path: "plain.jpg")
    try makeShutterJPEG(file)
    let defaults = UserDefaults(suiteName: "SwiftCullShutter-\(UUID().uuidString)")!
    let library = Library(sessionFile: root.appending(path: "Edits.sqlite"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(modelsDir: root.appending(path: "models"), defaults: defaults))
    defer { library.finish() }
    let photo = Photo(preview: file)
    library.requestShutterCount(for: photo)
    let deadline = ContinuousClock.now + .seconds(20)
    while ContinuousClock.now < deadline {
        let status = library.shutterStatus(for: photo)
        if status != .idle && status != .loading { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.shutterStatus(for: photo) == .unsupported)
    #expect(library.shutterReadings[photo.id] == nil)

    // 再次发起读取不会重复进入加载状态。
    library.requestShutterCount(for: photo)
    #expect(library.shutterStatus(for: photo) == .unsupported)
}

@Test @MainActor func shutterSnapshotLoadsBeforeBackgroundRefresh() throws {
    let root = URL.temporaryDirectory.appending(path: "ShutterSnapshot-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    let reading = ShutterReading(count: 4321, mechanical: nil, electronic: nil,
                                 tag: "Canon:ShutterCount", isReference: false,
                                 make: "Canon", camera: "Canon EOS R5", serial: "SN-1",
                                 capturedAt: "2026:02:03 04:05:06")
    let body = ShutterBody(camera: "Canon EOS R5", serial: "SN-1", reading: reading,
                           photoCount: 3, firstDay: "2026-01-01", lastDay: "2026-02-03")
    let snapshot = ShutterSnapshot(bodies: [body], skippedCount: 2)
    try JSONEncoder().encode(snapshot).write(to: root.appending(path: "ShutterSnapshot.json"))
    let defaults = UserDefaults(suiteName: "SwiftCullShutterSnapshot-\(UUID().uuidString)")!
    let library = Library(sessionFile: root.appending(path: "Edits.sqlite"),
                          disk: DiskCache(root: root.appending(path: "cache")),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(modelsDir: root.appending(path: "models"), defaults: defaults))
    defer { library.finish() }
    #expect(library.shutterBodies == [body])
    #expect(library.shutterSkippedCount == 2)
}

@Test @MainActor func shutterShareCanvasRendersMaskedImage() throws {
    let reading = ShutterReading(count: 6248, mechanical: 6231, electronic: 17,
                                 tag: "Nikon:ShutterCount", isReference: false,
                                 make: "NIKON", camera: "NIKON Z 5", serial: "8134119",
                                 capturedAt: "2026:02:17 10:00:00")
    let body = ShutterBody(camera: "NIKON Z 5", serial: "8134119", reading: reading,
                           photoCount: 1246, firstDay: "2026-02-17", lastDay: "2026-12-16")
    let canvas = ShutterShareCanvas(bodies: [body], skippedCount: 1, dark: true)
        .frame(width: 560)
    let renderer = ImageRenderer(content: canvas)
    renderer.scale = 2
    renderer.isOpaque = true
    let image = try #require(renderer.cgImage)
    #expect(image.width == 1120)
    #expect(image.height > 100)
}

@Test func shutterBodyMergesDuplicateBodiesAndKeepsNewestReading() throws {
    let older = ShutterReading(count: 6247, mechanical: 6230, electronic: 17,
                               tag: "Nikon:ShutterCount", isReference: false,
                               make: "NIKON", camera: "NIKON Z 5", serial: "8134119",
                               capturedAt: "2026:01:01 10:00:00")
    let newer = ShutterReading(count: 6248, mechanical: 6231, electronic: 17,
                               tag: "Nikon:ShutterCount", isReference: false,
                               make: "NIKON", camera: "NIKON Z 5", serial: "8134119",
                               capturedAt: "2026:12:16 10:00:00")
    let a = ShutterBody(camera: "NIKON Z 5", serial: "8134119", reading: older,
                        photoCount: 1245, firstDay: "2025-03-30", lastDay: "2026-01-01")
    let b = ShutterBody(camera: "NIKON Z 5", serial: "8134119", reading: newer,
                        photoCount: 500, firstDay: "2026-01-02", lastDay: "2026-12-16")
    let merged = ShutterBody.merged([a, b])
    #expect(merged.count == 1)
    #expect(merged[0].reading.count == 6248)
    #expect(merged[0].photoCount == 1745)
    #expect(merged[0].firstDay == "2025-03-30")
    #expect(merged[0].lastDay == "2026-12-16")
}
