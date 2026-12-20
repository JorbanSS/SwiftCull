import AppKit
import Foundation
import Testing
import Observation
import Synchronization
import CoreGraphics
import CoreImage
import ImageIO
import MapKit
@testable import SwiftCullKit

private struct Fixture {
    var store: EditStore { EditStore(session: session) }
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(path: "SwiftCull-\(UUID())", directoryHint: .isDirectory)
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    var session: URL { root.appending(path: ".state/Edits.sqlite") }
    var cardHistory: URL { root.appending(path: ".state/CardHistory.json") }
    var cacheRoot: URL { root.appending(path: ".cache", directoryHint: .isDirectory) }
    @MainActor func library(autoAdvanceAfterMark: Bool = false) -> Library {
        Library(sessionFile: session, disk: DiskCache(root: cacheRoot), cardHistoryURL: cardHistory,
                autoAdvanceAfterMark: autoAdvanceAfterMark)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    func copy(_ sample: String, as name: String) throws -> URL {
        let target = root.appending(path: name, directoryHint: .notDirectory)
        let source = RatingStore.executable.deletingLastPathComponent().appending(path: "t/images/\(sample)")
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    func jpeg(_ name: String, width: Int = 320, height: Int = 180) throws -> URL {
        let url = root.appending(path: name, directoryHint: .notDirectory)
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, image, [kCGImagePropertyExifDictionary: [
            kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifExposureTime: 0.005,
            kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifFocalLength: 70,
            kCGImagePropertyExifDateTimeOriginal: "2026:12:15 13:30:59",
            kCGImagePropertyExifWhiteBalance: 0, kCGImagePropertyExifExposureBiasValue: -1,
            kCGImagePropertyExifExposureProgram: 3
        ]] as CFDictionary)
        try #require(CGImageDestinationFinalize(dest))
        return url
    }
}

@Test func privateExportsKeepOnlyOpticsAndExposure() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = try f.jpeg("private.jpg")
    _ = try PhotoMetadata.run(["-overwrite_original", "-LensModel=Test Optics", "-SerialNumber=123456789",
                               "-LensSerialNumber=987654321", "-GPSLatitude=25", "-GPSLatitudeRef=N",
                               "-GPSLongitude=119", "-GPSLongitudeRef=E", "-Artist=Secret", "-XMP:Description=Secret"], files: [source])
    let original = try Data(contentsOf: source)
    let originalTags = String(decoding: try PhotoMetadata.run(["-j", "-G1", "-a", "-EXIF:all", "-XMP:all", "-GPS:all"], files: [source]), as: UTF8.self)
    for key in ["GPSLatitude", "SerialNumber", "DateTimeOriginal"] { #expect(originalTags.contains(key), "Fixture lacks \(key): \(originalTags)") }
    let options = ImageEncoder.Options(redact: true)
    for format in PhotoExporter.Format.allCases {
        let directory = f.root.appending(path: format.rawValue, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let report = await PhotoExporter.run([Photo(preview: source)], format: format, destination: directory, options: options)
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        if !format.supportsRedaction {
            #expect(files.isEmpty && report.failures.count == 1)
            continue
        }
        try #require(report.completed == 1)
        let tags = try PhotoMetadata.run(["-j", "-G1", "-a", "-EXIF:all", "-XMP:all", "-IPTC:all", "-GPS:all", "-MakerNotes:all"], files: files)
        let text = String(decoding: tags, as: UTF8.self)
        #expect(text.contains("Test Optics"), "\(format) \(text)")
        #expect(text.contains("ExposureTime"), "\(format) \(text)")
        for key in ["GPS", "SerialNumber", "DateTimeOriginal", "Secret", "CreateDate", "ModifyDate"] {
            #expect(!text.contains(key), "\(format) leaked \(key)")
        }
    }
    #expect(try Data(contentsOf: source) == original)
}

@MainActor
private final class ExportJobHolder {
    var task: Task<PhotoExporter.Report, Never>?
}

@Test @MainActor func cancelledCardExportTracksCreatedFiles() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<8 { _ = try f.jpeg("\(n).jpg") }
    let photos = try Catalog.scan(f.root, recursive: false).photos
    let folder = f.root.appending(path: "copy-out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let holder = ExportJobHolder()
    let task = Task {
        await PhotoExporter.run(photos, format: .originals, destination: folder, cardProgress: { completed, _ in
            if completed == 1 { holder.task?.cancel() }
        })
    }
    holder.task = task
    let report = await task.value
    #expect(report.cancelled)
    #expect(report.files == 1 && report.created.count == 1)
    #expect(FileManager.default.fileExists(atPath: try #require(report.created.first?.path)))
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 1)
}

@Test @MainActor func cardCopyAddsDestinationFolderWithoutChangingBrowse() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = f.root.appending(path: "source", directoryHint: .isDirectory)
    let destination = f.root.appending(path: "copied", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    _ = try f.jpeg("source/1.jpg")
    _ = try f.jpeg("source/2.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(source, recursive: false)
    try await settle(library)
    library.browse(.init(url: source, recursive: false))
    try await settle(library)
    library.filter.dates = ["2026-12-15"]
    let deadline = ContinuousClock.now + .seconds(12)
    while library.readingRatings { try #require(ContinuousClock.now < deadline); try await Task.sleep(for: .milliseconds(20)) }
    #expect(library.items.count == 2)
    let transfer = library.card
    transfer.scan(source)
    while (transfer.progress != nil || transfer.matches.count != 2) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(transfer.matches.count == 2)
    transfer.copy(to: destination)
    while transfer.copying && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
    #expect(transfer.result?.contains("拷卡结束") == true)
    while !(library.folders.contains { $0.id == destination }
            && library.storage.folders[destination]?.count == 2
            && library.photos.count == 4) && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(library.folders.map(\.id) == [source, destination])
    #expect(library.storage.folders[destination]?.count == 2)
    #expect(library.photos.count == 4)
    #expect(library.workspace.active == source)
    #expect(library.filter.dates == ["2026-12-15"])
    #expect(library.issue == nil)
}

@Test @MainActor func mountedCardAndCameraDeviceAreMerged() {
    let volume = CardTransfer.Device(id: "volume:/Volumes/NIKON Z 5", name: "NIKON Z 5", kind: .volume,
                                     volume: URL(filePath: "/Volumes/NIKON Z 5", directoryHint: .isDirectory), cameraID: nil)
    let cardCamera = CardTransfer.Device(id: "camera:card", name: " nikon z 5 ", kind: .camera, volume: nil, cameraID: "card")
    let otherCamera = CardTransfer.Device(id: "camera:other", name: "NIKON Z 6", kind: .camera, volume: nil, cameraID: "other")
    let merged = CardTransfer.merged(volumes: [volume], cameras: [cardCamera, otherCamera])
    #expect(merged.map(\.id) == [volume.id, otherCamera.id])
}

@Test @MainActor func cardCopyAndDateSelection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card.appending(path: "DCIM"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let a = try f.jpeg("card/DCIM/a.jpg")
    let raw = try f.copy("DNG.dng", as: "card/DCIM/a.dng")
    let b = try f.jpeg("card/DCIM/b.jpg")
    let c = try f.jpeg("card/DCIM/c.jpg")
    _ = try PhotoMetadata.run(["-overwrite_original", "-DateTimeOriginal=2026:12:16 10:30:00"], files: [b])
    _ = try PhotoMetadata.run(["-overwrite_original", "-DateTimeOriginal=2026:12:17 10:30:00"], files: [c])
    let transfer = CardTransfer(historyURL: f.cardHistory)
    transfer.scan(card)
    let deadline = ContinuousClock.now + .seconds(15)
    while transfer.progress != nil { try #require(ContinuousClock.now < deadline); try await Task.sleep(for: .milliseconds(10)) }
    #expect(transfer.matches.count == 3)
    transfer.filter.dates = ["2026-12-15", "2026-12-17"]
    #expect(transfer.matches.map(\.id) == [a, c])
    transfer.copy(to: card)
    #expect(!transfer.copying && transfer.result != nil)
    for _ in 0..<2 {
        transfer.copy(to: target)
        #expect(transfer.copying)
        while transfer.copying { try #require(ContinuousClock.now < deadline); try await Task.sleep(for: .milliseconds(10)) }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).count == 6)
    #expect(try Data(contentsOf: target.appending(path: "a (2).dng")) == Data(contentsOf: raw))
    #expect(!FileManager.default.fileExists(atPath: target.appending(path: "b.jpg").path))
}

@Test @MainActor func excludedSubfolderPersistsAndCanBeReadded() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let child = f.root.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: child, withIntermediateDirectories: true)
    let original = try f.jpeg("nested/inside.jpg")
    _ = try f.jpeg("outside.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: true)
    try await settle(library)
    library.remove(.init(url: child, recursive: true))
    try await settle(library)
    #expect(library.items.count == 1 && library.storage.total.count == 1)
    #expect(FileManager.default.fileExists(atPath: original.path))
    #expect(try Workspace.read(from: f.session).excluded?.contains(child) == true)
    library.open(child, recursive: true)
    try await settle(library)
    #expect(library.items.count == 2)
}

@Test func gridFillsAvailableWidth() {
    for width in [320.0, 359, 678.5, 849, 1024, 1650] {
        for count in [1, 4, 6, 12, 16] {
            let layout = GridLayout(width: width, requested: count)
            #expect(layout.columns == min(count, Int((width - 18) / 60)))
            #expect(abs(CGFloat(layout.columns) * layout.stride + 18 - width) < 0.001)
            #expect(layout.stride >= 60)
        }
    }
}

@Test func folderSortOrderSupportsNameAndModificationDate() throws {
    let f = try Fixture()
    defer { f.remove() }
    let urls = try ["b", "A", "c10", "c2"].map { name -> URL in
        let url = f.root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    let dates = [base.addingTimeInterval(30), base, base.addingTimeInterval(20), base.addingTimeInterval(10)]
    for (url, date) in zip(urls, dates) {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
    var index = StorageIndex()
    index.buildTree(roots: urls.map { Workspace.Folder(url: $0, recursive: false) })
    for field in FolderSortField.allCases {
        for descending in [false, true] {
            let order = FolderSortOrder(field: field, descending: descending)
            #expect(index.children(of: nil, sortedBy: order) == order.sorted(urls))
        }
    }
    let byName = FolderSortOrder(field: .name)
    #expect(byName.sorted(urls).map(\.lastPathComponent) == ["A", "b", "c2", "c10"])
    #expect(FolderSortOrder(field: .name, descending: true).sorted(urls).map(\.lastPathComponent)
            == ["c10", "c2", "b", "A"])
    #expect(FolderSortOrder(field: .modified).sorted(urls).map(\.lastPathComponent)
            == ["A", "c2", "c10", "b"])
    #expect(FolderSortOrder(field: .modified, descending: true).sorted(urls).map(\.lastPathComponent)
            == ["b", "c10", "c2", "A"])
}

@Test @MainActor func recursiveSidebarScopeAndRestore() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let child = f.root.appending(path: "album", directoryHint: .isDirectory)
    let leaf = child.appending(path: "detail", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
    _ = try f.jpeg("cover.jpg")
    _ = try f.jpeg("album/frame.jpg")
    let closeUp = try f.jpeg("album/detail/close.jpg")
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: true)
    try await settle(model)
    #expect(model.storage.children[nil] == [f.root])
    #expect(model.storage.children[f.root] == [child])
    #expect(model.storage.children[child] == [leaf])
    #expect(model.storage.folders[child]?.count == 2)
    model.browse(.init(url: leaf, recursive: true))
    try await settle(model)
    #expect(model.items.map(\.id) == [closeUp])
    #expect(model.folders.count == 1)
    model.discard(animate: false)
    try await settle(model)
    #expect(model.storage.folders[child]?.count == 1)
    #expect(model.storage.folders[leaf]?.count == 0)
    model.restore(try #require(model.discarded.first))
    try await settle(model)
    #expect(model.storage.folders[child]?.count == 2)
    model.remove(try #require(model.folders.first))
    try await settle(model)
    #expect(model.workspace.active == nil)
    #expect(model.storage.children.isEmpty)
}

@Test func scanAndPair() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("照片2.JPEG")
    let raw = try f.copy("CanonRaw.cr2", as: "照片2.cr2")
    _ = try f.jpeg("照片10.jpg")
    let nested = f.root.appending(path: "子目录", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
    _ = try f.copy("Nikon.nef", as: "子目录/照片10.NEF")
    try FileManager.default.createSymbolicLink(at: nested.appending(path: "cycle"), withDestinationURL: f.root)
    let flat = try Catalog.scan(f.root, recursive: false)
    #expect(flat.photos.count == 2)
    #expect(flat.photos.first?.files == [jpg, raw])
    #expect(flat.photos.first?.name == "照片2.cr2")
    #expect(flat.photos.first?.format == "CR2 + JPEG")
    let tree = try Catalog.scan(f.root, recursive: true)
    #expect(tree.photos.count == 3)
    #expect(tree.photos.last?.format == "NEF")
    _ = try f.copy("DNG.dng", as: "照片2.DNG")
    #expect(try Catalog.scan(f.root, recursive: false).photos.count == 4)
}

@Test func roundTripAndConflict() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("a.jpg"), raw: f.copy("DNG.dng", as: "a.dng"))
    let bytes = try photo.files.map { try Data(contentsOf: $0) }
    _ = try f.store.markDiscarded([photo])
    let roots = [Workspace.Folder(url: f.root, recursive: true)]
    let reopened = try Catalog.scan(roots, store: f.store)
    #expect(reopened.photos.isEmpty && reopened.discarded == [photo])
    #expect(try photo.files.map { try Data(contentsOf: $0) } == bytes)
    let conflict = try #require(photo.raw)
    try Data("different".utf8).write(to: conflict, options: .atomic)
    let result = try f.store.processTrash([photo], restoring: true, storage: reopened.storage)
    #expect(result.completed.isEmpty && result.failures.count == 1)
    #expect(try Data(contentsOf: conflict) == Data("different".utf8))
    #expect(try Catalog.scan(roots, store: f.store).photos == [photo])
}

@Test func permanentDeleteGroup() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("a.jpg"), raw: f.copy("DNG.dng", as: "a.dng"))
    let normal = try Photo(preview: f.jpeg("normal.jpg"))
    _ = try f.store.markDiscarded([photo])
    let catalog = try Catalog.scan([Workspace.Folder(url: f.root, recursive: false)], store: f.store)
    let result = try f.store.processTrash([photo, normal], restoring: false, storage: catalog.storage)
    #expect(result.completed == [photo] && result.failures.count == 1)
    #expect(try f.store.trashIndex().isEmpty)
    #expect(photo.files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
    #expect(FileManager.default.fileExists(atPath: normal.preview.path))
}

@Test func ratingRoundTrip() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("测试 A.JPG"), raw: f.copy("CanonRaw.cr2", as: "测试 A.CR2"))
    let originalJPG = try Data(contentsOf: photo.preview)
    let originalRAW = try Data(contentsOf: try #require(photo.raw))
    for value in [1, 2, 3, 4, 5, 0] {
        try f.store.write(["rating": String(value)], to: photo)
        #expect(try f.store.read(photo).applying().rating == value)
    }
    #expect(Preview(url: photo.preview, small: false).image?.width == 320)
    #expect(!SidecarStore.exists(for: photo.preview))
    #expect(try Data(contentsOf: photo.preview) == originalJPG)
    #expect(try Data(contentsOf: try #require(photo.raw)) == originalRAW)
}

@Test func ratingCatalogLeavesOriginalsUntouched() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("bad.jpg")
    let raw = f.root.appending(path: "bad.nef")
    try Data("not a RAW".utf8).write(to: raw)
    let photo = Photo(preview: jpg, raw: raw)
    let bytes = try photo.files.map { try Data(contentsOf: $0) }
    try f.store.write(["rating": "5"], to: photo)
    #expect(try photo.files.map { try Data(contentsOf: $0) } == bytes)
    #expect(try f.store.read(photo).applying().rating == 5)
}

