import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private actor FakePhotoLibrary: PhotoLibraryProviding {
    nonisolated let libraryID: String
    private var assets: [PhotoLibraryAsset]
    private var deleted: [String] = []
    private var reused: [String] = []
    private let data: Data
    private let access: PhotoLibraryAccess
    private let fetchDelayMilliseconds: Int

    init(libraryID: String, assets: [PhotoLibraryAsset], jpeg: Data,
         access: PhotoLibraryAccess = .authorized, fetchDelayMilliseconds: Int = 0) {
        self.libraryID = libraryID
        self.assets = assets
        self.data = jpeg
        self.access = access
        self.fetchDelayMilliseconds = fetchDelayMilliseconds
    }

    var deletedIdentifiers: [String] { deleted }
    var reusedIdentifiers: [String] { reused }

    func authorizationStatus() async -> PhotoLibraryAccess { access }
    func requestAuthorization() async -> PhotoLibraryAccess { access }

    func fetchAssets(reusing cached: [String: PhotoLibraryAsset]) async throws -> [PhotoLibraryAsset] {
        if fetchDelayMilliseconds > 0 {
            try await Task.sleep(for: .milliseconds(fetchDelayMilliseconds))
        }
        let current = assets
        let identifiers = Set(current.map(\.identifier))
        reused = cached.keys.filter { identifiers.contains($0) }
        return current
    }

    func preview(for url: URL, small: Bool) async -> Preview? {
        guard let id = PhotoLibraryPath.assetID(from: url),
              assets.contains(where: { $0.identifier == id }) else { return nil }
        return Preview(data: data, small: small)
    }

    func materialize(_ photo: Photo) async throws -> URL {
        let destination = photo.preview
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    func deleteAssets(_ identifiers: [String]) async throws {
        deleted.append(contentsOf: identifiers)
        assets.removeAll { identifiers.contains($0.identifier) }
    }

    nonisolated func startObserving(_ onChange: @escaping @Sendable () -> Void) {}
    nonisolated func stopObserving() {}
}

private struct PhotoLibraryFixture {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCull-Photos-\(UUID().uuidString)", directoryHint: .isDirectory)
    let libraryID = "test-\(UUID().uuidString)"

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    var session: URL { root.appending(path: ".state/Edits.sqlite") }
    var cacheRoot: URL { root.appending(path: ".cache", directoryHint: .isDirectory) }
    var cardHistory: URL { root.appending(path: ".state/CardHistory.json") }
    var catalogFile: URL { root.appending(path: ".state/PhotoLibraryCatalog.plist") }

    @MainActor func library(_ provider: any PhotoLibraryProviding) -> Library {
        Library(sessionFile: session, disk: DiskCache(root: cacheRoot),
                cardHistoryURL: cardHistory, photoLibrary: provider)
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: PhotoLibraryPath.root
            .appending(path: PhotoLibraryPath.libraryComponent(libraryID), directoryHint: .isDirectory))
    }

    func jpeg(named name: String, width: Int = 320, height: Int = 200) throws -> URL {
        let url = root.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Self.jpegData(width: width, height: height).write(to: url)
        return url
    }

    static func jpegData(width: Int = 320, height: Int = 200) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(ctx.makeImage())
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return bytes as Data
    }

    func assets(count: Int) -> [PhotoLibraryAsset] {
        (0..<count).map { index in
            let identifier = "asset/\(index)"
            let filename = "IMG_\(index).JPG"
            let url = PhotoLibraryPath.url(libraryID: libraryID, assetID: identifier, filename: filename)
            let date = Date(timeIntervalSince1970: 1_767_000_000 + Double(index) * 60)
            return PhotoLibraryAsset(photo: Photo(preview: url), identifier: identifier,
                                     filename: filename, creationDate: date,
                                     burstIdentifier: nil, pixelWidth: 320, pixelHeight: 200,
                                     estimatedBytes: 1024,
                                     latitude: 25 + Double(index) * 0.01,
                                     longitude: 119 + Double(index) * 0.01)
        }
    }
}

