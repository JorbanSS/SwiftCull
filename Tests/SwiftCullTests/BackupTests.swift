import Foundation
import Testing
@testable import SwiftCullKit

private func temporaryRoot() throws -> URL {
    let url = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: "SwiftCull-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ text: String, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
}

@Test @MainActor func folderBackupCopiesTreeThenSkipsUnchanged() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "照片/旅行", directoryHint: .isDirectory)
    try write("aaa", to: source.appending(path: "a.jpg"))
    try write("bbbb", to: source.appending(path: "子目录/b.nef"))
    try write("secret", to: source.appending(path: ".hidden"))
    try write("junk", to: source.appending(path: ".DS_Store"))
    let destination = root.appending(path: "backup/旅行", directoryHint: .isDirectory)

    let first = await BackupEngine.run(folder: source, destination: destination, manifest: [:]) { _, _ in }
    #expect(first.failures.isEmpty)
    #expect(first.total == 2)
    #expect(first.copied == 2)
    #expect(first.skipped == 0)
    #expect(first.manifest.count == 2)
    #expect(try Data(contentsOf: destination.appending(path: "a.jpg")) == Data("aaa".utf8))
    #expect(try Data(contentsOf: destination.appending(path: "子目录/b.nef")) == Data("bbbb".utf8))
    #expect(!FileManager.default.fileExists(atPath: destination.appending(path: ".hidden").path))
    #expect(!FileManager.default.fileExists(atPath: destination.appending(path: ".DS_Store").path))

    let second = await BackupEngine.run(folder: source, destination: destination, manifest: first.manifest) { _, _ in }
    #expect(second.copied == 0)
    #expect(second.skipped == 2)
    #expect(second.failures.isEmpty)

    try write("cccccc", to: source.appending(path: "a.jpg"))
    try write("new", to: source.appending(path: "子目录/new.jpg"))
    let third = await BackupEngine.run(folder: source, destination: destination, manifest: second.manifest) { _, _ in }
    #expect(third.copied == 2)
    #expect(third.skipped == 1)
    #expect(third.failures.isEmpty)
    #expect(try Data(contentsOf: destination.appending(path: "a.jpg")) == Data("cccccc".utf8))
    #expect(try Data(contentsOf: destination.appending(path: "子目录/new.jpg")) == Data("new".utf8))

    // Deleted remote file is copied again.
    let remote = destination.appending(path: "子目录/b.nef")
    try FileManager.default.removeItem(at: remote)
    let fourth = await BackupEngine.run(folder: source, destination: destination, manifest: third.manifest) { _, _ in }
    #expect(fourth.copied == 1)
    #expect(FileManager.default.fileExists(atPath: remote.path))

    // Removing from the source keeps the backup copy.
    try FileManager.default.removeItem(at: source.appending(path: "子目录/new.jpg"))
    let fifth = await BackupEngine.run(folder: source, destination: destination, manifest: fourth.manifest) { _, _ in }
    #expect(fifth.copied == 0)
    #expect(FileManager.default.fileExists(atPath: destination.appending(path: "子目录/new.jpg").path))
}

@Test func folderBackupSkipsDestinationNestedInsideSource() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "photos", directoryHint: .isDirectory)
    try write("original", to: source.appending(path: "a.jpg"))
    let destination = source.appending(path: "nested/SwiftCull 备份", directoryHint: .isDirectory)
    let first = await BackupEngine.run(folder: source, destination: destination, manifest: [:]) { _, _ in }
    #expect(first.failures.isEmpty)
    #expect(first.copied == 1)
    let second = await BackupEngine.run(folder: source, destination: destination, manifest: first.manifest) { _, _ in }
    #expect(second.copied == 0)
    #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "nested").path))
}

@Test func folderBackupReportsUnwritableDestination() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "photos", directoryHint: .isDirectory)
    try write("a", to: source.appending(path: "a.jpg"))
    let blocker = root.appending(path: "blocked", directoryHint: .notDirectory)
    try write("file", to: blocker)
    let outcome = await BackupEngine.run(folder: source, destination: blocker, manifest: [:]) { _, _ in }
    #expect(outcome.copied == 0)
    #expect(!outcome.failures.isEmpty)
}

