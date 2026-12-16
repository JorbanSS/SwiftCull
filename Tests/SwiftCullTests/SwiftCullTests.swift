import Foundation
import Testing
import CoreGraphics
import ImageIO
import MapKit
@testable import SwiftCull

private struct Fixture {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory).appending(path: "SwiftCull-\(UUID())", directoryHint: .isDirectory)
    init() throws { try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false) }
    var session: URL { root.appending(path: ".state/Library.json") }
    var cacheRoot: URL { root.appending(path: ".cache", directoryHint: .isDirectory) }
    @MainActor func library() -> Library { Library(sessionFile: session, disk: DiskCache(root: cacheRoot)) }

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
    let moved = try RecycleBin.discard(photo)
    let reopened = try Catalog.scan(f.root, recursive: true)
    #expect(reopened.photos.isEmpty)
    #expect(reopened.discarded == [moved])
    let conflict = try #require(photo.raw)
    try Data("different".utf8).write(to: conflict)
    #expect(throws: FileIssue.self) { try RecycleBin.restore(moved) }
    #expect(try Data(contentsOf: conflict) == Data("different".utf8))
    #expect(try moved.files.map { try Data(contentsOf: $0) } == bytes)
    try FileManager.default.removeItem(at: conflict)
    let restored = try RecycleBin.restore(moved)
    #expect(restored == photo)
    #expect(try restored.files.map { try Data(contentsOf: $0) } == bytes)
}

@Test func permanentDeleteGroup() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("a.jpg"), raw: f.copy("DNG.dng", as: "a.dng"))
    let moved = try RecycleBin.discard(photo)
    let entry = moved.preview.deletingLastPathComponent()
    #expect(FileManager.default.fileExists(atPath: moved.preview.path))
    #expect(FileManager.default.fileExists(atPath: try #require(moved.raw).path))

    try RecycleBin.delete(moved)
    #expect(!FileManager.default.fileExists(atPath: moved.preview.path))
    #expect(!FileManager.default.fileExists(atPath: try #require(moved.raw).path))
    #expect(!FileManager.default.fileExists(atPath: entry.path))
    #expect(try Catalog.scan(f.root, recursive: false).discarded.isEmpty)

    let normal = try Photo(preview: f.jpeg("normal.jpg"))
    #expect(throws: FileIssue.self) { try RecycleBin.delete(normal) }
    #expect(FileManager.default.fileExists(atPath: normal.preview.path))
}

@Test func ratingRoundTrip() throws {
    let f = try Fixture()
    defer { f.remove() }
    let photo = try Photo(preview: f.jpeg("测试 A.JPG"), raw: f.copy("CanonRaw.cr2", as: "测试 A.CR2"))
    for value in [1, 2, 3, 4, 5, 0] {
        try RatingStore.write(value, to: photo)
        let result = try RatingStore.read(photo.files, verify: value)
        #expect(result.count == 2)
        #expect(result.values.allSatisfy { $0 == value })
    }
    #expect(Preview(url: photo.preview, small: false).image?.width == 320)
    #expect(try FileManager.default.contentsOfDirectory(atPath: f.root.path).count == 2)
}