@Test func quickCardColorConversionPreservesOriginalPreviewAndCache() throws {
    let f = try Fixture()
    defer { f.remove() }
    let url = f.root.appending(path: "adobe.jpg")
    let adobe = try #require(CGColorSpace(name: CGColorSpace.adobeRGB1998))
    let context = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8,
        bytesPerRow: 0, space: adobe, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(red: 0.7, green: 0.4, blue: 0.3, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
    let output = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(output, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(output))
    let preview = Preview(url: url, small: false)
    let card = preview.preparingCard()
    let image = try #require(card.cardImage)
    #expect(image.width == 320 && image.height == 180)
    #expect(image.colorSpace?.name == CGColorSpace.displayP3)
    #expect(card.image === preview.image)
    #expect(card.histogram?.channels == preview.histogram?.channels)
    #expect(card.preparingCard() === card)
    let smaller = preview.preparingCard(pixelLimit: 160)
    #expect(smaller.cardImage?.width == 160 && smaller.cardImage?.height == 90)
    #expect(smaller.image === preview.image)
    let bytes = try #require(card.encoded(small: false))
    let cached = try #require(Preview(record: bytes))
    #expect(cached.image?.colorSpace?.name == adobe.name)
}

@Test func histogramAndExif() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpeg = try f.jpeg("a.jpg")
    let preview = Preview(url: jpeg, small: false)
    let info = try #require(preview.info)
    #expect(info.dimensions == "320 × 180")
    #expect([info.focal, info.aperture, info.shutter, info.iso] == ["70mm", "ƒ/2.8", "1/200s", "ISO400"])
    #expect(info.overlayParameters == "ISO400 · 70mm · ƒ/2.8 · 1/200s")
    #expect(info.details["FNumber"] == nil)
    #expect(info.details["白平衡"] == "自动")
    #expect(info.details["拍摄模式"] == "光圈优先")
    #expect(info.compensation == "-1 EV")
    #expect(info.date.contains("2026年12月15日 星期二"))
    #expect(info.date.contains("13:30"))
    #expect(info.latitude == nil)
    let histogram = try #require(preview.histogram)
    #expect(histogram.channels.count == 3)
    for channel in histogram.channels {
        #expect(channel.count == 256)
        #expect(channel.reduce(0, +) == 256*192)
    }
}

@Test @MainActor func navigationAndCache() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 1...6 { _ = try f.jpeg("\(i).jpg", width: 4000, height: 3000) }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    while model.importing { try await Task.sleep(for: .milliseconds(10)) }
    let second = try #require(model.photos.dropFirst().first)
    let frame = try #require(await model.cache.load(second.id))
    #expect(frame.image?.width == 2880)
    model.select(1)
    #expect(await model.cache.load(second.id) === frame)
    model.rate(2)
    model.rate(5)
    model.select(3)
    model.rate(4)
    model.select(20)
    #expect(model.index == 5)
    while model.busy { try await Task.sleep(for: .milliseconds(20)) }
    #expect(model.issue == nil)
    #expect(model.ratings[second.id] == 5)
    #expect(model.ratings[model.photos[3].id] == 4)
    model.discard(animate: false)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.index == 4)
    #expect(model.deletion == 0)
    model.select(2)
    model.discard(animate: true)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.deletion == 1)
    model.restore(try #require(model.discarded.first))
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.photos.count == 5)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTCULL_NEF"] != nil))
func nikonRaw() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let path = try #require(ProcessInfo.processInfo.environment["SWIFTCULL_NEF"])
    let copy = f.root.appending(path: "Nikon.NEF")
    try FileManager.default.copyItem(at: URL(filePath: path), to: copy)
    let photo = try Photo(preview: f.jpeg("Nikon.jpg"), raw: copy)
    let frame = Preview(url: copy, small: false)
    #expect(frame.image != nil)
    print("NEF preview", frame.image?.width ?? 0, frame.image?.height ?? 0, frame.info?.camera ?? "")
    try f.store.write(["rating": "5"], to: photo)
    #expect(try f.store.read(photo).applying().rating == 5)
    func imageHash(_ url: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = [RatingStore.executable.path, "-config", "", "-s3", "-ImageDataHash", url.path]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let bytes = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0 && bytes.count > 0)
        return bytes
    }
    #expect(try imageHash(copy) == imageHash(URL(filePath: path)))
    let target = f.root.appending(path: "rendered", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let single = Photo(preview: copy)
    let result = await PhotoExporter.run([single], format: .rawPNG, destination: target)
    #expect(result.failures.isEmpty)
    #expect(result.files == 2)
    let png = try #require(CGImageSourceCreateWithURL(target.appending(path: "Nikon.png") as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
    print("NEF rendered PNG", image.width, image.height, image.bitsPerComponent)
    #expect(image.width >= 4200)
    #expect(image.bitsPerComponent == 16)
    #expect(try Data(contentsOf: target.appending(path: "Nikon.NEF")) == Data(contentsOf: copy))
}

@Test @MainActor func continuousPaging() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let source = try f.jpeg("000.jpg", width: 6000, height: 4000)
    var urls = [source]
    for i in 1...24 {
        let url = f.root.appending(path: "\(i).jpg")
        try FileManager.default.copyItem(at: source, to: url)
        urls.append(url)
    }
    let cache = PreviewCache(disk: DiskCache(root: f.cacheRoot))
    defer { cache.disk.flush() }
    let clock = ContinuousClock()
    var hits = 0
    var delays = [Duration]()
    for index in urls.indices {
        let next = [0, 1, -1, 2, -2].compactMap { delta in
            urls.indices.contains(index + delta) ? urls[index + delta] : nil
        }
        let current = urls[index]
        let hit = cache.cached(current) != nil
        let start = clock.now
        cache.focus(next)
        let frame = await cache.load(current)
        if index > 0 {
            delays.append(start.duration(to: clock.now))
            if hit { hits += 1 }
        }
        #expect(frame?.image?.width == 2880)
        try await Task.sleep(for: .milliseconds(100))
    }
    print("24 transitions, hits:", hits, "median:", delays.sorted()[12], "max:", delays.max() ?? .zero)
}

@MainActor
private func settle(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while library.importing || library.busy || library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue == nil, "\(library.issue ?? "")")
}

@Test @MainActor func restartAndFolderPositions() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = f.root.appending(path: "第一组", directoryHint: .isDirectory)
    let b = f.root.appending(path: "第二组", directoryHint: .isDirectory)
    for folder in [a, b] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    _ = try f.jpeg("第一组/1.jpg")
    let a2 = try f.jpeg("第一组/2.jpg")
    _ = try f.jpeg("第二组/1.jpg")
    let b2 = try f.jpeg("第二组/2.jpg")
    let first = f.library()
    first.open([a, b, a], recursive: false)
    try await settle(first)
    #expect(first.folders.count == 2)
    #expect(first.photos.count == 4)
    first.select(3)
    first.browse(first.folders[0])
    try await settle(first)
    first.select(1)
    first.finish()
    _ = try f.jpeg("第一组/0.jpg")
    let second = f.library()
    second.start(arguments: [])
    try await settle(second)
    #expect(second.workspace.active == a)
    #expect(second.selected?.id == a2)
    #expect(second.index == 2)
    second.browse(nil)
    try await settle(second)
    #expect(second.selected?.id == b2)
    #expect(second.index == 4)
    second.remove(second.folders[0])
    try await settle(second)
    second.finish()
    #expect(FileManager.default.fileExists(atPath: a2.path))
    #expect(try Workspace.read(from: f.session).folders.map(\.url) == [b])
}

@Test @MainActor func browseUpdatesImmediatelyAndRemembersFolder() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = f.root.appending(path: "第一组", directoryHint: .isDirectory)
    let b = f.root.appending(path: "第二组", directoryHint: .isDirectory)
    for folder in [a, b] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
    let a1 = try f.jpeg("第一组/1.jpg")
    _ = try f.jpeg("第二组/1.jpg")
    let library = f.library()
    library.open([a, b], recursive: false)
    try await settle(library)
    library.browse(library.folders[0])
    // The folder scope switches immediately from the current library index.
    #expect(library.workspace.active == a)
    #expect(library.items.map(\.id) == [a1])
    library.browse(library.folders[1])
    try await settle(library)
    // Folder selection must reach SQLite without waiting for a later full workspace save.
    try await Task.sleep(for: .milliseconds(350))
    #expect(try Workspace.read(from: f.session).active == b)
    library.finish()

    let reopened = f.library()
    reopened.start(arguments: [])
    try await settle(reopened)
    #expect(reopened.workspace.active == b)
    #expect(reopened.items.allSatisfy { $0.id.path.contains("/第二组/") })
    reopened.finish()
}

@Test @MainActor func overlappingAndOfflineFolders() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let sub = f.root.appending(path: "shoot", directoryHint: .isDirectory)
    let offline = f.root.appending(path: "detached", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    _ = try f.jpeg("a.jpg")
    _ = try f.jpeg("shoot/b.jpg")
    let selected = try f.jpeg("shoot/c.jpg")
    let model = f.library()
    model.open(sub, recursive: false)
    try await settle(model)
    model.open(f.root, recursive: true)
    try await settle(model)
    #expect(model.photos.count == 3)
    #expect(model.folders.map(\.recursive) == [false, true])
    model.browse(model.folders[0])
    try await settle(model)
    model.select(1)
    model.finish()
    try FileManager.default.moveItem(at: sub, to: offline)
    let restarted = f.library()
    restarted.start(arguments: [])
    try await settle(restarted)
    #expect(restarted.unavailable.contains(sub))
    #expect(restarted.folders.count == 2)
    #expect(restarted.photos.isEmpty)
    try FileManager.default.moveItem(at: offline, to: sub)
    restarted.refresh()
    try await settle(restarted)
    #expect(restarted.unavailable.isEmpty)
    #expect(restarted.selected?.id == selected)
    restarted.discard(animate: false)
    try await settle(restarted)
    restarted.toggleBin()
    restarted.finish()
    let third = f.library()
    third.start(arguments: [])
    try await settle(third)
    #expect(third.inBin)
    #expect(third.selected?.name == "c.jpg")
    third.toggleBin()
    #expect(third.selected?.name == "b.jpg")
    third.finish()
}

@Test @MainActor func navigationDuringImportRestartsBackgroundScan() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let album = f.root.appending(path: "album", directoryHint: .isDirectory)
    let extra = f.root.appending(path: "extra", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
    _ = try f.jpeg("album/a.jpg")
    _ = try f.jpeg("album/b.jpg")
    _ = try f.jpeg("extra/c.jpg")
    for n in 0..<80 {
        try FileManager.default.createDirectory(at: f.root.appending(path: "bulk/\(n)", directoryHint: .isDirectory), withIntermediateDirectories: true)
    }
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: true)
    #expect(library.importing)
    library.open(extra, recursive: false)
    #expect(library.folders.count == 2)
    library.browse(.init(url: album, recursive: true))
    try await settle(library)
    #expect(library.items.count == 2 && library.items.allSatisfy { $0.id.path.contains("/album/") })
    #expect(library.folders.count == 2)
}

@Test @MainActor func importWarmsCachesInBackground() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let first = try f.jpeg("1.jpg", width: 640, height: 480)
    _ = try f.jpeg("2.jpg", width: 480, height: 640)
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    let deadline = ContinuousClock.now + .seconds(10)
    while library.importing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    while true {
        let thumbnails = ((try? FileManager.default.contentsOfDirectory(
            atPath: f.cacheRoot.appending(path: "Thumbnails").path)) ?? []).filter { $0.hasSuffix(".scache") }
        let previews = ((try? FileManager.default.contentsOfDirectory(
            atPath: f.cacheRoot.appending(path: "Previews").path)) ?? []).filter { $0.hasSuffix(".scache") }
        if thumbnails.count == 2 && previews.count == 2 { break }
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue == nil)
    for kind in [DiskCache.Kind.thumbnails, .previews] {
        let folder = f.cacheRoot.appending(path: kind.rawValue)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".scache") }
        #expect(files.count == 2)
    }
    let disk = DiskCache(root: f.cacheRoot)
    #expect(await disk.load(Photo(preview: first).id, kind: .thumbnails)?.image?.width == 220)
    #expect(await disk.load(Photo(preview: first).id, kind: .previews)?.image?.width == 640)
    #expect(disk.hits[.thumbnails] == 1 && disk.hits[.previews] == 1)
}

@Test @MainActor func cacheRoundTripAndCleanup() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("图 1.jpg", width: 1024, height: 768)
    try f.store.write(["rating": "4"], to: Photo(preview: file))
    let original = try Data(contentsOf: file)
    let initial = f.library()
    initial.open(f.root, recursive: false)
    try await settle(initial)
    let preview = try #require(await initial.cache.load(file))
    #expect(await initial.cache.thumbnail(file)?.width == 220)
    initial.finish()
    let sizes = try await initial.cache.disk.usage()
    #expect(sizes[.previews, default: 0] > 0)
    #expect(sizes[.thumbnails, default: 0] > 0)
    let reopened = f.library()
    reopened.start(arguments: [])
    try await settle(reopened)
    let cached = try #require(await reopened.cache.load(file))
    #expect(await reopened.cache.thumbnail(file)?.width == 220)
    #expect(reopened.cache.disk.hits == [.previews: 1, .thumbnails: 1])
    #expect(cached.info?.shutter == preview.info?.shutter)
    #expect(cached.histogram?.channels == preview.histogram?.channels)
    reopened.finish()
    let state = try Data(contentsOf: f.session)
    let extra = f.cacheRoot.appending(path: "Thumbnails/unrelated.txt")
    try Data("keep".utf8).write(to: extra)
    let remaining = try await reopened.cache.clear([.thumbnails])
    #expect(remaining[.thumbnails] == 0)
    #expect(remaining[.previews] == sizes[.previews])
    #expect(reopened.cache.cached(file, thumbnail: true) == nil)
    #expect(reopened.cache.cached(file) != nil)
    let empty = try await reopened.cache.clear([.thumbnails, .previews])
    #expect(empty == [.thumbnails: 0, .previews: 0])
    #expect(try Data(contentsOf: extra) == Data("keep".utf8))
    #expect(try Data(contentsOf: file) == original)
    #expect(try Data(contentsOf: f.session) == state)
    #expect(try f.store.read(Photo(preview: file)).applying().rating == 4)
}

@Test @MainActor func cacheInvalidationAndRepair() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("1.jpg")
    let disk = DiskCache(root: f.cacheRoot)
    defer { disk.flush() }
    #expect(await disk.load(file, kind: .previews)?.image?.width == 320)
    disk.flush()
    let previews = f.cacheRoot.appending(path: "Previews")
    let entry = try #require(FileManager.default.contentsOfDirectory(at: previews, includingPropertiesForKeys: nil).first)
    try Data([0, 1, 2]).write(to: entry)
    #expect(await disk.load(file, kind: .previews)?.image?.width == 320)
    disk.flush()
    #expect(disk.hits.isEmpty)
    #expect(await disk.load(file, kind: .previews)?.image?.width == 320)
    #expect(disk.hits[.previews] == 1)
    _ = try f.jpeg("1.jpg", width: 960)
    #expect(await disk.load(file, kind: .previews)?.image?.width == 960)
    #expect(disk.hits[.previews] == 1)
}