@Test func folderBackupHonorsCancellation() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let source = root.appending(path: "photos", directoryHint: .isDirectory)
    try write("a", to: source.appending(path: "a.jpg"))
    try write("b", to: source.appending(path: "b.jpg"))
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    let outcome = await Task {
        withUnsafeCurrentTask { $0?.cancel() }
        return await BackupEngine.run(folder: source, destination: destination, manifest: [:]) { _, _ in }
    }.value
    #expect(outcome.cancelled)
    #expect(outcome.copied == 0)
    #expect(!FileManager.default.fileExists(atPath: destination.appending(path: "a.jpg").path))
}

@Test func folderDirectoryDisambiguatesEqualNames() {
    let root = URL(filePath: "/tmp/backup-root", directoryHint: .isDirectory)
    let a = URL(filePath: "/photos/a/2024", directoryHint: .isDirectory)
    let b = URL(filePath: "/photos/b/2024", directoryHint: .isDirectory)
    let photos = DataBackup.photosDirectory(root: root)
    let base = photos.appending(path: "2024", directoryHint: .isDirectory)
    let records = [a.path: FolderBackupRecord(folder: a.path, destination: root.path,
                                              photosDirectory: base.path, lastSuccess: nil,
                                              lastError: nil, fileCount: 0, totalBytes: 0)]
    let first = BackupEngine.folderDirectory(folder: a, root: root, records: records)
    let second = BackupEngine.folderDirectory(folder: b, root: root, records: records)
    #expect(first.path == base.path)
    #expect(second.path != base.path)
    #expect(second.path.hasPrefix(photos.path + "/2024-"))
    #expect(BackupEngine.folderDirectory(folder: b, root: root, records: records).path == second.path)
}

@Test func backupStoreRoundTrip() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = BackupStore(file: root.appending(path: "Backup.sqlite"))
    let folder = "/photos/a"
    let manifest: [String: BackupFileStamp] = [
        "a.jpg": BackupFileStamp(size: 3, mtime: 100),
        "sub/b.nef": BackupFileStamp(size: 4, mtime: 200)
    ]
    let success = Date(timeIntervalSince1970: 1_000)
    try store.save(folder: folder, destination: "/backup", photosDirectory: "/backup/图片/a",
                   manifest: manifest, successDate: success, error: nil)
    let records = try store.records()
    #expect(records[folder]?.fileCount == 2)
    #expect(records[folder]?.totalBytes == 7)
    #expect(records[folder]?.lastSuccess == success)
    #expect(records[folder]?.lastError == nil)
    #expect(try store.manifest(folder: folder) == manifest)

    // A failed run keeps the previous manifest and success date.
    try store.save(folder: folder, destination: "/backup", photosDirectory: "/backup/图片/a",
                   manifest: nil, successDate: nil, error: "空间不足")
    let failed = try store.records()[folder]
    #expect(failed?.lastError == "空间不足")
    #expect(failed?.lastSuccess == success)
    #expect(failed?.fileCount == 2)
    #expect(try store.manifest(folder: folder) == manifest)

    // A later success replaces the manifest and clears the error.
    let updated = ["a.jpg": BackupFileStamp(size: 9, mtime: 300)]
    try store.save(folder: folder, destination: "/backup", photosDirectory: "/backup/图片/a",
                   manifest: updated, successDate: Date(timeIntervalSince1970: 2_000), error: nil)
    let saved = try store.records()[folder]
    #expect(saved?.lastError == nil)
    #expect(saved?.fileCount == 1)
    #expect(saved?.totalBytes == 9)
    #expect(try store.manifest(folder: folder) == updated)

    try store.remove(folder: folder)
    #expect(try store.records()[folder] == nil)
    #expect(try store.manifest(folder: folder).isEmpty)
}

