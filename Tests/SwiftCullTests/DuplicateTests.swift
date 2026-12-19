import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private struct DuplicateFixture {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullDup-\(UUID())", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }

    var session: URL { root.appending(path: ".state/Edits.sqlite") }
    var cardHistory: URL { root.appending(path: ".state/CardHistory.json") }
    var cacheRoot: URL { root.appending(path: ".cache", directoryHint: .isDirectory) }

    @MainActor func library() -> Library {
        Library(sessionFile: session, disk: DiskCache(root: cacheRoot), cardHistoryURL: cardHistory)
    }

    func jpeg(_ name: String, width: Int = 64, height: Int = 48) throws -> URL {
        let url = root.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let context = try #require(CGContext(data: nil, width: width, height: height,
            bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(
            url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    func copy(_ source: URL, to name: String) throws -> URL {
        let target = root.appending(path: name, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: target)
        return target
    }

    @MainActor
    func settle(_ library: Library) async throws {
        let deadline = ContinuousClock.now + .seconds(12)
        while library.importing || library.busy || library.smartFolderRefreshing {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(library.issue == nil, "\(library.issue ?? "")")
    }
}

@Test func duplicateScannerMatchesByteIdenticalFilesWithSHA256() throws {
    let f = try DuplicateFixture()
    defer { f.remove() }
    let original = f.root.appending(path: "a.jpg")
    try Data(repeating: 0x41, count: 128).write(to: original)
    let copyA = try f.copy(original, to: "copy/a.jpg")
    let copyB = try f.copy(original, to: "copy/b.jpg")
    let sameSizeDifferent = f.root.appending(path: "different.jpg")
    try Data(repeating: 0x42, count: 128).write(to: sameSizeDifferent)
    let unique = f.root.appending(path: "unique.jpg")
    try Data(repeating: 0x41, count: 129).write(to: unique)

    // The same path supplied twice must only be counted once.
    let result = try DuplicateScanner.scan(files: [original, copyA, copyB, original, sameSizeDifferent, unique])
    #expect(result.scannedFiles == 5)
    #expect(result.hashedFiles == 4)
    #expect(result.groups.count == 1)
    let group = try #require(result.groups.first)
    #expect(group.files == [original, copyA, copyB].sorted {
        $0.path.localizedStandardCompare($1.path) == .orderedAscending
    })
    #expect(group.sha256 == (try FileHash.sha256(original)))
    #expect(group.byteCount == 128)
    #expect(result.duplicateFileCount == 2)
    #expect(result.reclaimableBytes == 256)
}

@Test func duplicateScannerReportsNoGroupsForSameSizeDifferentContent() throws {
    let f = try DuplicateFixture()
    defer { f.remove() }
    let a = f.root.appending(path: "a.bin")
    let b = f.root.appending(path: "b.bin")
    try Data(repeating: 0x01, count: 64).write(to: a)
    try Data(repeating: 0x02, count: 64).write(to: b)
    let result = try DuplicateScanner.scan(files: [a, b])
    #expect(result.groups.isEmpty)
    #expect(result.hashedFiles == 2)
    #expect(result.scannedFiles == 2)
}

@Test func duplicateScannerHonorsCancellation() async throws {
    let f = try DuplicateFixture()
    defer { f.remove() }
    let a = f.root.appending(path: "a.bin")
    let b = f.root.appending(path: "b.bin")
    try Data(repeating: 0x03, count: 64).write(to: a)
    try Data(repeating: 0x03, count: 64).write(to: b)
    let task = Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return try DuplicateScanner.scan(files: [a, b])
    }
    await #expect(throws: CancellationError.self) {
        _ = try await task.value
    }
}

@Test @MainActor func libraryDuplicateFinderDetectsAndMovesDuplicatesToRecycleBin() async throws {
    let f = try DuplicateFixture()
    defer { f.remove() }
    let folder = f.root.appending(path: "photos", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let original = try f.jpeg("photos/a.jpg")
    _ = try f.copy(original, to: "photos/folder/a copy.jpg")
    _ = try f.jpeg("photos/b.jpg", width: 80, height: 60)

    let library = f.library()
    defer { library.finish() }
    library.open(folder, recursive: true)
    try await f.settle(library)
    #expect(library.allPhotos.count == 3)

    library.findDuplicateFiles()
    try await waitForDuplicates(library)
    let result = try #require(library.duplicateResult)
    #expect(result.groups.count == 1)
    let group = try #require(result.groups.first)
    #expect(group.files.count == 2)
    #expect(group.sha256 == (try FileHash.sha256(original)))

    library.removeDuplicateFiles(Array(group.files.dropFirst()))
    let deadline = ContinuousClock.now + .seconds(12)
    while library.duplicateRemoving || library.duplicateScanning || library.duplicateResult == nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
    try await f.settle(library)
    #expect(library.allPhotos.count == 2)
    #expect(library.allDiscarded.count == 1)
    #expect(library.duplicateResult?.groups.isEmpty == true)
    #expect(library.issue == nil)
}

@MainActor
private func waitForDuplicates(_ library: Library) async throws {
    let deadline = ContinuousClock.now + .seconds(12)
    while library.duplicateScanning || library.duplicateResult == nil {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(20))
    }
}