@Test @MainActor func folderTotalsAndSelection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let sub = f.root.appending(path: "nested", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    let a = try f.jpeg("1.jpg")
    let b = try f.jpeg("2.jpg")
    let c = try f.jpeg("nested/3.jpg")
    let raw = try f.copy("CanonRaw.cr2", as: "nested/3.CR2")
    let all = try [a, b, c, raw].map { Int64(try Data(contentsOf: $0).count) }.reduce(0, +)
    let pair = try [c, raw].map { Int64(try Data(contentsOf: $0).count) }.reduce(0, +)
    let library = f.library()
    defer { library.finish() }
    library.open([f.root, sub], recursive: true)
    try await settle(library)
    #expect(library.storage.total.bytes == all)
    #expect(library.storage.total.count == 3)
    #expect(library.storage.folders[sub]?.bytes == pair)
    #expect(library.storage.folders[sub]?.count == 1)
    #expect(library.storage.folders[f.root]?.count == 3)
    library.pick(2, modifiers: .command)
    #expect(library.marked == [a, c])
    library.pick(1, modifiers: .shift)
    #expect(library.marked == [b, c])
    library.beginSelection(all: true)
    #expect(library.marked.count == 3)
    library.browse(library.folders[1])
    try await settle(library)
    #expect(library.marked.isEmpty)
    #expect(library.storage.total.bytes == all)
    #expect(library.photos.count == 1)
    library.discard(animate: false)
    try await settle(library)
    #expect(library.storage.total.bytes == all - pair)
    #expect(library.storage.bin.bytes == pair)
    #expect(library.storage.folders[sub]?.count == 0)
    #expect(library.storage.folders[f.root]?.count == 2)
    library.refresh()
    try await settle(library)
    #expect(library.discarded.count == 1)
    #expect(library.storage.bin.count == 1)
    library.restore(try #require(library.discarded.first))
    try await settle(library)
    #expect(library.storage.total.bytes == all)
    #expect(library.storage.bin.bytes == 0)
    #expect(library.storage.folders[sub]?.count == 1)
}

@Test @MainActor func permanentDeleteLifecycle() async throws {
    let f = try Fixture()
    defer { f.remove() }
    _ = try f.jpeg("a.jpg")
    _ = try f.jpeg("b.jpg")
    let library = f.library()
    library.open(f.root, recursive: false)
    try await settle(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    let address = PhotoAddress(formatted: "福建省厦门市思明区思明南路 422 号")
    let pointed = try #require(library.photos.last)
    try await library.setAddress(address, for: [pointed])
    #expect(library.address(for: pointed) == address)
    library.discard(animate: false)
    try await settle(library)
    library.discard(animate: false)
    try await settle(library)
    #expect(library.discarded.count == 2)
    #expect(library.photos.isEmpty)
    let binBytes = library.storage.bin.bytes

    library.toggleBin()
    #expect(library.inBin)
    let target = try #require(library.selected)
    #expect(target.name == pointed.name)
    #expect(library.address(for: target) == address)

    library.requestDeletePermanently()
    #expect(library.deleteCandidate == target)
    library.deletePermanently(target)
    try await settle(library)
    #expect(library.deleteCandidate == nil)
    #expect(library.discarded.count == 1)
    #expect(library.selected == library.discarded.first)
    #expect(!FileManager.default.fileExists(atPath: target.preview.path))
    #expect(library.address(for: target) == nil)
    #expect(library.storage.bin.count == 1)
    #expect(library.storage.bin.bytes < binBytes)

    library.finish()
    let reopened = f.library()
    defer { reopened.finish() }
    reopened.start(arguments: [])
    try await settle(reopened)
    while reopened.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    #expect(reopened.discarded.count == 1)
    #expect(reopened.discarded.first != target)
}

@Test func allExportFormats() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg", width: 3500, height: 2100)
    let raw = try f.copy("CanonRaw.cr2", as: "a.CR2")
    let pair = Photo(preview: jpg, raw: raw)
    let single = try Photo(preview: f.jpeg("b.jpg"))
    for format in PhotoExporter.Format.allCases {
        let folder = f.root.appending(path: format.rawValue, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let summary = await PhotoExporter.run([pair, single], format: format, destination: folder)
        #expect(summary.failures.isEmpty)
        #expect(summary.completed == (format == .raw ? 1 : 2))
        #expect(summary.missingRaw == (format.requiresRaw ? 1 : 0))
        let expected = switch format {
        case .raw: 1
        case .png, .jpeg, .heic, .tiff: 2
        default: 3
        }
        #expect(summary.files == expected)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == expected)
        if format.requiresRaw || format == .originals {
            #expect(try Data(contentsOf: folder.appending(path: "a.CR2")) == Data(contentsOf: raw))
        }
        if format == .png || format == .rawPNG {
            let source = try #require(CGImageSourceCreateWithURL(folder.appending(path: "a.png") as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.png")
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 3500 && image.height == 2100)
        }
    }
}

@Test func collisionAndFailedExport() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let folder = f.root.appending(path: "export", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let photo = try Photo(preview: f.jpeg("sample.jpg"), raw: f.copy("CanonRaw.cr2", as: "sample.cr2"))
    let existing = folder.appending(path: "sample.png")
    try Data([1,2,3]).write(to: existing)
    let success = await PhotoExporter.run([photo], format: .rawPNG, destination: folder)
    #expect(success.files == 2)
    #expect(try Data(contentsOf: existing) == Data([1,2,3]))
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "sample (2).cr2").path))
    #expect(FileManager.default.fileExists(atPath: folder.appending(path: "sample (2).png").path))
    let missing = Photo(preview: f.root.appending(path: "missing.jpg"), raw: photo.raw)
    let failure = await PhotoExporter.run([missing], format: .rawPNG, destination: folder)
    #expect(failure.failures.count == 1)
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 3)
}

@Test @MainActor func sharedFiltersAndNavigation() async throws {
    let f = try Fixture()
    defer { f.remove() }
    _ = try f.jpeg("1.jpg")
    let second = try f.jpeg("2.jpg")
    let third = try f.jpeg("3.jpg")
    _ = try PhotoMetadata.run(["-overwrite_original", "-Model=Test Camera", "-LensModel=Test Lens"],
                               files: [second, third])
    try f.store.write(["rating": "4"], to: Photo(preview: second))
    try f.store.write(["rating": "4"], to: Photo(preview: third))
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    while model.importing || model.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    model.filter = PhotoFilter(rating: 4, camera: "Test Camera", lens: "Test Lens", day: "2026-12-15")
    #expect(model.items.map(\.id) == [second, third])
    model.grid = true
    model.pick(1, modifiers: [])
    #expect(model.selected?.id == third)
    model.pick(0, modifiers: .shift)
    #expect(model.marked == [second, third])
    model.grid = false
    model.endSelection()
    model.discard(animate: true)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.selected?.id == third)
    #expect(model.deletion == 1)
    model.rate(1)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.items.isEmpty)
    model.filter = PhotoFilter()
    #expect(model.items.count == 2)
    #expect(model.issue == nil)
}

@Test func stageZoomTracksPinchAnchor() {
    let center = CGPoint(x: 500, y: 300)
    let firstAnchor = CGPoint(x: 200, y: 150)
    var zoom = StageZoom()
    let start = zoom
    zoom.magnify(from: start, anchor: firstAnchor, center: center, magnification: 2)
    #expect(zoom.scale == 2)
    #expect(zoom.offset == CGSize(width: 300, height: 150))

    func screenPoint(_ point: CGPoint, in zoom: StageZoom) -> CGPoint {
        CGPoint(x: center.x + zoom.scale * (point.x - center.x) + zoom.offset.width,
                y: center.y + zoom.scale * (point.y - center.y) + zoom.offset.height)
    }
    let first = screenPoint(firstAnchor, in: zoom)
    #expect(abs(first.x - firstAnchor.x) < 0.001)
    #expect(abs(first.y - firstAnchor.y) < 0.001)

    let secondAnchor = CGPoint(x: 700, y: 400)
    let prior = zoom
    zoom.magnify(from: prior, anchor: secondAnchor, center: center, magnification: 1.5)
    #expect(zoom.scale == 3)
    let pinned = CGPoint(x: center.x + (secondAnchor.x - center.x - prior.offset.width) / prior.scale,
                         y: center.y + (secondAnchor.y - center.y - prior.offset.height) / prior.scale)
    let before = screenPoint(pinned, in: prior)
    let after = screenPoint(pinned, in: zoom)
    #expect(abs(before.x - secondAnchor.x) < 0.001)
    #expect(abs(before.y - secondAnchor.y) < 0.001)
    #expect(abs(after.x - secondAnchor.x) < 0.001)
    #expect(abs(after.y - secondAnchor.y) < 0.001)

    var limited = zoom
    let largeStart = limited
    limited.magnify(from: largeStart, anchor: center, center: center, magnification: 100)
    #expect(limited.scale == StageZoom.maxScale)
    var minimum = limited
    let minimumStart = minimum
    minimum.magnify(from: minimumStart, anchor: firstAnchor, center: center, magnification: 0.01)
    #expect(minimum.scale == StageZoom.minScale && minimum.offset == .zero)

    var doubleTap = StageZoom()
    doubleTap.toggle(at: firstAnchor, center: center)
    #expect(doubleTap.scale == StageZoom.doubleTapScale)
    doubleTap.toggle(at: firstAnchor, center: center)
    #expect(doubleTap == StageZoom())
}

@Test func appearanceOptions() {
    #expect(AppAppearance.allCases == [.system, .light, .dark])
    #expect(AppAppearance.allCases.first == .system)
    #expect(AppAppearance.system.title == "跟随系统")
    #expect(AppAppearance.light.title == "浅色")
    #expect(AppAppearance.dark.title == "深色")
    #expect(AppAppearance.system.colorScheme == nil)
    #expect(AppAppearance.light.colorScheme == .light)
    #expect(AppAppearance.dark.colorScheme == .dark)
    #expect(AppAppearance.system.nativeAppearance == nil)
    #expect(AppAppearance.light.nativeAppearance?.name == .aqua)
    #expect(AppAppearance.dark.nativeAppearance?.name == .darkAqua)
}

@Test @MainActor func shareCleanupKeepsActiveExport() throws {
    let root = FileManager.default.temporaryDirectory
    let stale = root.appending(path: "SwiftCull-Share-\(UUID())", directoryHint: .isDirectory)
    let active = root.appending(path: "SwiftCull-Share-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: active, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: active) }
    ShareService.shared.cleanupStale(keeping: active)
    #expect(!FileManager.default.fileExists(atPath: stale.path))
    #expect(FileManager.default.fileExists(atPath: active.path))
}

@Test func orientedPNGAndCancellation() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("first.jpg", width: 1200, height: 800)
    let second = try f.jpeg("second.jpg")
    let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
    let rotated = f.root.appending(path: "rotated.jpg")
    let destination = try #require(CGImageDestinationCreateWithURL(rotated as CFURL, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImageFromSource(destination, source, 0, [kCGImagePropertyOrientation: 6] as CFDictionary)
    try #require(CGImageDestinationFinalize(destination))
    let result = await PhotoExporter.run([Photo(preview: rotated), Photo(preview: second)],
                                        format: .png, destination: f.root)
    #expect(result.files == 2)
    let output = f.root.appending(path: "rotated.png")
    let png = try #require(CGImageSourceCreateWithURL(output as CFURL, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
    #expect(image.width == 800 && image.height == 1200)
    let cancelled = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await PhotoExporter.run([Photo(preview: file)], format: .png, destination: f.root)
    }
    let report = await cancelled.value
    #expect(report.cancelled)
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "first.png").path))
}

@Test func addressModelAndFactory() throws {
    let mapAddress = try #require(MKAddress(fullAddress: "1 Apple Park Way, Cupertino, CA 95014", shortAddress: nil))
    let item = MKMapItem(location: CLLocation(latitude: 37.3349, longitude: -122.0090), address: mapAddress)
    item.name = "Apple Park"
    let map = try #require(PhotoAddressFactory.mapItem(item))
    #expect(map.name == "Apple Park")
    #expect(map.formatted == "1 Apple Park Way, Cupertino, CA 95014")
    #expect(map.latitude == 37.3349)
    #expect(map.longitude == -122.0090)
    #expect(map.coordinate != nil)

    let invalid = PhotoAddress(formatted: "测试地址", latitude: 120, longitude: 0)
    #expect(invalid.latitude == nil && invalid.longitude == nil)
    #expect(invalid.coordinate == nil)
}

@Test func addressMetadataWritesCatalogAndLeavesOriginalsUntouched() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let dng = try f.copy("DNG.dng", as: "a.dng")
    let photo = Photo(preview: jpg, raw: dng)
    let originalJPG = try Data(contentsOf: jpg)
    let originalRAW = try Data(contentsOf: dng)
    let address = PhotoAddress(name: "悉尼歌剧院", formatted: "悉尼歌剧院",
                               latitude: -33.8688, longitude: -151.2093)
    try f.store.write(CatalogEdit.address(address), to: photo)
    let value = try f.store.read(photo).applying()
    #expect(value.location == address.formatted)
    #expect(abs((value.latitude ?? 0) + 33.8688) < 0.00001)
    #expect(abs((value.longitude ?? 0) + 151.2093) < 0.00001)
    #expect(Preview(url: jpg, small: false).info?.embeddedAddress == nil)

    let plain = PhotoAddress(formatted: "福州三坊七巷")
    try f.store.write(CatalogEdit.address(plain), to: photo)
    let plainValue = try f.store.read(photo).applying()
    #expect(plainValue.location == plain.formatted)
    #expect(plainValue.latitude == nil && plainValue.longitude == nil)
    let plainPreview = try #require(Preview(url: jpg, small: false).info)
    #expect(plainPreview.embeddedAddress == nil && plainPreview.latitude == nil && plainPreview.longitude == nil)

    try f.store.write(CatalogEdit.address(nil), to: photo)
    let cleared = try f.store.read(photo).applying()
    #expect(cleared.location == nil && cleared.latitude == nil && cleared.longitude == nil)
    #expect(Preview(url: jpg, small: false).info?.embeddedAddress == nil)
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: dng) == originalRAW)
}

@Test func addressCatalogLeavesOriginalsUntouched() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("bad.jpg")
    let raw = f.root.appending(path: "bad.nef")
    try Data("not a RAW".utf8).write(to: raw)
    let photo = Photo(preview: jpg, raw: raw)
    let bytes = try photo.files.map { try Data(contentsOf: $0) }
    let address = PhotoAddress(formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    try f.store.write(CatalogEdit.address(address), to: photo)
    #expect(try photo.files.map { try Data(contentsOf: $0) } == bytes)
    #expect(try f.store.read(photo).applying().location == address.formatted)
    #expect(!SidecarStore.exists(for: jpg))
}

@Test @MainActor func libraryAddressWritesCatalogAndRefreshesPreview() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let dng = try f.copy("DNG.dng", as: "a.dng")
    let originalJPG = try Data(contentsOf: jpg)
    let originalRAW = try Data(contentsOf: dng)
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    let photo = try #require(library.selected)
    #expect(photo.files == [jpg, dng])
    let initial = try #require(await library.cache.load(photo.id))
    #expect(initial.info?.embeddedAddress == nil)

    let address = PhotoAddress(name: "厦门大学", formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    try await library.setAddress(address, for: [photo])
    #expect(library.address(for: photo)?.formatted == address.formatted)
    #expect(library.previewRevision == 1)
    #expect(library.storage.sizes[photo.id] == StorageIndex.size(of: photo))
    let value = try f.store.read(photo).applying()
    #expect(value.location == address.formatted)
    #expect(abs((value.latitude ?? 0) - 24.438) < 0.00001)
    #expect(abs((value.longitude ?? 0) - 118.096) < 0.00001)
    let refreshed = try #require(await library.cache.load(photo.id))
    #expect(refreshed.info?.embeddedAddress == nil)
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: dng) == originalRAW)

    try await library.setAddress(nil, for: [photo])
    #expect(library.address(for: photo) == nil)
    #expect(library.previewRevision == 2)
    let cleared = try f.store.read(photo).applying()
    #expect(cleared.location == nil && cleared.latitude == nil && cleared.longitude == nil)
    let clearedPreview = try #require(await library.cache.load(photo.id))
    #expect(clearedPreview.info?.embeddedAddress == nil)
    #expect(clearedPreview.info?.latitude == nil && clearedPreview.info?.longitude == nil)
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: dng) == originalRAW)
}

@Test func addressWorkspaceRoundTrip() throws {
    let f = try Fixture()
    defer { f.remove() }
    var workspace = Workspace()
    let photo = f.root.appending(path: "a.jpg")
    let address = PhotoAddress(name: "厦门大学", formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    workspace.addresses = [photo.path: address]
    try workspace.save(to: f.session)
    let restored = try Workspace.read(from: f.session)
    #expect(restored.addresses?[photo.path] == address)

}

@Test @MainActor func batchAddressLifecycle() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = try f.jpeg("a.jpg")
    let b = try f.jpeg("b.jpg")
    let c = try f.jpeg("c.jpg")
    let library = f.library()
    library.open(f.root, recursive: false)
    try await settle(library)
    library.beginSelection()
    library.pick(0, modifiers: .command)
    library.pick(2, modifiers: .command)
    #expect(library.addressTargets.map(\.id) == [a, c])

    library.requestAddress(for: library.addressTargets)
    let targets = try #require(library.addressRequest?.photos)
    #expect(targets.map(\.id) == [a, c])
    let address = PhotoAddress(name: "厦门大学", formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    try await library.setAddress(address, for: targets)
    #expect(library.address(for: Photo(preview: a)) == address)
    #expect(library.address(for: Photo(preview: b)) == nil)
    #expect(library.address(for: Photo(preview: c)) == address)

    library.endSelection()
    #expect(library.addressTargets.map(\.id) == [c])
    library.finish()

    let reopened = f.library()
    reopened.start(arguments: [])
    try await settle(reopened)
    #expect(reopened.address(for: Photo(preview: a)) == address)
    #expect(reopened.address(for: Photo(preview: b)) == nil)
    #expect(reopened.address(for: Photo(preview: c)) == address)
    try await reopened.setAddress(nil, for: [Photo(preview: a)])
    #expect(reopened.address(for: Photo(preview: a)) == nil)
    #expect(reopened.address(for: Photo(preview: c)) == address)
    reopened.finish()

    let remaining = try Workspace.read(from: f.session)
    #expect(remaining.addresses?.count == 1)
    #expect(remaining.addresses?[c.path] == address)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTCULL_NETWORK"] != nil))
@MainActor func addressSearchSuggestions() async throws {
    let search = AddressSearch()
    search.query = "Apple Park Cupertino"
    let deadline = ContinuousClock.now + .seconds(10)
    while search.suggestions.isEmpty && search.error == nil && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(100))
    }
    #expect(search.error == nil)
    #expect(!search.suggestions.isEmpty)
    #expect(search.suggestions.allSatisfy { !$0.formatted.isEmpty })
    let resolved = await search.resolve(query: "Apple Park Cupertino")
    #expect(resolved != nil)
    #expect(resolved?.coordinate != nil)
}