@Test @MainActor func backupDestinationBookmarkRoundTrip() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let suite = "SwiftCullBackupTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    #expect(BackupDestination.load(defaults: defaults) == nil)
    let destination = root.appending(path: "iCloud 备份", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    #expect(BackupDestination.save(destination, defaults: defaults))
    #expect(BackupDestination.load(defaults: defaults)?.path == destination.path)
    BackupDestination.clear(defaults: defaults)
    #expect(BackupDestination.load(defaults: defaults) == nil)
    if let iCloud = BackupDestination.iCloudDrive {
        #expect(BackupDestination.isICloudDrive(iCloud.appending(path: "SwiftCull 备份", directoryHint: .isDirectory)))
        #expect(!BackupDestination.isICloudDrive(root))
    }
}

@Test func dataBackupSnapshotsRestoreAndRejectInvalid() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "state", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let database = directory.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
    let backupRoot = root.appending(path: "backup", directoryHint: .isDirectory)

    let folderA = URL(filePath: "/photos/a", directoryHint: .isDirectory)
    let folderB = URL(filePath: "/photos/b", directoryHint: .isDirectory)
    let writer = WorkspaceDatabase(file: database)
    try writer.overwrite(Workspace(folders: [.init(url: folderA, recursive: true)], active: folderA))
    writer.close()
    try write("[]", to: directory.appending(path: "GPXTracks.json"))
    try write("{}", to: directory.appending(path: "CardLedger.json"))

    let date1 = Date(timeIntervalSince1970: 1_700_000_000)
    let snapshot = try DataBackup.backup(database: database, directory: directory, root: backupRoot, date: date1)
    let fm = FileManager.default
    #expect(fm.fileExists(atPath: snapshot.appending(path: "Edits.sqlite").path))
    #expect(fm.fileExists(atPath: snapshot.appending(path: "GPXTracks.json").path))
    #expect(fm.fileExists(atPath: snapshot.appending(path: "CardLedger.json").path))
    #expect(!fm.fileExists(atPath: snapshot.appending(path: "StatsLedger.json").path))

    // Mutate the durable data after the backup.
    let modifier = WorkspaceDatabase(file: database)
    try modifier.overwrite(Workspace(folders: [.init(url: folderA, recursive: true),
                                               .init(url: folderB, recursive: true)], active: folderB))
    modifier.close()
    try write("[1]", to: directory.appending(path: "GPXTracks.json"))
    try write("later", to: directory.appending(path: "StatsLedger.json"))

    try DataBackup.restore(snapshot: snapshot, directory: directory, database: database)
    let restored = try WorkspaceDatabase(file: database).loadExisting()
    #expect(restored.folders.map(\.url) == [folderA])
    #expect(try Data(contentsOf: directory.appending(path: "GPXTracks.json")) == Data("[]".utf8))
    #expect(!fm.fileExists(atPath: directory.appending(path: "StatsLedger.json").path))
    #expect(fm.fileExists(atPath: directory.appending(path: "CardLedger.json").path))

    // Snapshot without a database is rejected and leaves the current database intact.
    let invalid = root.appending(path: "invalid", directoryHint: .isDirectory)
    try fm.createDirectory(at: invalid, withIntermediateDirectories: true)
    #expect(throws: (any Error).self) {
        try DataBackup.restore(snapshot: invalid, directory: directory, database: database)
    }
    let unchanged = try WorkspaceDatabase(file: database).loadExisting()
    #expect(unchanged.folders.map(\.url) == [folderA])
}

@Test func dataBackupPrunesOldSnapshots() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let directory = root.appending(path: "empty", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let database = directory.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
    let backupRoot = root.appending(path: "backup", directoryHint: .isDirectory)
    var created: [URL] = []
    for index in 0..<(DataBackup.keep + 2) {
        let date = Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
        created.append(try DataBackup.backup(database: database, directory: directory, root: backupRoot, date: date))
    }
    let snapshots = DataBackup.snapshots(root: backupRoot)
    #expect(snapshots.count == DataBackup.keep)
    #expect(snapshots.first?.url.path == created.last?.path)
    #expect(!FileManager.default.fileExists(atPath: created[0].path))
    #expect(!FileManager.default.fileExists(atPath: created[1].path))
}