@MainActor
private func waitUntil(timeout: TimeInterval = 12,
                       _ condition: @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(timeout)
    while !condition() {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
}

@Test func photoLibraryVirtualPathRoundTrips() {
    let identifier = "A1B2C3/L0/001"
    let url = PhotoLibraryPath.url(libraryID: "system", assetID: identifier, filename: "IMG_0001.HEIC")
    #expect(PhotoLibraryPath.isVirtual(url))
    #expect(PhotoLibraryPath.assetID(from: url) == identifier)
    #expect(PhotoLibraryPath.libraryID(from: url) == "system")
    #expect(Photo(preview: url).name == "IMG_0001.HEIC")
    #expect(Photo(preview: url).isPhotoLibraryAsset)
    let first = FileFingerprint.read(url)
    let second = FileFingerprint.read(url)
    #expect(first == second)
    #expect(first?.inode != 0)
    #expect(FileFingerprint.read(URL(filePath: "/tmp/not-a-photo.jpg")) == nil)
}

@Test @MainActor func photoLibraryToggleMergesSources() async throws {
    let fixture = try PhotoLibraryFixture()
    defer { fixture.remove() }
    let folder = fixture.root.appending(path: "local", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    _ = try fixture.jpeg(named: "local/a.jpg")
    _ = try fixture.jpeg(named: "local/b.jpg")
    let fake = FakePhotoLibrary(libraryID: fixture.libraryID, assets: fixture.assets(count: 2),
                                jpeg: try PhotoLibraryFixture.jpegData())
    let library = fixture.library(fake)
    defer { library.finish() }
    library.open(folder, recursive: false)
    try await waitUntil { !library.importing && library.allPhotos.count == 2 }
    try await waitUntil { !library.readingRatings && library.photos.count == 2 }

    #expect(library.localPhotoCount == 2)
    #expect(library.photoLibraryCount == 0)

    library.includeICloudPhotos = true
    try await waitUntil { library.photoLibraryStatus == .ready && library.allPhotos.count == 4 }
    try await waitUntil { !library.readingRatings }
    #expect(library.localPhotoCount == 2)
    #expect(library.photoLibraryCount == 2)
    #expect(library.photos(for: .localPhotos).count == 2)
    #expect(library.photos(for: .photoLibrary).count == 2)

    library.selectSource(.photoLibrary)
    #expect(library.photos.count == 2 && library.title == "iCloud 照片")
    library.selectSource(.localPhotos)
    #expect(library.photos.count == 2 && library.title == "本机照片")
    library.selectSource(.allPhotos)
    #expect(library.photos.count == 4)

    library.includeICloudPhotos = false
    try await waitUntil { library.allPhotos.count == 2 }
    #expect(library.photoLibraryCount == 0)
    #expect(library.photos(for: .photoLibrary).isEmpty)
    #expect(library.photos(for: .localPhotos).count == 2)
}

@Test @MainActor func photoLibraryEditsTrashRestoreAndDelete() async throws {
    let fixture = try PhotoLibraryFixture()
    defer { fixture.remove() }
    let fake = FakePhotoLibrary(libraryID: fixture.libraryID, assets: fixture.assets(count: 2),
                                jpeg: try PhotoLibraryFixture.jpegData())
    let library = fixture.library(fake)
    defer { library.finish() }
    library.includeICloudPhotos = true
    try await waitUntil { library.photoLibraryStatus == .ready && library.allPhotos.count == 2 }
    try await waitUntil { !library.readingRatings }
    library.selectSource(.photoLibrary)
    #expect(library.photos.count == 2)
    let photo = try #require(library.photos.first)
    #expect(library.coordinate(for: photo)?.latitude == 25)
    #expect(library.coordinate(for: photo)?.longitude == 119)

    library.rate(5, for: photo)
    library.setFlag(.picked, for: [photo])
    library.setLabel(.red, for: [photo])
    try await waitUntil { library.pending[photo.id] == nil && library.ratings[photo.id] == 5 }
    try await waitUntil { library.pendingFlags[photo.id] == nil && library.pendingLabels[photo.id] == nil }
    #expect(library.flags[photo.id] == .picked)
    #expect(library.labels[photo.id] == .red)

    library.discard(photo: photo)
    try await waitUntil { !library.busy && library.allDiscarded.contains { $0.id == photo.id } }
    #expect(library.photoLibraryPhotos.count == 1)
    #expect(library.photos(for: .photoLibrary).count == 1)

    library.selectSource(.trash)
    #expect(library.discarded.contains { $0.id == photo.id })
    library.restore(photo)
    try await waitUntil { !library.busy && !library.allDiscarded.contains { $0.id == photo.id } }
    library.selectSource(.photoLibrary)
    #expect(library.photoLibraryPhotos.contains { $0.id == photo.id })
    #expect(library.ratings[photo.id] == 5)

    library.discard(photo: photo)
    try await waitUntil { !library.busy && library.allDiscarded.contains { $0.id == photo.id } }
    library.selectSource(.trash)
    library.deletePermanently([photo])
    try await waitUntil { !library.busy && !library.allDiscarded.contains { $0.id == photo.id } }
    #expect(await fake.deletedIdentifiers == ["asset/0"])
    #expect(library.photoLibraryPhotos.count == 1)
}

@Test @MainActor func photoLibraryPreviewLoadsThroughProviderAndExportMaterializes() async throws {
    let fixture = try PhotoLibraryFixture()
    defer { fixture.remove() }
    let fake = FakePhotoLibrary(libraryID: fixture.libraryID, assets: fixture.assets(count: 1),
                                jpeg: try PhotoLibraryFixture.jpegData())
    let photo = PhotoLibraryPathFixture.photo(fixture)
    let disk = DiskCache(root: fixture.cacheRoot.appending(path: "Preview", directoryHint: .isDirectory))
    disk.photoProvider = fake
    let thumbnail = await disk.load(photo.id, kind: .thumbnails)
    #expect(thumbnail != nil)
    let preview = await disk.load(photo.id, kind: .previews)
    #expect(preview?.image != nil)

    let destination = fixture.root.appending(path: "export", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let report = await PhotoExporter.run([photo], format: .originals, destination: destination,
                                         photoLibrary: fake)
    #expect(report.completed == 1 && report.failures.isEmpty)
    #expect(FileManager.default.fileExists(
        atPath: destination.appending(path: photo.name).path))
    #expect(FileManager.default.fileExists(atPath: photo.preview.path))
}


@Test @MainActor func photoLibraryLoadsCacheFirstAndRefreshesIncrementally() async throws {
    let fixture = try PhotoLibraryFixture()
    defer { fixture.remove() }
    let jpeg = try PhotoLibraryFixture.jpegData()

    let first = FakePhotoLibrary(libraryID: fixture.libraryID, assets: fixture.assets(count: 2), jpeg: jpeg)
    let firstLibrary = fixture.library(first)
    firstLibrary.includeICloudPhotos = true
    try await waitUntil { firstLibrary.photoLibraryStatus == .ready && firstLibrary.allPhotos.count == 2 }
    try await waitUntil { !firstLibrary.readingRatings }
    try await waitUntil { FileManager.default.fileExists(atPath: fixture.catalogFile.path) }
    firstLibrary.finish()

    // Second launch: one asset removed, one added; PhotoKit list is delayed so the
    // cached snapshot must appear first and unchanged asset/1 must be reused.
    let updatedAssets = fixture.assets(count: 3).filter { $0.identifier != "asset/0" }
    let second = FakePhotoLibrary(libraryID: fixture.libraryID, assets: updatedAssets,
                                  jpeg: jpeg, fetchDelayMilliseconds: 500)
    let secondLibrary = fixture.library(second)
    defer { secondLibrary.finish() }
    secondLibrary.includeICloudPhotos = true
    try await waitUntil {
        secondLibrary.photoLibraryStatus == .loading && secondLibrary.photoLibraryPhotos.count == 2
    }
    #expect(Set(secondLibrary.photoLibraryPhotos.map { PhotoLibraryPath.assetID(from: $0.id) ?? "" })
            == ["asset/0", "asset/1"])

    try await waitUntil { secondLibrary.photoLibraryStatus == .ready && !secondLibrary.readingRatings }
    let identifiers = Set(secondLibrary.photoLibraryPhotos.compactMap { PhotoLibraryPath.assetID(from: $0.id) })
    #expect(identifiers == ["asset/1", "asset/2"])
    #expect(secondLibrary.allPhotos.count == 2)
    let reused = await second.reusedIdentifiers
    #expect(reused == ["asset/1"])
    try await waitUntil { secondLibrary.photoLibraryStatus == .ready && secondLibrary.allPhotos.count == 2 }
}

private enum PhotoLibraryPathFixture {
    static func photo(_ fixture: PhotoLibraryFixture) -> Photo {
        let url = PhotoLibraryPath.url(libraryID: fixture.libraryID, assetID: "asset/0",
                                       filename: "IMG_0.JPG")
        return Photo(preview: url)
    }
}