@Test func starComparisons() {
    for (comparison, expected) in [(PhotoFilter.Comparison.equal, [3]), (.atLeast, [3, 4, 5]),
                                   (.atMost, [0, 1, 2, 3]), (.different, [0, 1, 2, 4, 5])] {
        let filter = PhotoFilter(comparison: comparison, rating: 3)
        #expect((0...5).filter { filter.matches(nil, stars: $0) } == expected)
        #expect(!filter.matches(nil, stars: nil))
    }
    #expect(!PhotoFilter(comparison: .different).active)
}

@Test @MainActor func transformsAndExportSelection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let first = try f.jpeg("1.jpg")
    let original = try Data(contentsOf: first)
    _ = try f.jpeg("2.jpg")
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    while model.importing || model.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.exportPhotos.count == 2)
    model.pick(0, modifiers: .command)
    #expect(model.exportPhotos.map(\.id) == [first])
    let photo = try #require(model.selected)
    model.transformCurrent(.rotate)
    model.transformCurrent(.horizontal)
    #expect(model.transform(for: photo).orientation == .leftMirrored)
    model.transformCurrent(.vertical)
    #expect(model.transform(for: photo).orientation == .left)
    model.save()
    let saved = try Workspace.read(from: f.session)
    #expect(saved.transforms?[first.path] == model.transform(for: photo))
    let folder = f.root.appending(path: "export", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for format in [PhotoExporter.Format.jpeg, .png, .originals] {
        let report = await PhotoExporter.run(model.exportPhotos, format: format, destination: folder,
                                             transforms: saved.transforms ?? [:])
        #expect(report.completed == 1)
        let result = folder.appending(path: format == .png ? "1.png" : "1.jpg")
        let bytes = try Data(contentsOf: result)
        #expect(report.bytes == Int64(bytes.count))
        if format == .originals {
            #expect(bytes == original)
        } else {
            let image = try #require(Preview(url: result, small: false).image)
            #expect(image.width == 180 && image.height == 320)
        }
        try FileManager.default.removeItem(at: result)
    }
    #expect(try Data(contentsOf: first) == original)
    model.pick(0, modifiers: .command)
    #expect(!model.canExport)
    model.endSelection()
    model.discard(animate: false)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    let moved = try #require(model.discarded.first)
    #expect(model.transform(for: moved).orientation == .left)
    model.restore(moved)
    while model.busy { try await Task.sleep(for: .milliseconds(10)) }
    model.transformCurrent(.rotate)
    #expect(model.transform(for: photo) == PhotoTransform())
}

@Test @MainActor func folderListBinAndEmptyFilter() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let sub = f.root.appending(path: "other", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: false)
    _ = try f.jpeg("a.jpg")
    let other = try f.jpeg("other/b.jpg")
    let model = f.library()
    defer { model.finish() }
    model.open([f.root, sub], recursive: false)
    try await settle(model)
    model.discard(animate: false)
    try await settle(model)
    model.browse(model.folders[1])
    try await settle(model)
    #expect(model.selected?.id == other)
    #expect(model.discarded.isEmpty)
    #expect(model.storage.bin.count == 1)
    model.browseBin()
    try await settle(model)
    #expect(model.inBin && model.workspace.active == nil)
    #expect(model.selected?.name == "a.jpg")
    model.browse(nil)
    try await settle(model)
    #expect(!model.inBin && model.selected?.id == other)
    for grid in [false, true] {
        model.grid = grid
        model.filter = PhotoFilter(camera: "missing")
        #expect(model.selected == nil && model.grid == grid)
        #expect(!model.canRate && !model.canMove && !model.canExport)
        model.filter = PhotoFilter()
        #expect(model.selected?.id == other && model.grid == grid)
    }
}

@Test @MainActor func commandScrollZoomAcceptsOnlyDiscreteWheelEvents() throws {
    func zooms(_ unit: CGScrollEventUnit, flags: CGEventFlags) throws -> Bool {
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 1,
                                         wheel1: 5, wheel2: 0, wheel3: 0))
        event.flags = flags
        return try #require(NSEvent(cgEvent: event)).isCommandWheelZoom
    }
    #expect(try !zooms(.pixel, flags: .maskCommand))
    #expect(try zooms(.line, flags: .maskCommand))
    #expect(try !zooms(.line, flags: []))
}

@Test func stagePanAndWheelAnchor() {
    var zoom = StageZoom()
    let viewport = CGSize(width: 800, height: 600)
    zoom.pan(from: .zero, by: CGSize(width: 40, height: -20), viewport: viewport)
    let center = CGPoint(x: 400, y: 300)
    zoom.magnify(from: zoom, anchor: CGPoint(x: 440, y: 280), center: center, magnification: 2)
    #expect(zoom.offset == CGSize(width: 40, height: -20))
    zoom.pan(from: zoom.offset, by: CGSize(width: 5000, height: -5000), viewport: viewport)
    #expect(abs(zoom.offset.width) < viewport.width)
    #expect(abs(zoom.offset.height) < viewport.height)
    zoom.reset()
    #expect(zoom.offset == .zero)
}

@Test @MainActor func quickHintShowsOnceOnFirstPhotoPerLaunch() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<3 { _ = try f.jpeg("\(n).jpg") }
    let library = f.library()
    library.open(f.root, recursive: false)
    try await settle(library)
    let first = try #require(library.selected?.id)
    library.mode = .quick
    #expect(library.quickHintPhoto == first)
    library.select(1)
    #expect(library.quickHintPhoto == nil)
    library.select(0)
    #expect(library.quickHintPhoto == nil)
    library.mode = .preview
    library.mode = .quick
    #expect(library.quickHintPhoto == nil)
    library.finish()

    let reopened = f.library()
    defer { reopened.finish() }
    reopened.start(arguments: [])
    try await settle(reopened)
    reopened.mode = .quick
    #expect(reopened.quickHintPhoto != nil)
    #expect(reopened.quickHintPhoto == reopened.selected?.id)
}

@Test @MainActor func quickHintActivatesWhenStartingInQuickMode() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<2 { _ = try f.jpeg("\(n).jpg") }
    let library = f.library()
    defer { library.finish() }
    library.mode = .quick
    library.open(f.root, recursive: false)
    try await settle(library)
    #expect(library.mode == .quick)
    #expect(library.quickHintPhoto != nil)
    #expect(library.quickHintPhoto == library.selected?.id)
}

@Test @MainActor func quickDecisionRouting() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 1...3 { _ = try f.jpeg("\(i).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    // The merged preview page uses the card decision routing in single-photo mode.
    model.requestDecision(.discard, animate: true)
    #expect(model.decision == .discard)
    #expect(model.discarded.isEmpty)
    model.mode = .quick
    model.requestDecision(.discard, animate: true)
    #expect(model.decision == .discard)
    #expect(model.discarded.isEmpty)
    model.mode = .preview
    #expect(model.decision == nil)
    model.discard(animate: false)
    try await settle(model)
    #expect(model.discarded.count == 1)
    model.select(1)
    model.discard(animate: false)
    try await settle(model)
    #expect(model.quickFinished && !model.canMove)
    model.select(0)
    #expect(!model.quickFinished && model.canMove)
    model.toggleBin()
    #expect(!model.quick)
}

@Test func exportCompressionPreviewAndSizeLimit() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("image.jpg", width: 1600, height: 1000)
    let photo = Photo(preview: file)
    let folder = f.root.appending(path: "converted", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    for format in [PhotoExporter.Format.jpeg, .heic, .png, .tiff] {
        let options = ImageEncoder.Options(quality: 72, limitKB: format.lossy ? 150 : nil)
        let preview = try await ImageEncoder.compare(photo, transform: PhotoTransform(), format: format, options: options)
        #expect(preview.before.width == 1600 && preview.after.height == 1000)
        let result = await PhotoExporter.run([photo], format: format, destination: folder, options: options)
        #expect(result.completed == 1)
        #expect(abs(result.bytes - Int64(preview.bytes)) < 1024)
        if format.lossy { #expect(result.bytes <= 150_000) }
    }
    let scanned = try Catalog.scan(folder, recursive: false)
    #expect(scanned.photos.count == 4)
    let png = try #require(scanned.photos.first { $0.format == "PNG" })
    let converted = await PhotoExporter.run([png], format: .jpeg, destination: folder, options: .init(quality: 80))
    #expect(converted.files == 1)
    let failed = await PhotoExporter.run([photo], format: .jpeg, destination: folder, options: .init(limitKB: 1))
    #expect(failed.files == 0 && failed.failures.count == 1)
}

@Test @MainActor func virtualBinPreservesStateAcrossRestarts() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let pair = try Photo(preview: f.jpeg("old.jpg"), raw: f.copy("DNG.dng", as: "old.dng"))
    let xmp = SidecarStore.url(for: pair)
    let bytes = Data("old sidecar".utf8)
    try bytes.write(to: xmp)
    let fingerprints = pair.files.map(FileFingerprint.read)
    try f.store.write(["rating": "4"], to: pair)
    _ = try f.store.markDiscarded([pair])
    var workspace = Workspace()
    workspace.add([f.root], recursive: false)
    workspace.position.inBin = true
    workspace.position.discarded = pair.id
    var transform = PhotoTransform()
    transform.apply(.rotate)
    workspace.transforms = [pair.id.path: transform]
    try workspace.save(to: f.session)
    let library = f.library()
    library.start(arguments: [])
    try await settle(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    #expect(library.inBin && library.allPhotos.isEmpty)
    #expect(library.allDiscarded == [pair] && library.selected == pair)
    #expect(library.transform(for: pair) == transform && library.ratings[pair.id] == 4)
    #expect(library.workspace.position.discarded == pair.id)
    #expect(pair.files.map(FileFingerprint.read) == fingerprints)
    #expect(try Data(contentsOf: xmp) == bytes)
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".SwiftCull-Trash").path))
    library.finish()
    let next = f.library()
    defer { next.finish() }
    next.start(arguments: [])
    try await settle(next)
    #expect(next.allDiscarded == [pair] && next.allPhotos.isEmpty)
    next.beginSelection(all: true)
    next.undoDiscard()
    try await settle(next)
    #expect(next.allPhotos == [pair] && next.allDiscarded.isEmpty)
    #expect(try f.store.trashIndex().isEmpty)
    #expect(pair.files.map(FileFingerprint.read) == fingerprints)
    next.toggleBin()
    next.discard(animate: false)
    try await settle(next)
    #expect(next.allDiscarded == [pair])
    #expect(pair.files.map(FileFingerprint.read) == fingerprints)
    #expect(try Data(contentsOf: xmp) == bytes)
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".SwiftCull-Trash").path))
}

@Test func scanningIgnoresHiddenTrashDirectories() throws {
    let f = try Fixture()
    defer { f.remove() }
    let folder = f.root.appending(path: ".SwiftCull-Trash/123-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let hidden = folder.appending(path: "old.jpg")
    let bytes = Data("untouched".utf8)
    try bytes.write(to: hidden)
    let visible = try Photo(preview: f.jpeg("a.jpg"))
    let raw = try Photo(preview: f.copy("DNG.dng", as: "a.dng"))
    _ = try f.store.markDiscarded([raw], rawOnly: true)
    let catalog = try Catalog.scan([Workspace.Folder(url: f.root, recursive: true)], store: f.store)
    #expect(catalog.photos == [visible] && catalog.discarded == [raw])
    #expect(catalog.warnings.isEmpty && catalog.unavailable.isEmpty)
    #expect(try Data(contentsOf: hidden) == bytes)
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: "old.jpg").path))
    let result = try f.store.processTrash([raw], restoring: true, storage: catalog.storage)
    #expect(result.restored == [Photo(preview: visible.id, raw: raw.id)])
    #expect(try f.store.trashIndex().isEmpty)
}

@Test func virtualBinProtectsReplacementsAndSharedSidecars() throws {
    let f = try Fixture()
    defer { f.remove() }
    let original = try Photo(preview: f.jpeg("a.jpg"))
    let jpeg = try f.jpeg("b.jpg")
    let raw = try Photo(preview: f.copy("DNG.dng", as: "b.dng"))
    let xmp = SidecarStore.url(for: raw)
    try Data("shared".utf8).write(to: xmp)
    _ = try f.store.markDiscarded([original])
    _ = try f.store.markDiscarded([raw], rawOnly: true)
    let roots = [Workspace.Folder(url: f.root, recursive: false)]
    let catalog = try Catalog.scan(roots, store: f.store)
    #expect(catalog.photos == [Photo(preview: jpeg)])
    try Data("replacement".utf8).write(to: original.id, options: .atomic)
    let result = try f.store.processTrash(catalog.discarded, restoring: false, storage: catalog.storage)
    #expect(result.completed == [raw] && result.failures.count == 1)
    #expect(FileManager.default.fileExists(atPath: jpeg.path))
    #expect(try Data(contentsOf: xmp) == Data("shared".utf8))
    #expect(try Data(contentsOf: original.id) == Data("replacement".utf8))
    let refreshed = try Catalog.scan(roots, store: f.store)
    #expect(refreshed.photos.map(\.id) == [original.id, jpeg] && refreshed.discarded.isEmpty)
}

@Test func bulkVirtualRestoreKeepsOriginalOrderAndFolderCounts() throws {
    let f = try Fixture()
    defer { f.remove() }
    let roots = [Workspace.Folder(url: f.root, recursive: false)]
    for n in 0..<500 { try Data([1]).write(to: f.root.appending(path: "\(n).jpg")) }
    let original = try Catalog.scan(roots).photos
    _ = try f.store.markDiscarded(original)
    let hidden = try Catalog.scan(roots, store: f.store)
    #expect(hidden.allPhotos.isEmpty && hidden.discarded == original.reversed())
    let result = try f.store.processTrash(hidden.discarded, restoring: true, storage: hidden.storage)
    #expect(result.failures.isEmpty && result.restored == original)
    #expect(result.storage.total.count == 500 && result.storage.folders[f.root]?.bytes == 500)
    #expect(try f.store.trashIndex().isEmpty)
}

@Test @MainActor func recycleBinSelectionAndConfirmedTargets() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 0..<5 { _ = try f.jpeg("\(i).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    model.mode = .quick
    for _ in 0..<5 { model.discard(animate: false) }
    try await settle(model)
    model.toggleBin()
    let trash = model.items
    try #require(trash.count == 5)
    model.pick(1, modifiers: [])
    model.pick(3, modifiers: .shift)
    #expect(model.marked == Set(trash[1...3].map(\.id)))
    model.pick(2, modifiers: .command)
    #expect(model.marked == [trash[1].id, trash[3].id])
    model.restoreSelection()
    try await settle(model)
    #expect(model.items == [trash[0], trash[2], trash[4]])
    #expect(model.allPhotos.count == 2 && model.storage.bin.count == 3)
    #expect(!model.selecting && model.marked.isEmpty)
    model.beginSelection(all: true)
    #expect(model.marked.count == 3)
    model.pick(1, modifiers: .command)
    model.requestDeletePermanently()
    let confirmed = model.deleteCandidates
    #expect(confirmed == [trash[0], trash[4]])
    model.beginSelection(all: true)
    model.deletePermanently(confirmed)
    try await settle(model)
    #expect(model.items == [trash[2]])
    #expect(model.ledger.summary.deletedCount == 2)
    #expect(FileManager.default.fileExists(atPath: trash[2].id.path))
    #expect(model.deleteCandidates.isEmpty)
    model.restoreSelection()
    try await settle(model)
    #expect(model.discarded.isEmpty && model.allDiscarded.isEmpty)
    #expect(model.photos.count == 3 && model.allPhotos.count == 3)
}

@Test @MainActor func binMoveReusesPreviewsAndDoesNotRestartBackgroundWork() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 0..<3 { _ = try f.jpeg("\(i).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    let deadline = ContinuousClock.now + .seconds(20)
    while model.analyticsSnapshot == nil || model.cacheProgress != nil || model.readingRatings
            || model.searchIndexing || model.burstProgress != nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    model.grid = true
    let original = model.photos
    let first = try #require(original.first)
    let annotation = SearchAnnotation(text: "测试标签")
    model.mergeAnnotations([first.id: annotation])
    model.mergeSemanticVectors([first.id: [0.75, 0.25]])
    model.setBursts([BurstGroup(id: first.id, members: original)])
    let disk = model.cache.disk
    _ = await disk.load(first.id, kind: .previews)
    _ = await disk.load(first.id, kind: .thumbnails)
    disk.flush()
    let cache = model.cache
    let restarted = Mutex(false)
    withObservationTracking {
        _ = model.cacheProgress
        _ = model.scanProgress
        _ = model.analyticsProgress
        _ = model.burstProgress
        _ = model.searchProgress
        _ = model.metadataProgress
    } onChange: {
        restarted.withLock { $0 = true }
    }
    model.browse(model.folders[0])
    model.requestDecision(.discard, animate: true)
    #expect(model.deletion == 0 && model.photos.count == 2)
    try await settle(model)
    model.browseBin()
    let moved = try #require(model.selected)
    #expect(model.cache === cache)
    #expect(model.annotations[moved.id] == annotation)
    #expect(model.semanticVectors[moved.id] == [0.75, 0.25])
    #expect(await disk.missing([moved]).isEmpty)
    #expect(model.burstGroup(for: original[1])?.count == 2)
    model.restoreSelection()
    try await settle(model)
    model.browse(nil)
    #expect(model.photos == original)
    #expect(model.annotations[first.id] == annotation)
    #expect(model.semanticVectors[first.id] == [0.75, 0.25])
    #expect(model.burstGroup(for: first)?.count == 3)
    try await Task.sleep(for: .milliseconds(300))
    #expect(!restarted.withLock { $0 })
}

@Test @MainActor func relaunchLoadsBurstMembershipWithoutGeneratingMissingPreviews() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 0..<4 { _ = try f.jpeg("\(i).jpg") }
    let model = f.library()
    model.grid = true
    model.open(f.root, recursive: false)
    let deadline = ContinuousClock.now + .seconds(20)
    while model.importing || model.readingRatings || model.searchIndexing || model.burstProgress != nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let photos = model.photos
    try #require(photos.count == 4)
    model.setBursts([BurstGroup(id: photos[0].id, members: photos)])
    model.discard(photo: photos[1])
    try await settle(model)
    model.finish()
    _ = try await model.cache.clear([.previews])
    let next = f.library()
    defer { next.finish() }
    next.grid = true
    next.start(arguments: [])
    while next.importing || next.readingRatings || next.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(next.burstGroup(for: photos[0])?.count == 3)
    #expect(next.burstProgress == nil && next.analyticsProgress == nil)
    #expect(next.analyticsSnapshot != nil)
    next.toggleBin()
    next.restoreSelection()
    try await settle(next)
    #expect(next.burstGroup(for: photos[0])?.count == 4)
    #expect(await next.cache.disk.missing(next.photos).filter(\.preview).count == 4)
}

@Test @MainActor func bulkRestoreKeepsConflictsAndRestoresOtherPhotos() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = try f.jpeg("a.jpg")
    let b = try f.jpeg("b.jpg")
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    for photo in model.photos { model.discard(photo: photo) }
    try await settle(model)
    model.toggleBin()
    model.beginSelection(all: true)
    let existing = Data("existing".utf8)
    try existing.write(to: a)
    model.restoreSelection()
    while model.moving { try await Task.sleep(for: .milliseconds(10)) }
    #expect(try Data(contentsOf: a) == existing)
    #expect(model.photos.map(\.id) == [b])
    #expect(model.discarded.map(\.name) == ["a.jpg"])
    #expect(model.marked == Set(model.discarded.map(\.id)))
    #expect(model.issue != nil)
}