@Test @MainActor func backupManagerRunsFolderBackupAndPersists() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appending(path: "state", directoryHint: .isDirectory)
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    let source = root.appending(path: "photos/旅行", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try write("aaa", to: source.appending(path: "a.jpg"))
    try write("bbbb", to: source.appending(path: "b.nef"))
    let suite = "SwiftCullBackupManagerTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let activity = BackgroundActivity()
    let manager = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    manager.reload()
    #expect(manager.destination == nil)
    manager.setDestination(destination)
    manager.backupFolder(source)

    var finalStatus: FolderBackupStatus?
    for _ in 0..<400 {
        finalStatus = manager.status(for: source)
        if case .synced = finalStatus { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    guard case .synced(_, let count)? = finalStatus else {
        Issue.record("备份未完成：\(String(describing: finalStatus))")
        return
    }
    #expect(count == 2)
    let expected = DataBackup.photosDirectory(root: destination).appending(path: "旅行", directoryHint: .isDirectory)
    #expect(try Data(contentsOf: expected.appending(path: "a.jpg")) == Data("aaa".utf8))
    #expect(manager.message != nil)
    #expect(BackupFinderTag.isMarked(source))

    // A fresh manager reads the persisted destination bookmark and records.
    let reopened = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    reopened.reload()
    #expect(reopened.destination?.path == destination.path)
    guard case .synced(_, let storedCount)? = reopened.status(for: source) else {
        Issue.record("重新载入后缺少已备份状态")
        return
    }
    #expect(storedCount == 2)
    #expect(reopened.backedUpDirectory(for: source)?.standardizedFileURL.path == expected.standardizedFileURL.path)
}

@Test @MainActor func backupManagerRunsDataBackupAndListsSnapshots() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appending(path: "state", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let database = state.appending(path: "Edits.sqlite", directoryHint: .notDirectory)
    let writer = WorkspaceDatabase(file: database)
    try writer.overwrite(Workspace(folders: [.init(url: URL(filePath: "/photos/a", directoryHint: .isDirectory), recursive: true)]))
    writer.close()
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    let suite = "SwiftCullBackupManagerDataTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let activity = BackgroundActivity()
    let manager = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    manager.setDestination(destination)
    manager.backupData()
    for _ in 0..<400 {
        if !manager.dataSnapshots.isEmpty, !manager.isWorking { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(manager.dataSnapshots.count == 1)
    #expect(manager.dataSnapshots.first?.hasDatabase == true)
    #expect(manager.dataSnapshots.first?.fileCount == 1)
}

@Test @MainActor func backupFinderTagMarksAndPreservesUserTags() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = root.appending(path: "旅行", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    // Existing user tag is preserved.
    try (folder as NSURL).setResourceValue(["我的标签"], forKey: .tagNamesKey)
    #expect(!BackupFinderTag.isMarked(folder))
    #expect(BackupFinderTag.mark(folder))
    #expect(BackupFinderTag.isMarked(folder))
    let tags = (try folder.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    #expect(tags.contains("我的标签"))
    // Marking again is idempotent.
    #expect(BackupFinderTag.mark(folder))
    let after = (try folder.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    #expect(after.count == tags.count)
    #expect(BackupFinderTag.unmark(folder))
    #expect(!BackupFinderTag.isMarked(folder))
    let remaining = (try folder.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    #expect(remaining.contains("我的标签"))
}

@Test @MainActor func backupManagerCancelsBackupAndRemovesRecord() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appending(path: "state", directoryHint: .isDirectory)
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    let source = root.appending(path: "photos/旅行", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try write("aaa", to: source.appending(path: "a.jpg"))
    let suite = "SwiftCullBackupCancelTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let activity = BackgroundActivity()
    let manager = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    manager.setDestination(destination)
    manager.backupFolder(source)
    for _ in 0..<400 {
        if case .synced? = manager.status(for: source) { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(BackupFinderTag.isMarked(source))
    let backupFile = DataBackup.photosDirectory(root: destination)
        .appending(path: "旅行", directoryHint: .isDirectory)
        .appending(path: "a.jpg", directoryHint: .notDirectory)
    #expect(FileManager.default.fileExists(atPath: backupFile.path))

    manager.cancelBackup(folder: source, deleteRemote: false)
    #expect(manager.status(for: source) == nil)
    #expect(!manager.hasBackupRecord(for: source))
    #expect(!BackupFinderTag.isMarked(source))
    // Existing backup files are kept.
    #expect(FileManager.default.fileExists(atPath: backupFile.path))
    // The stored record is gone on a fresh load.
    for _ in 0..<100 {
        let reopened = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
        reopened.reload()
        if reopened.status(for: source) == nil { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    let reopened = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    reopened.reload()
    #expect(reopened.status(for: source) == nil)
    // Kept-cloud cancellation stays listed in Settings with its record intact.
    let kept = reopened.cloudFolders.first { $0.folder == source.standardizedFileURL.path }
    #expect(kept?.keptOnly == true)
    #expect(reopened.hasBackupRecord(for: source) == false)

    // Deleting the kept cloud copy from Settings removes the record and the files.
    reopened.cancelBackup(folder: source, deleteRemote: true)
    for _ in 0..<200 {
        if !FileManager.default.fileExists(atPath: backupFile.path) { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(!FileManager.default.fileExists(atPath: backupFile.path))
    #expect(reopened.cloudFolders.isEmpty)
}

@Test @MainActor func backupManagerDeleteRemoteRemovesCloudCopiesAndKeepsOtherFolders() async throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let state = root.appending(path: "state", directoryHint: .isDirectory)
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    let first = root.appending(path: "photos/旅行", directoryHint: .isDirectory)
    let second = root.appending(path: "photos/家庭", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try write("a", to: first.appending(path: "a.jpg"))
    try write("b", to: second.appending(path: "b.jpg"))
    let suite = "SwiftCullBackupDeleteTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let activity = BackgroundActivity()
    let manager = BackupManager(databaseDirectory: state, activity: activity, defaults: defaults)
    manager.setDestination(destination)
    manager.backupAll([first, second])
    for _ in 0..<400 {
        if case .synced? = manager.status(for: first), case .synced? = manager.status(for: second) { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(manager.cloudFolders.count == 2)
    let photos = DataBackup.photosDirectory(root: destination)
    let firstCopy = photos.appending(path: "旅行", directoryHint: .isDirectory)
    let secondCopy = photos.appending(path: "家庭", directoryHint: .isDirectory)
    #expect(FileManager.default.fileExists(atPath: firstCopy.path))
    #expect(FileManager.default.fileExists(atPath: secondCopy.appending(path: "b.jpg").path))

    manager.requestCancelBackup(folder: first)
    #expect(manager.cancelCandidate?.standardizedFileURL.path == first.standardizedFileURL.path)
    manager.cancelBackup(folder: first, deleteRemote: true)
    #expect(manager.cancelCandidate == nil)
    #expect(!manager.hasBackupRecord(for: first))
    #expect(!BackupFinderTag.isMarked(first))
    for _ in 0..<200 {
        if !FileManager.default.fileExists(atPath: firstCopy.path) { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(!FileManager.default.fileExists(atPath: firstCopy.path))
    #expect(FileManager.default.fileExists(atPath: secondCopy.appending(path: "b.jpg").path))
    #expect(BackupFinderTag.isMarked(second))
    #expect(manager.cloudFolders.map(\.folder) == [second.standardizedFileURL.path])
}

@Test @MainActor func backupFolderIconIsAppliedToCreatedBackupFolders() throws {
    let root = try temporaryRoot()
    defer { try? FileManager.default.removeItem(at: root) }
    let destination = root.appending(path: "backup", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: DataBackup.dataDirectory(root: destination), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: DataBackup.photosDirectory(root: destination), withIntermediateDirectories: true)
    BackupFolderIcon.apply(root: destination)
    let fm = FileManager.default
    let container = DataBackup.container(root: destination)
    #expect(fm.fileExists(atPath: container.appending(path: "Icon\r").path))
    for subfolder in [DataBackup.photosDirectory(root: destination),
                      DataBackup.dataDirectory(root: destination)] {
        #expect(!fm.fileExists(atPath: subfolder.appending(path: "Icon\r").path))
    }
}