@Test func noPartialRating() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("bad.jpg")
    let raw = f.root.appending(path: "bad.nef")
    try Data("not a RAW".utf8).write(to: raw)
    let photo = Photo(preview: jpg, raw: raw)
    let bytes = try photo.files.map { try Data(contentsOf: $0) }
    #expect(throws: (any Error).self) { try RatingStore.write(5, to: photo) }
    #expect(try photo.files.map { try Data(contentsOf: $0) } == bytes)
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
    try RatingStore.write(5, to: photo)
    #expect(try RatingStore.read(photo.files, verify: 5).count == 2)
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
    while library.importing || library.busy {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    #expect(library.issue == nil)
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

@Test @MainActor func cacheRoundTripAndCleanup() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let file = try f.jpeg("图 1.jpg", width: 1024, height: 768)
    try RatingStore.write(4, to: Photo(preview: file))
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
    #expect(try RatingStore.read([file])[file] == 4)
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

@Test func sixExportFormats() async throws {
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
        case .png, .jpeg: 2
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

@Test @MainActor func wheelDirectionAndThreshold() {
    var wheel = PhotoWheel.Steps()
    #expect(wheel.consume(delta: -1, precise: false, timestamp: 0, began: false) == 1)
    #expect(wheel.consume(delta: 1, precise: false, timestamp: 1, began: false) == -1)
    #expect(wheel.consume(delta: -20, precise: true, timestamp: 2, began: true) == 0)
    #expect(wheel.consume(delta: -25, precise: true, timestamp: 2.01, began: false) == 1)
    #expect(wheel.consume(delta: 25, precise: true, timestamp: 3, began: true) == 0)
    #expect(wheel.consume(delta: 25, precise: true, timestamp: 3.5, began: false) == 0)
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

@Test @MainActor func airDropCleanupKeepsActiveExport() throws {
    let root = FileManager.default.temporaryDirectory
    let stale = root.appending(path: "SwiftCull-AirDrop-\(UUID())", directoryHint: .isDirectory)
    let active = root.appending(path: "SwiftCull-AirDrop-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: stale, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: active, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: active) }
    AirDropSharer.shared.cleanupStale(keeping: active)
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

@Test func addressMetadataWritesOriginals() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let dng = try f.copy("DNG.dng", as: "a.dng")
    let photo = Photo(preview: jpg, raw: dng)
    let address = PhotoAddress(name: "悉尼歌剧院", formatted: "悉尼歌剧院",
                               latitude: -33.8688, longitude: -151.2093)
    try PhotoAddressStore.write(address, to: photo)

    let values = try PhotoAddressStore.read(photo.files)
    #expect(values.count == 2)
    for file in photo.files {
        let value = try #require(values[file])
        #expect(value.location == address.formatted)
        #expect(abs((value.latitude ?? 0) + 33.8688) < 0.00001)
        #expect(abs((value.longitude ?? 0) + 151.2093) < 0.00001)
    }
    let preview = try #require(Preview(url: jpg, small: false).info)
    #expect(preview.embeddedAddress?.formatted == address.formatted)
    #expect(abs((preview.latitude ?? 0) + 33.8688) < 0.00001)
    #expect(abs((preview.longitude ?? 0) + 151.2093) < 0.00001)

    let plain = PhotoAddress(formatted: "福州三坊七巷")
    try PhotoAddressStore.write(plain, to: photo)
    let plainValues = try PhotoAddressStore.read(photo.files)
    for file in photo.files {
        let value = try #require(plainValues[file])
        #expect(value.location == plain.formatted)
        #expect(value.latitude == nil && value.longitude == nil)
    }
    let plainPreview = try #require(Preview(url: jpg, small: false).info)
    #expect(plainPreview.embeddedAddress?.formatted == plain.formatted)
    #expect(plainPreview.latitude == nil && plainPreview.longitude == nil)

    try PhotoAddressStore.write(nil, to: photo)
    let cleared = try PhotoAddressStore.read(photo.files)
    for file in photo.files {
        let value = try #require(cleared[file])
        #expect(value.location == nil && value.latitude == nil && value.longitude == nil)
    }
    #expect(Preview(url: jpg, small: false).info?.embeddedAddress == nil)
}

@Test func noPartialAddress() throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("bad.jpg")
    let raw = f.root.appending(path: "bad.nef")
    try Data("not a RAW".utf8).write(to: raw)
    let photo = Photo(preview: jpg, raw: raw)
    let bytes = try photo.files.map { try Data(contentsOf: $0) }
    let address = PhotoAddress(formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    #expect(throws: (any Error).self) { try PhotoAddressStore.write(address, to: photo) }
    #expect(try photo.files.map { try Data(contentsOf: $0) } == bytes)
    #expect(try PhotoAddressStore.read([jpg])[jpg]?.location == nil)
}

@Test @MainActor func libraryAddressWritesOriginalsAndRefreshesPreview() async throws {
    let f = try Fixture()
    defer { f.remove() }
    let jpg = try f.jpeg("a.jpg")
    let dng = try f.copy("DNG.dng", as: "a.dng")
    let library = f.library()
    defer { library.finish() }
    library.open(f.root, recursive: false)
    try await settle(library)
    let photo = try #require(library.selected)
    #expect(photo.files == [jpg, dng])
    let initial = try #require(await library.cache.load(photo.id))
    #expect(initial.info?.embeddedAddress == nil)

    let address = PhotoAddress(name: "厦门大学", formatted: "福建省厦门市思明区思明南路 422 号",
                               latitude: 24.438, longitude: 118.096)
    try await library.setAddress(address, for: [photo])
    #expect(library.address(for: photo) == address)
    #expect(library.previewRevision == 1)
    #expect(library.storage.sizes[photo.id] == StorageIndex.size(of: photo))
    let values = try PhotoAddressStore.read(photo.files)
    #expect(values.count == 2)
    for file in photo.files {
        let value = try #require(values[file])
        #expect(value.location == address.formatted)
        #expect(abs((value.latitude ?? 0) - 24.438) < 0.00001)
        #expect(abs((value.longitude ?? 0) - 118.096) < 0.00001)
    }
    let refreshed = try #require(await library.cache.load(photo.id))
    #expect(refreshed.info?.embeddedAddress?.formatted == address.formatted)
    #expect(abs((refreshed.info?.latitude ?? 0) - 24.438) < 0.00001)
    #expect(abs((refreshed.info?.longitude ?? 0) - 118.096) < 0.00001)

    try await library.setAddress(nil, for: [photo])
    #expect(library.address(for: photo) == nil)
    #expect(library.previewRevision == 2)
    let cleared = try PhotoAddressStore.read(photo.files)
    #expect(cleared.values.allSatisfy { $0.location == nil && $0.latitude == nil && $0.longitude == nil })
    let clearedPreview = try #require(await library.cache.load(photo.id))
    #expect(clearedPreview.info?.embeddedAddress == nil)
    #expect(clearedPreview.info?.latitude == nil && clearedPreview.info?.longitude == nil)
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

    let legacy = #"{"folders":[],"active":null,"positions":{}}"#
    try Data(legacy.utf8).write(to: f.session)
    #expect(try Workspace.read(from: f.session).addresses == nil)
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