@Test @MainActor func toolbarEditsApplyToMultipleSelection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = try f.jpeg("a.jpg")
    let b = try f.jpeg("b.jpg")
    let c = try f.jpeg("c.jpg")
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    while model.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    model.beginSelection()
    model.pick(0, modifiers: .command)
    model.pick(2, modifiers: .command)
    #expect(model.editTargets.map(\.id) == [a, c])
    #expect(model.canEditSelection)
    model.rate(4)
    try await settle(model)
    #expect(model.ratings[a] == 4 && model.ratings[c] == 4 && (model.ratings[b] ?? 0) == 0)
    #expect(model.editRating == 4)
    model.transformCurrent(.rotate)
    model.transformCurrent(.horizontal)
    #expect(model.transform(for: Photo(preview: a)).orientation == .leftMirrored)
    #expect(model.transform(for: Photo(preview: c)).orientation == .leftMirrored)
    #expect(model.transform(for: Photo(preview: b)) == PhotoTransform())
    model.setLabel(.green, for: model.labelTargets)
    model.setFlag(.picked, for: model.flagTargets)
    try await settle(model)
    #expect(model.labels[a] == .green && model.labels[c] == .green && model.labels[b] == nil)
    #expect(model.flags[a] == .picked && model.flags[c] == .picked && model.flags[b] == nil)
    #expect(model.editLabel == .green && model.editFlag == .picked)
    model.endSelection()
    model.select(1)
    #expect(model.editTargets.map(\.id) == [b])
    #expect(model.editRating == 0)
    model.transformCurrent(.vertical)
    #expect(model.transform(for: Photo(preview: a)).orientation == .leftMirrored)
    #expect(model.transform(for: Photo(preview: b)).orientation == .downMirrored)
}

@Test @MainActor func previewAndExportLayoutsStayOnTheirPage() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for i in 0..<6 { _ = try f.jpeg("\(i).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    model.setBursts([])
    let original = model.photos
    for page in [Library.Mode.preview, .export] {
        model.mode = page
        model.grid = true
        model.select(2)
        model.compareSelection()
        #expect(model.mode == page && model.comparing && !model.grid)
        #expect(model.comparison?.photos.first == original[2])
        model.exitComparison()
        #expect(model.grid && model.selected == original[2])
        model.grid = false
        #expect(model.mode == page && model.selected == original[2])
        model.pick(1, modifiers: [])
        model.pick(3, modifiers: .shift)
        model.compareSelection()
        #expect(model.comparison?.photos == Array(original[1...3]))
        #expect(model.exportPhotos == Array(original[1...3]))
        model.grid = true
        #expect(model.mode == page && !model.comparing && model.marked.count == 3)
        model.endSelection()
    }
    model.requestDecision(.discard, animate: true)
    #expect(model.deletion == 0 && model.photos.count == 5)
    try await settle(model)
}

@Test @MainActor func quickSwipesCommitOnceAndOnlyForTheVisiblePhoto() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<6 { _ = try f.jpeg("\(n).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    let original = model.items
    try #require(original.count == 6)

    // A new swipe takes over while earlier file moves and animation callbacks are pending.
    for (i, action) in [Library.Decision.discard, .discard, .keep, .discard, .keep].enumerated() {
        #expect(model.selected == original[i])
        model.commitQuickDecision(action, for: original[i].id)
        model.commitQuickDecision(action, for: original[i].id)
        #expect(model.selected == original[i + 1])
    }
    model.commitQuickDecision(.keep, for: original[5].id)
    #expect(model.quickFinished)
    model.commitQuickDecision(.discard, for: original[5].id)
    try await settle(model)
    #expect(model.items == [original[2], original[4], original[5]])
    #expect(model.discarded.map(\.name) == ["3.jpg", "1.jpg", "0.jpg"])

    model.select(0)
    model.commitQuickDecision(.discard, for: original[5].id)
    model.grid = true
    model.commitQuickDecision(.discard, for: original[2].id)
    model.grid = false
    model.startComparison(model.items)
    model.commitQuickDecision(.discard, for: original[2].id)
    #expect(!model.moving)
    #expect(model.items == [original[2], original[4], original[5]])
}

@Test @MainActor func undoRestoresKeepAndPreviousNextNavigation() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    for number in 0..<4 { _ = try fixture.jpeg("\(number).jpg") }
    let library = fixture.library()
    defer { library.finish() }
    library.open(fixture.root, recursive: false)
    try await settle(library)
    let photos = library.items

    let delegate = AppDelegate()
    delegate.library = library
    let undo = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
                                            timestamp: 0, windowNumber: 0, context: nil,
                                            characters: "z", charactersIgnoringModifiers: "z",
                                            isARepeat: false, keyCode: 6))
    let menuChanged = Mutex(false)
    withObservationTracking {
        _ = library.canUndoBrowseAction
        _ = library.undoBrowseActionTitle
    } onChange: {
        menuChanged.withLock { $0 = true }
    }
    // Drag and trackpad swipes commit without a preceding menu request.
    library.commitQuickDecision(.keep, for: photos[0].id)
    #expect(menuChanged.withLock { $0 })
    #expect(library.canUndoBrowseAction)
    #expect(delegate.handleBrowserCommand(undo))
    #expect(library.selected == photos[0])
    #expect(!library.canUndoBrowseAction)

    library.select(3)
    #expect(library.history.cursor == 1)
    library.commitQuickDecision(.keep, for: photos[3].id)
    #expect(library.quickFinished)
    library.undoBrowseAction()
    #expect(!library.quickFinished)
    #expect(library.selected == photos[3])
    library.undoBrowseAction()
    #expect(library.selected == photos[0])
    let space = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                             timestamp: 0, windowNumber: 0, context: nil, characters: " ",
                                             charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
    #expect(delegate.handleBrowserCommand(space))
    #expect(library.decision == .keep)
    library.commitQuickDecision(.keep, for: photos[0].id)
    #expect(library.selected == photos[1])
    #expect(library.undoBrowseActionTitle == "撤销保留")
    library.undoBrowseAction()
    #expect(library.selected == photos[0])
    #expect(library.decision == nil)
    #expect(!library.canUndoBrowseAction)

    library.navigate(by: 1)
    #expect(library.selected == photos[1])
    #expect(library.undoBrowseActionTitle == "撤销下一张")
    library.navigate(by: 1)
    #expect(library.selected == photos[2])
    library.undoBrowseAction()
    #expect(library.selected == photos[1])
    library.undoBrowseAction()
    #expect(library.selected == photos[0])

    library.navigate(by: 1)
    library.navigate(by: -1)
    #expect(library.selected == photos[0])
    #expect(library.undoBrowseActionTitle == "撤销上一张")
    #expect(delegate.handleBrowserCommand(undo))
    #expect(library.selected == photos[1])
}

@Test @MainActor func historyJumpsAcrossEditsAndTrashInBothDirections() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    for number in 0..<6 { _ = try fixture.jpeg("\(number).jpg") }
    let library = fixture.library(autoAdvanceAfterMark: true)
    defer { library.finish() }
    library.open(fixture.root, recursive: false)
    try await settle(library)
    let photos = library.items
    try #require(photos.count == 6)
    library.commitQuickDecision(.keep, for: photos[0].id)
    library.rate(4)
    library.setFlag(.picked, for: library.flagTargets)
    library.discard(animate: false)
    library.navigate(by: 1)
    try await settle(library)
    #expect(library.selected == photos[5])
    #expect(library.history.cursor == 5)
    library.moveHistory(to: 0)
    #expect(!library.canRedoBrowseAction && !library.canUndoBrowseAction)
    library.moveHistory(to: 4)
    try await settle(library)
    #expect(library.history.cursor == 0)
    #expect(library.items == photos)
    #expect(library.selected == photos[0])
    #expect(library.flags[photos[2].id] == nil)
    #expect(library.ratings[photos[1].id] == 0)
    #expect(!library.canUndoBrowseAction && library.canRedoBrowseAction)
    library.moveHistory(to: 5)
    try await settle(library)
    #expect(library.history.cursor == 5)
    #expect(library.selected == photos[5])
    #expect(library.discarded == [photos[3]])
    #expect(library.flags[photos[2].id] == .picked)
    #expect(library.ratings[photos[1].id] == 4)
    library.moveHistory(to: 2)
    try await settle(library)
    #expect(library.selected == photos[2])
    #expect(library.flags[photos[2].id] == nil)
    library.navigate(by: -1)
    #expect(!library.canRedoBrowseAction)
    #expect(library.history.steps.count == 3)
}

@Test @MainActor func historyLimitAndRedoShortcut() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    for number in 0..<2 { _ = try fixture.jpeg("\(number).jpg") }
    let library = fixture.library()
    defer { library.finish() }
    library.open(fixture.root, recursive: false)
    try await settle(library)
    for i in 0..<101 { library.navigate(by: i.isMultiple(of: 2) ? 1 : -1) }
    #expect(library.history.steps.count == 100)
    library.moveHistory(to: 0)
    #expect(library.index == 1)
    let delegate = AppDelegate()
    delegate.library = library
    let redo = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift],
                                            timestamp: 0, windowNumber: 0, context: nil, characters: "Z",
                                            charactersIgnoringModifiers: "Z", isARepeat: false, keyCode: 6))
    #expect(delegate.handleBrowserCommand(redo))
    #expect(library.index == 0)
    #expect(library.history.cursor == 1)
    library.toggleBin()
    #expect(!library.canUndoBrowseAction && !library.canRedoBrowseAction)
}

@Test @MainActor func ratingAndFlaggingAdvanceWhenPreferenceIsEnabled() async throws {
    let fixture = try Fixture()
    defer { fixture.remove() }
    for number in 0..<3 { _ = try fixture.jpeg("\(number).jpg") }
    let library = fixture.library(autoAdvanceAfterMark: true)
    defer { library.finish() }
    library.open(fixture.root, recursive: false)
    try await settle(library)
    let photos = library.items

    library.rate(4)
    #expect(library.selected == photos[1])
    library.setFlag(.picked, for: library.flagTargets)
    #expect(library.selected == photos[2])

    library.autoAdvanceAfterMark = false
    library.rate(2)
    #expect(library.selected == photos[2])
}

@Test @MainActor func quickRatingsAndRemovalKeepTheNextPhotoEditable() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<6 { _ = try f.jpeg("\(n).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    let deadline = ContinuousClock.now + .seconds(10)
    while model.readingRatings || model.searchIndexing || model.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    let original = model.items
    let generation = model.smartFolderGeneration
    model.rate(5, for: original[4])
    model.rate(5, for: original[2])
    model.rate(5)
    #expect(model.smartFolderSets[.fiveStar] == [original[0], original[2], original[4]])
    #expect(model.smartFolderGeneration == generation)
    #expect(model.canMove)
    model.commitQuickDecision(.discard, for: original[0].id)
    #expect(model.moving && model.canEditSelection && model.canMove)
    #expect(!model.canRate(original[0]) && !model.canDiscard(original[0]))
    model.rate(4)
    model.commitQuickDecision(.discard, for: original[1].id)
    model.rate(3)
    #expect(model.selected == original[2] && model.editRating == 3)
    try await settle(model)
    #expect(model.smartFolderSets[.fourPlus] == [original[4]])
    #expect(model.smartFolderSets[.unrated] == [original[3], original[5]])
    #expect(model.discarded.map { model.ratings[$0.id] } == [4, 5])
    model.undoDiscard()
    try await settle(model)
    #expect(model.discarded.count == 1 && model.ratings[original[1].id] == 4)
    model.toggleBin()
    model.beginSelection(all: true)
    model.undoDiscard()
    try await settle(model)
    #expect(model.allPhotos == original && model.storage.bin.count == 0)
    #expect(try f.store.read(original[0]).applying().rating == 5)
}

@Test @MainActor func binUndoUsesOnlyMarkedResultsAndIgnoresRepeatedCommands() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<4 { _ = try f.jpeg("\(n).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    let original = model.items
    model.rate(5, for: original[1])
    for _ in original { model.discard(animate: false) }
    try await settle(model)
    model.toggleBin()
    model.showFilmstrip = false
    model.grid = false
    model.beginSelection()
    #expect(!model.canUndoDiscard)
    model.undoDiscard()
    #expect(!model.moving)
    let bin = model.discarded
    model.filter = PhotoFilter(rating: 5)
    try await settle(model)
    try #require(model.items.count == 1)
    model.beginSelection(all: true)
    #expect(model.marked == [bin[2].id])
    model.marked.insert(bin[0].id)
    model.undoDiscard()
    #expect(!model.canUndoDiscard && !model.canSelectAll)
    model.undoDiscard()
    try await settle(model)
    #expect(model.allPhotos == [original[1]])
    model.filter = PhotoFilter()
    model.grid = true
    model.beginSelection(all: true)
    #expect(model.marked.count == 3)
    model.undoDiscard()
    try await settle(model)
    #expect(model.discarded.isEmpty && model.allDiscarded.isEmpty && !model.selecting)
    #expect(Set(model.allPhotos) == Set(original))
    #expect(original.allSatisfy { FileManager.default.fileExists(atPath: $0.id.path) })
}

@Test @MainActor func rapidRemovalAndRollback() async throws {
    let f = try Fixture()
    defer { f.remove() }
    for n in 0..<7 { _ = try f.jpeg("\(n).jpg") }
    let model = f.library()
    defer { model.finish() }
    model.open(f.root, recursive: false)
    try await settle(model)
    let original = model.items
    model.grid = true
    for n in 0..<4 {
        #expect(model.selected == original[n])
        model.requestDecision(.discard, animate: true)
    }
    #expect(model.items == Array(original.dropFirst(4)))
    try await settle(model)
    #expect(model.discarded.count == 4)
    #expect(model.storage.total.count == 3)
    let remaining = model.items
    try FileManager.default.moveItem(at: remaining[0].id, to: f.root.appending(path: "unavailable.tmp"))
    model.discard(animate: false)
    model.discard(animate: false)
    while model.moving { try await Task.sleep(for: .milliseconds(10)) }
    #expect(model.issue != nil)
    #expect(model.items == remaining)
    #expect(model.discarded.count == 4)
    #expect(FileManager.default.fileExists(atPath: remaining[1].id.path))
}

@Test func watermarkPlacementAlphaAndPresets() throws {
    let f = try Fixture()
    defer { f.remove() }
    let context = CIContext()
    let extent = CGRect(x: 0, y: 0, width: 600, height: 400)
    let base = CIImage(color: .black).cropped(to: extent)
    let logo = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 0.5))
        .cropped(to: CGRect(x: 0, y: 0, width: 40, height: 20))
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let png = try #require(context.pngRepresentation(of: logo, format: .RGBA8, colorSpace: space))
    var mark = Watermark(kind: .png, png: png, width: 20)
    for position in 0..<9 {
        mark.position = position
        let frame = mark.frame(in: extent, aspect: 2)
        #expect(frame.width == 120 && frame.height == 60)
        #expect(frame.midX == [72.0, 300, 528][position % 3])
        #expect(frame.midY == [358.0, 200, 42][position / 3])
        let output = try mark.applying(to: base, context: context)
        var pixel = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &pixel, rowBytes: 4,
                       bounds: CGRect(x: frame.midX, y: frame.midY, width: 1, height: 1), format: .RGBA8, colorSpace: space)
        #expect(pixel[0] > 100 && pixel[0] < 240 && pixel[3] == 255)
    }
    let store = WatermarkPresets(file: f.root.appending(path: "presets.plist"))
    try store.save(["Logo": mark])
    #expect(try store.read()["Logo"] == mark)
    #expect(throws: FileIssue.self) { try Watermark.decode(Data([1, 2, 3])) }
}

