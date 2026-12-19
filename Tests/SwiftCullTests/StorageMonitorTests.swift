import Foundation
import Testing
@testable import SwiftCullKit

private func writeBytes(_ count: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try Data(repeating: 0x5A, count: count).write(to: url)
}

@Test func storageMonitorPartitionsOwnedUsageWithoutDoubleCounting() throws {
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCullStorage-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let cache = root.appending(path: "Caches/SwiftCull", directoryHint: .isDirectory)
    let search = cache.appending(path: "Search", directoryHint: .isDirectory)
    let support = root.appending(path: "Support/SwiftCull", directoryHint: .isDirectory)
    let models = support.appending(path: "Models", directoryHint: .isDirectory)
    let database = support.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
    let backups = WorkspaceBackup.directory(for: database)

    try writeBytes(100, to: cache.appending(path: "Thumbnails/a.scache"))
    try writeBytes(200, to: cache.appending(path: "Previews/b.scache"))
    try writeBytes(300, to: search.appending(path: "c.sindex"))
    try writeBytes(400, to: cache.appending(path: "Metadata/metadata.sqlite"))
    try writeBytes(500, to: models.appending(path: "siglip/ImageEncoder.bin"))
    try writeBytes(600, to: database)
    try writeBytes(40, to: support.appending(path: "Edits.sqlite-wal"))
    try writeBytes(50, to: support.appending(path: "Edits.sqlite-shm"))
    try writeBytes(700, to: backups.appending(path: "Edits-2026-01-01.sqlite"))
    try writeBytes(800, to: support.appending(path: "StatsLedger.json"))
    try writeBytes(900, to: cache.appending(path: "misc.tmp"))

    let locations = StorageLocations(cacheRoot: cache, searchRoot: search,
                                     supportDirectory: support, databaseFile: database,
                                     modelsDirectory: models)
    let snapshot = StorageMonitor.appStorage(locations)
    #expect(snapshot.bytes(.thumbnails) == 100)
    #expect(snapshot.bytes(.previews) == 200)
    #expect(snapshot.bytes(.searchIndex) == 300)
    #expect(snapshot.bytes(.metadataCache) == 400)
    #expect(snapshot.bytes(.model) == 500)
    #expect(snapshot.bytes(.database) == 690)
    #expect(snapshot.bytes(.backups) == 700)
    #expect(snapshot.bytes(.settings) == 800)
    #expect(snapshot.bytes(.otherCache) == 900)
    #expect(snapshot.totalBytes == 4_590)
    #expect(snapshot.component(.searchIndex)?.fileCount == 1)
    #expect(snapshot.components.count == AppStoragePart.allCases.count)
}

@Test func storageMonitorListsLocalDisksWithConsistentCapacity() throws {
    let disks = StorageMonitor.disks()
    #expect(!disks.isEmpty)
    let root = try #require(disks.first { $0.isRoot })
    #expect(root.totalBytes > 0)
    #expect(root.availableBytes >= 0)
    #expect(root.availableBytes <= root.totalBytes)
    #expect(root.usedBytes >= 0)
    #expect(abs(root.usedFraction + root.availableFraction - 1) < 0.0001)
    for disk in disks {
        #expect(disk.totalBytes > 0)
        #expect(disk.availableBytes >= 0 && disk.availableBytes <= disk.totalBytes)
        #expect(!disk.name.isEmpty && !disk.mountPath.isEmpty)
    }
}

@Test func storageMonitorDistributesSwiftCullFootprintAcrossDisks() {
    let rootDisk = DiskUsage(id: "root", name: "Macintosh HD", mountPath: "/",
                             totalBytes: 1_000_000, availableBytes: 600_000,
                             isRoot: true, isRemovable: false)
    let external = DiskUsage(id: "ext", name: "Ext", mountPath: "/Volumes/Ext",
                             totalBytes: 500_000, availableBytes: 100_000,
                             isRoot: false, isRemovable: false)
    let snapshot = AppStorageSnapshot(components: [
        AppStorageComponent(part: .thumbnails, bytes: 100, fileCount: 1),
        AppStorageComponent(part: .previews, bytes: 200, fileCount: 1),
        AppStorageComponent(part: .searchIndex, bytes: 300, fileCount: 1),
        AppStorageComponent(part: .metadataCache, bytes: 400, fileCount: 1),
        AppStorageComponent(part: .model, bytes: 500, fileCount: 1),
        AppStorageComponent(part: .database, bytes: 600, fileCount: 1),
        AppStorageComponent(part: .backups, bytes: 700, fileCount: 1),
        AppStorageComponent(part: .settings, bytes: 800, fileCount: 1),
        AppStorageComponent(part: .otherCache, bytes: 900, fileCount: 1)
    ])
    let locations = StorageLocations(
        cacheRoot: URL(filePath: "/tmp/cache"),
        searchRoot: URL(filePath: "/tmp/cache/Search"),
        supportDirectory: URL(filePath: "/Volumes/Ext/SwiftCull"),
        databaseFile: URL(filePath: "/Volumes/Ext/SwiftCull/Edits.sqlite"),
        modelsDirectory: URL(filePath: "/Volumes/Ext/SwiftCull/Models"))
    let footprint = StorageMonitor.appFootprint(snapshot: snapshot, locations: locations,
                                               disks: [external, rootDisk])
    #expect(footprint["root"] == 1_900)
    #expect(footprint["ext"] == 2_600)
    #expect((footprint["root"] ?? 0) + (footprint["ext"] ?? 0) == snapshot.totalBytes)
}