@Test func adaptiveTextWatermarkAndExport() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let context = CIContext()
    let extent = CGRect(x: 0, y: 0, width: 600, height: 400)
    let mark = Watermark(kind: .text, text: "摄影 2026", shadow: true, position: 4, width: 50)
    for dark in [true, false] {
        let base = CIImage(color: dark ? .black : .white).cropped(to: extent)
        let output = try mark.applying(to: base, context: context)
        let rect = CGRect(x: 150, y: 150, width: 300, height: 100)
        var pixels = [UInt8](repeating: 0, count: 300 * 100 * 4)
        context.render(output, toBitmap: &pixels, rowBytes: 1200, bounds: rect, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        #expect(stride(from: 0, to: pixels.count, by: 4).contains { dark ? pixels[$0] > 230 : pixels[$0] < 25 })
    }
    let photo = try Photo(preview: f.jpeg("sample.jpg"))
    let original = try Data(contentsOf: photo.id)
    let options = ImageEncoder.Options(watermark: mark)
    let pair = try await ImageEncoder.compare(photo, transform: .init(), format: .png, options: options)
    let report = await PhotoExporter.run([photo], format: .png, destination: f.root, options: options)
    #expect(report.completed == 1 && report.bytes == pair.bytes)
    #expect(try Data(contentsOf: photo.id) == original)
}

@Test func fileNamingRuleRenderAndSanitize() throws {
    let metadata = FileNaming.Metadata(capture: PhotoFilter.Capture(camera: "Canon EOS R5", lens: "RF 24-70mm",
                                                                   day: "2026-12-15", taken: "2026:12:15 09:08:07"))
    var naming = FileNaming(enabled: true, pattern: "{YYYY}{MM}{DD}_{相机型号}_{镜头}_{4位序号}")
    let stem = naming.stem(original: "IMG_0001", metadata: metadata, sequence: 7)
    #expect(stem == "20261215_Canon EOS R5_RF 24-70mm_0007")
    let file = URL(filePath: "/tmp/IMG_0001.CR3")
    #expect(naming.filename(for: file, metadata: metadata, sequence: 3) == "20261215_Canon EOS R5_RF 24-70mm_0003.CR3")
    naming.pattern = "{YYYY}/{MM}:{DD}_{相机型号}_{序号}"
    let sanitized = naming.stem(original: "IMG_0001", metadata: metadata, sequence: 1)
    #expect(!sanitized.contains("/") && !sanitized.contains(":") && sanitized.contains("_1"))
    naming.enabled = false
    #expect(naming.stem(original: "IMG_0001", metadata: metadata, sequence: 1) == "IMG_0001")
    let missing = FileNaming.Metadata(capture: PhotoFilter.Capture(camera: "", lens: "", day: ""))
    naming.enabled = true
    naming.pattern = FileNaming.defaultPattern
    let fallback = naming.stem(original: "IMG_0001", metadata: missing, sequence: 2)
    #expect(fallback == "00000000_未知相机_未知镜头_0002")
}

@Test @MainActor func exportDefaultQualityAndBatchNaming() async throws {
    let f = try Fixture()
    defer { f.remove() }
    #expect(ExportOptions().quality == 92)
    #expect(ImageEncoder.Options().quality == 92)

    let first = try Photo(preview: f.jpeg("first.jpg"), raw: f.copy("DNG.dng", as: "first.dng"))
    let second = try Photo(preview: f.jpeg("second.jpg"))
    let metadata: [URL: PhotoFilter.Capture] = [
        first.id: PhotoFilter.Capture(camera: "Nikon Z8", lens: "NIKKOR Z 24-70mm", day: "2026-12-15",
                                      taken: "2026:12:15 10:30:00"),
        second.id: PhotoFilter.Capture(camera: "Sony A7R V", lens: "FE 70-200mm", day: "2026-12-16",
                                       taken: "2026:12:16 11:45:00")
    ]
    let folder = f.root.appending(path: "named", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let naming = FileNaming(enabled: true, pattern: FileNaming.defaultPattern)
    let report = await PhotoExporter.run([first, second], format: .rawJPEG, destination: folder,
                                         options: .init(quality: 92), naming: naming, captures: metadata)
    #expect(report.completed == 2 && report.failures.isEmpty)
    #expect(report.files == 3)
    for name in ["20261215_Nikon Z8_NIKKOR Z 24-70mm_0001.dng",
                 "20261215_Nikon Z8_NIKKOR Z 24-70mm_0001.jpg",
                 "20261216_Sony A7R V_FE 70-200mm_0002.jpg"] {
        #expect(FileManager.default.fileExists(atPath: folder.appending(path: name).path), "Missing \(name)")
    }
    #expect(try Data(contentsOf: folder.appending(path: "20261215_Nikon Z8_NIKKOR Z 24-70mm_0001.dng"))
        == Data(contentsOf: try #require(first.raw)))
}

@Test func watermarkLogWidthPlaceholderAndOverlayGuard() async throws {
    #expect(Watermark.maxWidth == 50)
    #expect(abs(Watermark.sliderPosition(for: 20) - log(20) / log(50)) < 0.0001)
    for position in stride(from: 0.0, through: 1.0, by: 0.1) {
        let width = Watermark.width(forSliderPosition: position)
        #expect(width >= 1 && width <= 50)
        #expect(abs(Watermark.sliderPosition(for: width) - position) < 0.0001)
    }
    #expect(Watermark.sliderPosition(for: 5) - Watermark.sliderPosition(for: 1)
            > Watermark.sliderPosition(for: 49) - Watermark.sliderPosition(for: 45))

    let context = CIContext()
    let base = CIImage(color: .black).cropped(to: CGRect(x: 0, y: 0, width: 600, height: 400))
    let emptyText = Watermark(kind: .text, text: "  ", width: 50)
    #expect(try emptyText.applying(to: base, context: context) === base)
    let emptyPNG = Watermark(kind: .png, png: nil)
    #expect(try emptyPNG.applying(to: base, context: context) === base)
    #expect(emptyText.frame(in: base.extent, aspect: 1.5).width == 300)

    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("placeholder.jpg"))
    let pair = try await ImageEncoder.compare(photo, transform: .init(), format: .png,
                                              options: .init(watermark: emptyText))
    #expect(pair.after.width == 320 && pair.after.height == 180)

    let missing = try f.jpeg("missing-params.jpg")
    _ = try PhotoMetadata.run(["-overwrite_original", "-FNumber="], files: [missing])
    let info = try #require(Preview(url: missing, small: false).info)
    #expect(info.overlayParameters.isEmpty)
    #expect(!info.aperture.isEmpty)
}

@Test @MainActor func incrementalCardCopySkipsPreviouslyCopiedFiles() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    _ = try f.jpeg("card/a.jpg")
    _ = try f.copy("DNG.dng", as: "card/a.dng")
    _ = try f.jpeg("card/b.jpg")
    let ledgerURL = f.root.appending(path: "CardLedger.json")
    let deadline = ContinuousClock.now + .seconds(15)

    let first = CardTransfer(ledgerFile: ledgerURL, historyURL: f.cardHistory)
    first.scan(card)
    while first.progress != nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(first.onlyNew && first.matches.count == 2)
    first.copy(to: target)
    while first.copying {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(first.result?.contains("拷卡结束") == true)
    #expect(FileManager.default.fileExists(atPath: ledgerURL.path))
    let ledger = CardLedger.read(from: ledgerURL)
    #expect(ledger.count == 3)

    _ = try f.jpeg("card/c.jpg")
    let second = CardTransfer(ledgerFile: ledgerURL, historyURL: f.cardHistory)
    second.scan(card)
    while second.progress != nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(second.onlyNew)
    #expect(second.matches.map(\.name) == ["c.jpg"])
    #expect(second.skippedCopied == 2)
    second.onlyNew = false
    #expect(second.matches.count == 3)
    #expect(second.skippedCopied == 0)
}

@Test @MainActor func shareRecordsSuccessOnlyOnceAndCleansUpCancellation() throws {
    let f = try Fixture()
    defer { f.remove() }
    let sharer = ShareService()
    let cancelled = NSSharingService(title: "Cancel", image: NSImage(), alternateImage: nil) {}
    let completed = NSSharingService(title: "Complete", image: NSImage(), alternateImage: nil) {}
    var count = 0
    let first = f.root.appending(path: "cancelled", directoryHint: .isDirectory)
    let second = f.root.appending(path: "completed", directoryHint: .isDirectory)
    for folder in [first, second] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    }
    sharer.track(cancelled, cleanup: first) { count += 1 }
    sharer.sharingService(cancelled, didFailToShareItems: [], error: CocoaError(.userCancelled))
    #expect(!FileManager.default.fileExists(atPath: first.path))
    sharer.track(completed, cleanup: second) { count += 1 }
    sharer.sharingService(cancelled, didShareItems: [])
    #expect(count == 0)
    #expect(FileManager.default.fileExists(atPath: second.path))
    sharer.sharingService(completed, didShareItems: [])
    sharer.sharingService(completed, didShareItems: [])
    #expect(count == 1)
    #expect(!FileManager.default.fileExists(atPath: second.path))
}

@Test func staleLightroomReplyKeepsNewerRating() throws {
    var current = CatalogEdit(values: ["rating": "5"], pending: ["rating"])
    let sent = CatalogEdit(values: ["rating": "1"], pending: ["rating"])
    current.receive(["rating": "1", "pick": "1"], sent: sent)
    #expect(current.applying().rating == 5 && current.applying().flag == .picked)
    #expect(current.pending == ["rating"])
}

@Test @MainActor func concurrentMetadataEditsPreserveAllFieldsAndBlockMoves() async throws {
    let f = try Fixture()
    defer { f.remove() }
    _ = try f.jpeg("a.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    let photo = try #require(library.selected)
    library.setLabel(.red, for: photo)
    #expect(!library.canDiscard(photo))
    #expect(!library.canCleanupRAW)
    library.setFlag(.picked, for: photo)
    library.rate(4, for: photo)
    library.discard(photo: photo)
    try await settle(library)
    #expect(library.canDiscard(photo))
    let metadata = try f.store.read(photo).applying()
    #expect(metadata.rating == 4)
    #expect(metadata.colorLabel == .red)
    #expect(metadata.flag == .picked)

    #expect(!SidecarStore.exists(for: photo.preview))
    try FileManager.default.moveItem(at: photo.preview, to: f.root.appending(path: "gone.jpg"))
    library.setFlag(.rejected, for: photo)
    #expect(!library.canDiscard(photo))
    let deadline = ContinuousClock.now + .seconds(10)
    while library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue != nil)
    #expect(library.flags[photo.id] == .picked)
}

@Test @MainActor func batchEditsRollbackOnlyMissingPhotos() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let first = try f.jpeg("a.jpg")
    let second = try f.jpeg("b.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    let deadline = ContinuousClock.now + .seconds(20)
    while library.readingRatings {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    try FileManager.default.moveItem(at: second, to: f.root.appending(path: "gone.jpg"))
    library.beginSelection(all: true)
    library.rate(4)
    library.setLabel(.blue, for: library.editTargets)
    library.setFlag(.picked, for: library.editTargets)
    #expect(!library.canDiscard(Photo(preview: first)))
    while library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue != nil)
    #expect(library.ratings[first] == 4 && library.ratings[second] == 0)
    #expect(library.labels[first] == .blue && library.labels[second] == nil)
    #expect(library.flags[first] == .picked && library.flags[second] == nil)
    let saved = try f.store.read(Photo(preview: first)).applying()
    #expect(saved.rating == 4 && saved.flag == .picked && saved.colorLabel == .blue)
}

@Test @MainActor func cancelledThumbnailConsumersDoNotDropSharedDecode() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("shared.jpg", width: 1024, height: 768)
    let disk = DiskCache(root: f.cacheRoot)
    defer { disk.flush() }
    let requests = (0..<40).map { _ in Task { await disk.load(file, kind: .thumbnails) } }
    await Task.yield()
    for request in requests.dropLast() { request.cancel() }
    for request in requests.dropLast() { _ = await request.value }
    let ready = await requests.last?.value
    #expect(ready?.image?.width == 220)
    disk.flush()
    let missing = await disk.missing([Photo(preview: file)], includePreviews: false)
    #expect(missing.isEmpty)
}

@Test @MainActor func cleanupRAWKeepsJPEGAndRestoresCompanion() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpeg = try f.jpeg("a.jpg")
    let raw = try f.copy("DNG.dng", as: "a.dng")
    _ = try f.jpeg("single.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    #expect(library.photos.count == 2)
    let paired = try #require(library.photos.first { $0.raw != nil })
    let rawSize = StorageIndex.size(of: Photo(preview: raw))
    let beforeTotal = library.storage.total.bytes
    #expect(library.lowStarRAWTargets(0).count == 1)
    library.filter.rating = 0
    #expect(library.filteredRAWTargets.count == 1)
    library.filter = PhotoFilter()

    library.cleanupRAW([paired, paired])
    try await settle(library)
    #expect(FileManager.default.fileExists(atPath: jpeg.path))
    #expect(FileManager.default.fileExists(atPath: raw.path))
    #expect(library.photos.count == 2)
    #expect(library.photos.first { $0.id == jpeg }?.raw == nil)
    #expect(library.storage.kept[jpeg]?.raw == nil)
    #expect(library.lowStarRAWTargets(0).isEmpty)
    #expect(library.discarded.count == 1)
    let discarded = try #require(library.discarded.first)
    #expect(discarded.id == raw)
    #expect(!FileManager.default.fileExists(atPath: f.root.appending(path: ".SwiftCull-Trash").path))
    #expect(library.storage.bin.count == 1)
    #expect(library.allPhotos == library.photos)
    #expect(library.allDiscarded == library.discarded)
    #expect(library.storage.bin.bytes == rawSize)
    #expect(library.storage.total.bytes == beforeTotal - rawSize)

    library.restore(discarded)
    try await settle(library)
    #expect(FileManager.default.fileExists(atPath: raw.path))
    #expect(library.discarded.isEmpty)
    #expect(library.photos.first { $0.id == jpeg }?.raw == raw)
    #expect(library.storage.kept[jpeg]?.raw == raw)
    #expect(library.lowStarRAWTargets(0).count == 1)
    #expect(library.allPhotos == library.photos)
    #expect(library.allDiscarded.isEmpty)
    #expect(library.storage.total.bytes == beforeTotal)
    #expect(library.storage.bin.bytes == 0)
}

@Test func catalogMetadataWritesLeaveOriginalsUntouched() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let raw = try f.copy("DNG.dng", as: "a.dng")
    let photo = Photo(preview: jpg, raw: raw)
    let originalJPG = try Data(contentsOf: jpg)
    let originalRAW = try Data(contentsOf: raw)
    let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")
    #expect(!FileManager.default.fileExists(atPath: sidecar.path))

    try f.store.write(["rating": "4", "label": "Blue"], to: photo)
    let address = PhotoAddress(formatted: "厦门大学", latitude: 24.438, longitude: 118.096)
    try f.store.write(CatalogEdit.address(address), to: photo)
    let saved = try f.store.read(photo).applying()
    #expect(saved.rating == 4 && saved.colorLabel == .blue && saved.address == address)
    try f.store.write(CatalogEdit.address(nil), to: photo)
    let cleared = try f.store.read(photo).applying()
    #expect(cleared.address == nil && cleared.latitude == nil && cleared.longitude == nil)
    #expect(cleared.colorLabel == .blue)
    try f.store.write(["label": ""], to: photo)
    let final = try f.store.read(photo).applying()
    #expect(final.colorLabel == nil && final.rating == 4)
    #expect(!FileManager.default.fileExists(atPath: sidecar.path))
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: raw) == originalRAW)
}

@Test @MainActor func libraryIgnoresLegacySidecarMetadata() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let raw = try f.copy("DNG.dng", as: "a.dng")
    let originalJPG = try Data(contentsOf: jpg)
    let originalRAW = try Data(contentsOf: raw)
    let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")
    _ = try PhotoMetadata.run([
        "-overwrite_original", "-XMP-xmp:Rating=3", "-XMP-xmp:Label=Green",
        "-XMP-xmpDM:pick=-1",
        "-XMP-iptcCore:Location=测试地址", "-XMP-exif:GPSLatitude=24.438",
        "-XMP-exif:GPSLongitude=118.096"
    ], files: [sidecar])
    let originalSidecar = try Data(contentsOf: sidecar)
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    while library.readingRatings { try await Task.sleep(for: .milliseconds(10)) }
    #expect((library.ratings[jpg] ?? 0) == 0)
    #expect(library.labels[jpg] == nil)
    #expect(library.flags[jpg] == nil)
    let photo = try #require(library.photos.first)
    #expect(library.address(for: photo) == nil)
    #expect(library.coordinate(for: photo) == nil)
    #expect(try Data(contentsOf: sidecar) == originalSidecar)
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: raw) == originalRAW)
}

@Test func catalogUsesLightroomCompatibleFlagsAndLabels() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("standard.jpg")
    let raw = try f.copy("DNG.dng", as: "standard.dng")
    let photo = Photo(preview: jpg, raw: raw)
    let originalJPG = try Data(contentsOf: jpg)
    let originalRAW = try Data(contentsOf: raw)
    let sidecar = raw.deletingPathExtension().appendingPathExtension("xmp")

    try f.store.write(["rating": "3", "label": "Purple"], to: photo)
    for flag in [PhotoFlag.picked, .rejected, .unflagged] {
        try f.store.write(["pick": String(flag.rawValue)], to: photo)
        let saved = try f.store.read(photo).applying()
        #expect(saved.flag == flag && saved.rating == 3 && saved.colorLabel == .purple)
    }
    #expect(!FileManager.default.fileExists(atPath: sidecar.path))
    #expect(try Data(contentsOf: jpg) == originalJPG)
    #expect(try Data(contentsOf: raw) == originalRAW)
}

@Test @MainActor func colorLabelLightroomShortcutsAndToggle() async throws {
    #expect(PhotoColorLabel.shortcutOrder.map(\.shortcutKey) == ["6", "7", "8", "9"])
    #expect(PhotoColorLabel.shortcutOrder == [.red, .yellow, .green, .blue])
    #expect(PhotoColorLabel.purple.shortcutKey == nil)

    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("shortcut.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    let photo = try #require(library.photos.first)
    #expect(library.selected?.id == jpg)

    library.toggleLabel(.red)
    #expect(library.labels[jpg] == .red)
    try await settle(library)
    #expect(try f.store.read(photo).applying().colorLabel == .red)

    library.toggleLabel(.yellow)
    #expect(library.labels[jpg] == .yellow)
    try await settle(library)
    #expect(try f.store.read(photo).applying().colorLabel == .yellow)

    library.toggleLabel(.yellow)
    #expect(library.labels[jpg] == nil)
    try await settle(library)
    #expect(try f.store.read(photo).values["label"] == "")
    #expect(!SidecarStore.exists(for: photo.preview))
}

@Test func addressBatchWritePreservesOtherFieldsAndReportsPartialFailure() throws {
    let f = try Fixture()
    defer { f.remove() }
    var photos: [Photo] = []
    var originals: [URL: Data] = [:]
    for index in 0..<20 {
        let url = try f.jpeg("batch-\(index).jpg")
        photos.append(Photo(preview: url))
        originals[url] = try Data(contentsOf: url)
    }
    try f.store.write(["rating": "4"], to: photos[0])
    let bad = photos[19]
    try FileManager.default.removeItem(at: bad.preview)

    let address = PhotoAddress(name: "厦门大学", formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    let clock = ContinuousClock()
    let start = clock.now
    let failures = f.store.writeBatch(photos.map { ($0, CatalogEdit.address(address)) })
    print("20-photo batch address write:", start.duration(to: clock.now))

    #expect(failures.count == 1 && failures.first?.index == 19)
    #expect(try f.store.load().count == 19)
    for photo in photos.dropLast() {
        let meta = try f.store.read(photo).applying()
        #expect(meta.location == address.formatted)
        #expect(abs((meta.latitude ?? 0) - 24.438) < 0.00001)
        #expect(abs((meta.longitude ?? 0) - 118.096) < 0.00001)
        #expect(try Data(contentsOf: photo.preview) == originals[photo.preview])
    }
    let firstMeta = try f.store.read(photos[0]).applying()
    #expect(firstMeta.rating == 4 && firstMeta.location == address.formatted)
    #expect(throws: (any Error).self) { try f.store.read(bad) }
}

@Test func insertedDevicesOnlyReportNewIDs() {
    let volume = CardTransfer.Device(id: "volume:/Volumes/CARD", name: "CARD", kind: .volume,
                                     volume: URL(filePath: "/Volumes/CARD", directoryHint: .isDirectory),
                                     cameraID: nil)
    let camera = CardTransfer.Device(id: "camera:cam", name: "USB 相机", kind: .camera,
                                     volume: nil, cameraID: "cam")
    #expect(CardTransfer.newDevices(previous: nil, current: [volume, camera]).isEmpty)
    #expect(CardTransfer.newDevices(previous: [volume.id], current: [volume, camera]).map(\.id) == [camera.id])
    #expect(CardTransfer.newDevices(previous: [volume.id, camera.id], current: [camera]).isEmpty)
}

@Test func fileHashDetectsChanges() throws {
    let f = try Fixture()
    defer { f.remove() }
    let a = try f.jpeg("a.jpg")
    let b = f.root.appending(path: "b.jpg")
    try FileManager.default.copyItem(at: a, to: b)
    let original = try FileHash.sha256(a)
    #expect(try FileHash.sha256(b) == original)
    let handle = try FileHandle(forWritingTo: b)
    try handle.seekToEnd()
    try handle.write(contentsOf: Data([0]))
    try handle.close()
    #expect(try FileHash.sha256(b) != original)
}

@MainActor
private func waitForScan(_ transfer: CardTransfer, count: Int) async throws {
    let deadline = ContinuousClock.now + .seconds(15)
    while (transfer.progress != nil || transfer.matches.count != count) {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@MainActor
private func waitForCopy(_ transfer: CardTransfer) async throws {
    let deadline = ContinuousClock.now + .seconds(20)
    while transfer.copying {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Test @MainActor func cardHashVerificationIncrementalAndDuplicateDetection() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let jpg = try f.jpeg("card/a.jpg")
    let raw = try f.copy("DNG.dng", as: "card/a.dng")
    _ = try f.jpeg("card/b.jpg")

    let transfer = CardTransfer(historyURL: f.cardHistory)
    transfer.scan(card)
    try await waitForScan(transfer, count: 2)
    transfer.verifyHash = true
    transfer.incremental = true

    transfer.copy(to: target)
    try await waitForCopy(transfer)
    #expect(transfer.result?.contains("拷卡结束") == true)
    #expect(transfer.result?.contains("已校验 3 个文件 SHA-256") == true)
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).count == 3)
    #expect(try Data(contentsOf: target.appending(path: "a.dng")) == Data(contentsOf: raw))
    #expect(try Data(contentsOf: target.appending(path: "a.jpg")) == Data(contentsOf: jpg))
    #expect(transfer.history.count == 1)
    #expect(transfer.history.first?.completed == 2)
    #expect(transfer.history.first?.skipped == 0)
    #expect(transfer.history.first?.hashVerified == true)
    #expect(transfer.history.first?.verifiedFiles == 3)
    #expect(transfer.duplicateNotice != nil)

    transfer.copy(to: target)
    try await waitForCopy(transfer)
    #expect(transfer.result?.contains("跳过已存在 2 张") == true)
    #expect(try FileManager.default.contentsOfDirectory(atPath: target.path).count == 3)
    #expect(transfer.history.count == 2)
    #expect(transfer.history.first?.completed == 0)
    #expect(transfer.history.first?.skipped == 2)
    #expect(transfer.history.first?.skippedFiles == 3)
    #expect(transfer.history.first?.verifiedFiles == 3)

    let reopened = CardTransfer(historyURL: f.cardHistory)
    reopened.scan(card)
    try await waitForScan(reopened, count: 2)
    #expect(reopened.history.count == 2)
    #expect(reopened.previousCopies.count == 2)
    #expect(reopened.duplicateNotice?.contains("已拷贝过 2 次") == true)
}

@Test @MainActor func cardCopyRetriesFailedPhotosAndRecordsHistory() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let a = try f.jpeg("card/a.jpg")
    _ = try f.jpeg("card/b.jpg")
    let bytes = try Data(contentsOf: a)

    let transfer = CardTransfer(historyURL: f.cardHistory)
    transfer.scan(card)
    try await waitForScan(transfer, count: 2)
    try FileManager.default.removeItem(at: a)

    transfer.copy(to: target)
    try await waitForCopy(transfer)
    #expect(transfer.failedPhotos.map(\.id) == [a])
    #expect(transfer.retryCount == 1 && transfer.canRetry)
    #expect(transfer.result?.contains("1 张失败") == true)
    #expect(FileManager.default.fileExists(atPath: target.appending(path: "b.jpg").path))
    #expect(!FileManager.default.fileExists(atPath: target.appending(path: "a.jpg").path))
    #expect(transfer.history.first?.failed == 1 && transfer.history.first?.completed == 1)

    try bytes.write(to: a)
    transfer.retryFailed()
    try await waitForCopy(transfer)
    #expect(transfer.failedPhotos.isEmpty)
    #expect(!transfer.canRetry)
    #expect(try Data(contentsOf: target.appending(path: "a.jpg")) == bytes)
    #expect(transfer.history.count == 2)
    #expect(transfer.history.first?.isRetry == true)
    #expect(transfer.history.first?.completed == 1)
    #expect(transfer.history.first?.failed == 0)
}

@Test @MainActor func cardCopyEjectsVolumeOnlyAfterSuccess() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    _ = try f.jpeg("card/a.jpg")

    let transfer = CardTransfer(historyURL: f.cardHistory)
    var ejected: [URL] = []
    transfer.ejectAction = { url in
        ejected.append(url)
        return (true, "")
    }
    let device = CardTransfer.Device(id: "volume:\(card.path)", name: "测试卡", kind: .volume,
                                     volume: card, cameraID: nil, volumeUUID: "test-card-uuid")
    transfer.scan(device)
    try await waitForScan(transfer, count: 1)
    #expect(transfer.canEject)
    transfer.ejectAfterCopy = true
    transfer.copy(to: target)
    try await waitForCopy(transfer)
    #expect(transfer.result?.contains("已安全推出存储卡") == true)
    #expect(ejected == [card])
    #expect(transfer.history.first?.ejected == true)
    #expect(!transfer.canEject)
}

@Test @MainActor func cardCopyDoesNotEjectWhenCopyFails() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let card = f.root.appending(path: "card", directoryHint: .isDirectory)
    let target = f.root.appending(path: "out", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let a = try f.jpeg("card/a.jpg")

    let transfer = CardTransfer(historyURL: f.cardHistory)
    var ejected: [URL] = []
    transfer.ejectAction = { url in
        ejected.append(url)
        return (true, "")
    }
    let device = CardTransfer.Device(id: "volume:\(card.path)", name: "测试卡", kind: .volume,
                                     volume: card, cameraID: nil, volumeUUID: "test-card-uuid")
    transfer.scan(device)
    try await waitForScan(transfer, count: 1)
    try FileManager.default.removeItem(at: a)
    transfer.ejectAfterCopy = true
    transfer.copy(to: target)
    try await waitForCopy(transfer)
    #expect(ejected.isEmpty)
    #expect(transfer.result?.contains("1 张失败") == true)
    #expect(transfer.history.first?.ejected == false)
    #expect(transfer.canEject)
}

@Test func smartFolderThresholdsAndCustomCategoryRules() throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullCustom-\(UUID())", directoryHint: .isDirectory)
    let jpg = { (name: String) in root.appending(path: name, directoryHint: .notDirectory) }
    let cat = Photo(preview: jpg("cat.jpg"))
    let streetCat = Photo(preview: jpg("street.jpg"))
    let long = Photo(preview: jpg("night.jpg"))
    let context = SmartFolderContext(
        captures: [
            cat.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-18",
                                        taken: "2026:12:18 10:00:00", aperture: 1.4, exposureTime: 2.5, iso: 100),
            streetCat.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-18",
                                              taken: "2026:12:18 10:00:00", aperture: 2.8, exposureTime: 0.5, iso: 100),
            long.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-18",
                                         taken: "2026:12:18 10:00:00", aperture: 8.0, exposureTime: 4.0, iso: 100)
        ],
        annotations: [
            cat.id: SearchAnnotation(labels: ["cat": 0.9]),
            streetCat.id: SearchAnnotation(labels: ["cat": 0.9, "street": 0.8])
        ],
        thresholds: SmartFolderThresholds(longExposureSeconds: 2.0, wideApertureMax: 1.8),
        customCategories: [
            CustomSmartCategory(name: "猫咪", includes: ["猫"], excludes: ["street"]),
            CustomSmartCategory(name: "夜景长曝光", includes: ["night.jpg"], excludes: [])
        ])

    let sets = SmartFolderEngine.evaluateAll([cat, streetCat, long], context: context)
    #expect(sets[.longExposure]?.map(\.id) == [cat.id, long.id])
    #expect(sets[.wideAperture]?.map(\.id) == [cat.id])
    let catID = SmartFolderID.custom(context.customCategories[0].id)
    let longID = SmartFolderID.custom(context.customCategories[1].id)
    #expect(sets[catID]?.map(\.id) == [cat.id])
    #expect(sets[longID]?.map(\.id) == [long.id])

    // Multiple include terms are OR; exclusion always wins over inclusion.
    let multi = SmartFolderContext(
        annotations: [cat.id: SearchAnnotation(labels: ["cat": 0.9])],
        customCategories: [
            CustomSmartCategory(name: "猫狗", includes: ["猫", "dog"], excludes: ["street"])
        ])
    let multiID = SmartFolderID.custom(multi.customCategories[0].id)
    #expect(SmartFolderEngine.matches(multiID, photo: cat, context: multi))
    #expect(!SmartFolderEngine.matches(SmartFolderID.custom(context.customCategories[0].id),
                                       photo: streetCat, context: context))

    // Custom categories also use the optional downloaded semantic model as a supplement.
    let semanticCategory = CustomSmartCategory(name: "抽象概念", includes: ["不存在的词"], excludes: [])
    let semanticID = SmartFolderID.custom(semanticCategory.id)
    let semanticContext = SmartFolderContext(
        semanticVectors: [cat.id: [1, 0, 0]],
        semanticPrototypes: [semanticID: [1, 0, 0]],
        customCategories: [semanticCategory])
    #expect(SmartFolderEngine.matches(semanticID, photo: cat, context: semanticContext))
    let noVectorContext = SmartFolderContext(customCategories: [semanticCategory])
    #expect(!SmartFolderEngine.matches(semanticID, photo: cat, context: noVectorContext))
}

@Test @MainActor func customSmartCategoriesPersistUpdateAndDelete() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let aURL = try f.jpeg("a.jpg")
    let bURL = try f.jpeg("b.jpg")
    let library = f.library()
    library.open(f.root, recursive: false)
    try await settle(library)
    let deadline = ContinuousClock.now + .seconds(10)
    while library.importing || library.readingRatings || library.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let a = try #require(library.allPhotos.first { $0.id == aURL })
    let b = try #require(library.allPhotos.first { $0.id == bURL })

    #expect(library.saveCustomSmartCategory(id: nil, name: "A 文件", includes: ["a.jpg"],
                                            excludes: []) == nil)
    #expect(library.saveCustomSmartCategory(id: nil, name: "A 文件", includes: ["b.jpg"],
                                            excludes: []) == "已有同名类别。")
    let category = try #require(library.customSmartCategories.first)
    let smartID = SmartFolderID.custom(category.id)
    while library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderIDs(in: .category).contains(smartID))
    #expect(library.smartFolderTitle(smartID) == "A 文件")
    #expect(library.smartFolderIcon(smartID) == CustomSmartCategory.defaultIcon)
    #expect(library.smartFolderCounts[smartID] == 1)

    library.browseSmartFolder(smartID)
    #expect(library.currentSource == .smartFolder(smartID))
    #expect(library.items.map(\.id) == [a.id])

    // Editing rules and the icon refreshes the active custom category immediately.
    #expect(library.saveCustomSmartCategory(id: category.id, name: "B 文件",
                                            includes: ["b.jpg"], excludes: [],
                                            icon: "emoji:🐱") == nil)
    while library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderTitle(smartID) == "B 文件")
    #expect(library.smartFolderIcon(smartID) == "emoji:🐱")
    #expect(library.items.map(\.id) == [b.id])
    library.finish()

    let reopened = f.library()
    defer { reopened.finish() }
    reopened.start(arguments: [])
    try await settle(reopened)
    #expect(reopened.customSmartCategories.map(\.name) == ["B 文件"])
    #expect(reopened.customSmartCategories.first?.includes == ["b.jpg"])
    #expect(reopened.customSmartCategories.first?.icon == "emoji:🐱")
    #expect(reopened.smartFolderCounts[smartID] == 1)

    reopened.deleteCustomSmartCategory(category.id)
    #expect(reopened.customSmartCategories.isEmpty)
    #expect(reopened.currentSource == .allPhotos)
    #expect(reopened.smartFolderCounts[smartID] == nil)
    #expect(try CustomSmartCategoryDatabase(file: f.session).load().isEmpty)
}

@Test func smartFolderPreferencesRoundTripCustomDefaults() throws {
    let suite = UserDefaults(suiteName: "SwiftCullSmartPreferences-\(UUID())")!
    defer { suite.removePersistentDomain(forName: suite.description) }
    let defaults = SmartFolderPreferences.load(defaults: suite)
    #expect(defaults == .default)
    suite.set(2.5, forKey: SmartFolderPreferences.longExposureKey)
    suite.set(1.8, forKey: SmartFolderPreferences.wideApertureKey)
    let loaded = SmartFolderPreferences.load(defaults: suite)
    #expect(loaded.longExposureSeconds == 2.5)
    #expect(loaded.wideApertureMax == 1.8)
}

@Test @MainActor func copyShortcutCopiesCurrentOrSelectedOriginalFiles() async throws {
    let f = try Fixture()
    defer { f.remove() }
    _ = try f.jpeg("a.jpg")
    _ = try f.jpeg("b.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    let first = try #require(library.selected)
    #expect(library.canCopy)
    #expect(library.copyTargets.map(\.id) == [first.id])
    library.beginSelection(all: true)
    #expect(library.copyTargets.map(\.id) == library.items.map(\.id))

    let board = NSPasteboard(name: NSPasteboard.Name("SwiftCullClipboard-\(UUID())"))
    PhotoClipboard.write(library.copyTargets, to: board)
    let urls = (board.readObjects(forClasses: [NSURL.self], options: nil) as? [NSURL])?.map { $0 as URL }
    #expect(urls == library.copyTargets.flatMap(\.files))
}

@Test func smartFolderRulesCoverRatingsFlagsDatesExifAndCategories() throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullSmart-\(UUID())", directoryHint: .isDirectory)
    let jpg = { (name: String) in root.appending(path: name, directoryHint: .notDirectory) }
    let raw = root.appending(path: "c.dng", directoryHint: .notDirectory)
    let a = Photo(preview: jpg("a.jpg"))
    let b = Photo(preview: jpg("b.jpg"))
    let c = Photo(preview: jpg("c.jpg"), raw: raw)
    let d = Photo(preview: jpg("d.jpg"))
    let duplicate = Photo(preview: jpg("a.jpg"))

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let now = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 12)))
    let context = SmartFolderContext(
        ratings: [a.id: 5, b.id: 4, c.id: 1, d.id: 0],
        flags: [a.id: .picked, b.id: .rejected, d.id: .unflagged],
        captures: [
            a.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-17",
                                      taken: "2026:12:17 10:00:00", aperture: 1.8, exposureTime: 0.5, iso: 6400),
            b.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-15",
                                      taken: "2026:12:15 10:00:00", aperture: 2.8, exposureTime: 2.0, iso: 100),
            c.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2025-12-18",
                                      taken: "2025:12:18 10:00:00", aperture: 4.0, exposureTime: 0.01, iso: 200)
        ],
        exportedPaths: [b.id.path],
        coordinates: [c.id.path: PhotoCoordinate(latitude: 24.5, longitude: 118.1)!],
        annotations: [
            a.id: SearchAnnotation(labels: ["mountain": 0.9, "night_sky": 0.8]),
            d.id: SearchAnnotation(labels: ["cat": 0.8, "food": 0.7])
        ],
        now: now, calendar: calendar)

    let sets = SmartFolderEngine.evaluateAll([a, b, c, d, duplicate], context: context)
    #expect(sets[.fiveStar]?.map(\.id) == [a.id])
    #expect(sets[.fourPlus]?.map(\.id) == [a.id, b.id])
    #expect(sets[.picked]?.map(\.id) == [a.id])
    #expect(sets[.yesterday]?.map(\.id) == [a.id])
    #expect(Set(sets[.lastSevenDays]?.map(\.id) ?? []) == Set([a.id, b.id]))
    #expect(sets[.onThisDay]?.map(\.id) == [c.id])
    #expect(sets[.onThisDay]?.contains { $0.id == a.id } == false)
    #expect(sets[.unrated]?.map(\.id) == [d.id])
    #expect(sets[.exported]?.map(\.id) == [b.id])
    #expect(sets[.landscape]?.map(\.id) == [a.id])
    #expect(sets[.starry]?.map(\.id) == [a.id])
    #expect(sets[.night]?.map(\.id) == [a.id])
    #expect(sets[.pet]?.map(\.id) == [d.id])
    #expect(sets[.food]?.map(\.id) == [d.id])
    #expect(sets[.longExposure]?.map(\.id) == [b.id])
    #expect(sets[.wideAperture]?.map(\.id) == [a.id])
    #expect(sets[.rawCleanup]?.map(\.id) == [c.id])

    // Duplicate canonical paths are counted once as a photo group.
    #expect(sets[.fourPlus]?.filter { $0.id == a.id }.count == 1)

    // Same month-day in the current year is excluded; only previous years match.
    let sameYear = Photo(preview: jpg("same-year.jpg"))
    let sameYearContext = SmartFolderContext(
        captures: [sameYear.id: PhotoFilter.Capture(camera: "Cam", lens: "Lens", day: "2026-12-18")],
        now: now, calendar: calendar)
    #expect(!SmartFolderEngine.matches(.onThisDay, photo: sameYear, context: sameYearContext))

    // Semantic prototypes act as a fallback when Vision labels are absent.
    let semantic = SmartFolderContext(
        annotations: [:],
        semanticVectors: [c.id: [1, 0], d.id: [0, 1]],
        semanticPrototypes: [.landscape: [1, 0]],
        now: now, calendar: calendar)
    #expect(SmartFolderEngine.evaluateAll([c, d], context: semantic)[.landscape]?.map(\.id) == [c.id])
}

@Test @MainActor func smartFoldersCollectionsAndGlobalSourceLifecycle() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let aURL = try f.jpeg("a.jpg")
    let bURL = try f.jpeg("b.jpg")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    let deadline = ContinuousClock.now + .seconds(10)
    while library.importing || library.readingRatings || library.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    let a = try #require(library.allPhotos.first { $0.id == aURL })
    let b = try #require(library.allPhotos.first { $0.id == bURL })

    library.rate(5, for: a)
    while library.busy || library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderCounts[.fiveStar] == 1)
    #expect(library.smartFolderCounts[.fourPlus] == 1)
    library.browseSmartFolder(.fiveStar)
    #expect(library.currentSource == .smartFolder(.fiveStar))
    #expect(library.items.map(\.id) == [a.id])
    #expect(library.exportPhotos.map(\.id) == [a.id])

    library.rate(4, for: a)
    while library.busy || library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderCounts[.fiveStar] == 0)
    #expect(library.smartFolderCounts[.fourPlus] == 1)
    #expect(library.items.isEmpty)

    library.recordExported([b])
    while library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderCounts[.exported] == 1)
    library.browseSmartFolder(.exported)
    #expect(library.items.map(\.id) == [b.id])

    library.setFlag(.picked, for: a)
    while library.busy || library.smartFolderRefreshing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.smartFolderCounts[.picked] == 1)

    let id = try #require(library.createCollection(
        name: "精选", paths: [PhotoPath.canonicalPath(for: a), PhotoPath.canonicalPath(for: a)],
        selectAfter: true))
    #expect(library.collections.count == 1)
    #expect(library.collectionCount(id) == 1)
    #expect(library.currentSource == .collection(id))
    #expect(library.items.map(\.id) == [a.id])

    library.addToCollection(id, photos: [a, b])
    #expect(library.collectionCount(id) == 2)
    #expect(library.items.map(\.id) == [a.id, b.id])
    library.renameCollection(id, name: "年度精选")
    #expect(library.title == "年度精选")
    #expect(library.collections.first?.icon == PhotoCollection.defaultIcon)
    #expect(library.setCollectionIcon(id, symbol: "not.a.real.symbol") != nil)
    #expect(library.setCollectionIcon(id, symbol: "🐱") == nil)
    #expect(library.collections.first?.icon == "emoji:🐱")
    #expect(library.setCollectionIcon(id, symbol: "star.fill") == nil)
    #expect(library.collections.first?.icon == "star.fill")

    let collectionsFile = f.session
    let database = CollectionDatabase(file: collectionsFile)
    let saved = try database.load()
    #expect(saved.first?.id == id)
    #expect(saved.first?.name == "年度精选")
    #expect(saved.first?.icon == "star.fill")
    #expect(saved.first?.paths.count == 2)

    library.removeFromCurrentCollection([a])
    #expect(library.collectionCount(id) == 1)
    #expect(library.items.map(\.id) == [b.id])
    #expect(FileManager.default.fileExists(atPath: aURL.path))
    #expect(library.allPhotos.count == 2)

    library.addToCollection(id, photos: [a])
    #expect(library.collectionCount(id) == 2)
    library.discard(photo: b, animate: false)
    while library.moving || library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.discarded.count == 1)
    #expect(library.collectionCount(id) == 1)
    #expect(library.items.map(\.id) == [a.id])
    let pruned = try database.load()
    #expect(pruned.first?.paths.map(PhotoPath.canonical) == [PhotoPath.canonicalPath(for: a)])

    library.deleteCollection(id)
    #expect(library.collections.isEmpty)
    #expect(library.currentSource == .allPhotos)
    #expect(FileManager.default.fileExists(atPath: aURL.path))
    #expect(library.allPhotos.count == 1)
}

@Test @MainActor func newCollectionPromptSupportsCustomIcon() throws {
    let f = try Fixture()
    defer { f.remove() }
    let library = f.library()
    defer { library.finish() }
    library.requestNewCollection()
    let prompt = try #require(library.collectionPrompt)
    library.completeCollectionPrompt(prompt, name: "图标收藏夹", icon: "emoji:⭐")
    let collection = try #require(library.collections.first)
    #expect(collection.name == "图标收藏夹")
    #expect(collection.icon == "emoji:⭐")
}

@Test func binDeleteHandsFilesToSystemTrash() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("trash.jpg"), raw: f.copy("DNG.dng", as: "trash.dng"))
    let mark = try #require(f.store.markDiscarded([photo]).first)
    let trashed = try mark.sendToSystemTrash(photo)
    defer { for url in trashed { try? FileManager.default.removeItem(at: url) } }
    #expect(trashed.count == 2)
    #expect(trashed.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
    #expect(trashed.allSatisfy { !$0.path.hasPrefix(f.root.path) })
    #expect(!FileManager.default.fileExists(atPath: photo.preview.path))
}

@Test @MainActor func legacyFilesAreIgnored() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let folder = f.root.appending(path: "photos", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try f.jpeg("photos/a.jpg")
    let legacyWorkspace = f.root.appending(path: ".state/Library.json")
    let legacyCollections = f.root.appending(path: ".state/Collections.json")
    try FileManager.default.createDirectory(at: legacyWorkspace.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    var workspace = Workspace()
    workspace.add([folder], recursive: false)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(workspace).write(to: legacyWorkspace)
    let collection = PhotoCollection(name: "旧收藏夹", paths: [folder.appending(path: "photos/a.jpg").path])
    try encoder.encode([collection]).write(to: legacyCollections)
    let metadataDir = f.cacheRoot.appending(path: "Metadata", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: metadataDir, withIntermediateDirectories: true)
    let plist = f.cacheRoot.appending(path: "Metadata/metadata.plist")
    try Data("stale".utf8).write(to: plist)

    let library = f.library()
    defer { library.finish() }
    library.start(arguments: [])
    try await settle(library)
    #expect(library.folders.isEmpty)
    #expect(library.collections.isEmpty)
    #expect(FileManager.default.fileExists(atPath: legacyWorkspace.path))
    #expect(FileManager.default.fileExists(atPath: legacyCollections.path))
    #expect(!FileManager.default.fileExists(atPath: legacyWorkspace.path + ".migrated"))
    #expect(!FileManager.default.fileExists(atPath: legacyCollections.path + ".migrated"))
    #expect(MetadataCacheStore(root: metadataDir).load().isEmpty)
    #expect(FileManager.default.fileExists(atPath: plist.path))
}


@Test func photoWatermarkMetadataFieldsAndRedaction() throws {
    let capture = PhotoFilter.Capture(camera: "ILCE-7M4", lens: "FE 35mm F1.8", day: "2026-06-18",
                                      taken: "2026:06:18 16:32:08", make: "SONY", focalLength: 35,
                                      aperture: 1.8, exposureTime: 0.002, iso: 100, location: "厦门")
    let info = WatermarkContext(capture: capture, filename: "DSC01234.jpg")
    #expect(info.brandName == "Sony")
    #expect(info.displayModel == "α7 IV")
    #expect(info.focalText == "35mm")
    #expect(info.apertureText == "ƒ/1.8")
    #expect(info.shutterText == "1/500s")
    #expect(info.isoText == "ISO 100")
    #expect(info.params == "35mm  ƒ/1.8  1/500s  ISO 100")
    #expect(info.resolved("{品牌型号} · {镜头}", redact: false) == "Sony α7 IV · FE 35mm F1.8")
    #expect(info.resolved("{拍摄日期} · {地点} · {镜头}", redact: true) == "FE 35mm F1.8")
    #expect(info.resolved("{年份} © {文件名}", redact: true) == "© DSC01234.jpg")
    #expect(info.resolved("{光圈}/{快门}/{ISO}", redact: false) == "ƒ/1.8/1/500s/ISO 100")
}

@Test func legacyWatermarkDataDecodesWithPhotoDefaults() throws {
    let legacy = Data(#"{"kind":"文字","text":"旧预设","font":"HelveticaNeue","ink":"自动","shadow":false,"position":8,"width":20}"#.utf8)
    let mark = try JSONDecoder().decode(Watermark.self, from: legacy)
    #expect(mark.kind == .text && mark.text == "旧预设")
    #expect(mark.photo.style == .banner)
    let encoded = try JSONEncoder().encode(mark)
    #expect(try JSONDecoder().decode(Watermark.self, from: encoded) == mark)
}

@Test func photoWatermarkStylesRenderAndBatchExport() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("styled.jpg"))
    let capture = PhotoFilter.Capture(camera: "ILCE-7M4", lens: "FE 35mm F1.8", day: "2026-06-18",
                                      taken: "2026:06:18 16:32:08", make: "SONY", focalLength: 35,
                                      aperture: 1.8, exposureTime: 0.002, iso: 100, location: "厦门")
    let context = WatermarkContext(capture: capture, filename: photo.name)
    var mark = Watermark(kind: .photo)
    for style in PhotoWatermark.Style.allCases {
        mark.photo.applyDefaults(for: style)
        let options = ImageEncoder.Options(watermark: mark)
        let pair = try await ImageEncoder.compare(photo, transform: .init(), format: .png,
                                                  options: options, metadata: context)
        let expands = style == .banner || style == .matte || style == .brand
        if expands {
            #expect(pair.after.height > pair.before.height, "\(style) 应扩展画布")
        } else {
            #expect(pair.after.width == pair.before.width && pair.after.height == pair.before.height)
        }
        #expect(pair.bytes > 0)
        let report = await PhotoExporter.run([photo], format: .png, destination: f.root,
                                             options: options, captures: [photo.id: capture])
        #expect(report.completed == 1 && report.failures.isEmpty)
        #expect(report.bytes == pair.bytes)
    }
    mark.photo.applyDefaults(for: .matte)
    mark.photo.aspect = .portrait
    let options = ImageEncoder.Options(watermark: mark)
    let redacted = try await ImageEncoder.compare(photo, transform: .init(), format: .png,
                                                  options: ImageEncoder.Options(watermark: mark, redact: true),
                                                  metadata: context)
    let normal = try await ImageEncoder.compare(photo, transform: .init(), format: .png,
                                                options: options, metadata: context)
    #expect(redacted.after.width == normal.after.width && redacted.after.height == normal.after.height)
    #expect(redacted.bytes != normal.bytes)
}

private extension JSONDecoder {
    static var iso8601: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
