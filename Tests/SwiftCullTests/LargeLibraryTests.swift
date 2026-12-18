import Foundation
import SwiftUI
import Testing
@testable import SwiftCull

private func cachedRecord(_ fingerprint: FileFingerprint, rating: Int) -> MetadataRecord {
    MetadataRecord(fingerprint: fingerprint, rating: rating,
                   capture: .init(camera: "Test camera", lens: "50mm", day: "2026-12-15"),
                   sidecarChecked: true, coordinatesChecked: true)
}

@Test func metadataCacheMigratesOnceAndSerializesDeltas() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = MetadataCacheStore(root: root)
    let fingerprint = FileFingerprint(inode: 4, size: 100, modifiedSeconds: 12, modifiedNanoseconds: 37)
    let record = cachedRecord(fingerprint, rating: 4)
    let first = "/tmp/风景 '1'.jpg"
    let legacy = [first: record, "other": record, "untouched": record]
    try PropertyListEncoder().encode(legacy).write(to: root.appending(path: "metadata.plist"))
    var records = MetadataRecords(store.load())
    #expect(records[first]?.fingerprint == fingerprint)
    #expect(records.takeChanges().isEmpty)
    records[first]?.rating = 2
    records[first]?.rating = 1
    let delta = records.takeChanges()
    #expect(delta.count == 1)
    store.enqueue(delta)
    records["moved"] = records.removeValue(forKey: first)
    records.removeValue(forKey: "other")
    store.enqueue(records.takeChanges())
    store.flush()
    let reopened = MetadataCacheStore(root: root).load()
    #expect(reopened.count == 2)
    #expect(reopened["moved"]?.rating == 1)
    #expect(reopened["untouched"]?.rating == 4)
    #expect(reopened[first] == nil)
}

// SWIFTCULL_LARGE_TEST=1 swift test -c release --filter largeLibraryNavigation
@Test @MainActor func largeLibraryNavigation() async throws {
    let large = ProcessInfo.processInfo.environment["SWIFTCULL_LARGE_TEST"] == "1"
    let count = large ? 50_000 : 1_000
    let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let folder = root.appending(path: "photos", directoryHint: .isDirectory)
    let cache = root.appending(path: "cache", directoryHint: .isDirectory)
    let session = root.appending(path: "Library.json", directoryHint: .notDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    try await Task.detached {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var workspace = Workspace()
        workspace.add([folder], recursive: false)
        try workspace.save(to: session)
        let store = MetadataCacheStore(root: cache.appending(path: "Metadata", directoryHint: .isDirectory))
        let sample = RatingStore.executable.deletingLastPathComponent().appending(path: "t/images/ExifTool.jpg")
        let jpeg = try Data(contentsOf: sample)
        var records: [String: MetadataRecord] = [:]
        for i in 0..<count {
            let file = folder.appending(path: "photo-\(i).jpg", directoryHint: .notDirectory)
            try jpeg.write(to: file)
            let fingerprint = try #require(FileFingerprint.read(file))
            records[file.path] = cachedRecord(fingerprint, rating: i % 5)
        }
        store.enqueue(records)
        store.flush()
        if large {
            let path = folder.appending(path: "photo-1.jpg").path
            records[path]?.rating = 5
            let legacy = try ContinuousClock().measure {
                let data = try PropertyListEncoder().encode(records)
                try data.write(to: root.appending(path: "legacy.plist"), options: .atomic)
            }
            let incremental = ContinuousClock().measure {
                store.enqueue([path: records[path]])
                store.flush()
            }
            print("\(count) records, single edit, plist \(legacy), SQLite \(incremental)")
            records[path]?.rating = 1
            store.enqueue([path: records[path]])
            store.flush()
        }
    }.value
    let library = Library(sessionFile: session, disk: DiskCache(root: cache),
                          indexStore: SearchIndexStore(root: root.appending(path: "index")),
                          semantic: SemanticSearchManager(modelsDir: root.appending(path: "models")),
                          cardHistoryURL: root.appending(path: "history.json"))
    defer { library.finish() }
    library.grid = true
    let start = ContinuousClock.now
    library.start(arguments: [])
    let deadline = start + .seconds(large ? 180 : 30)
    while library.importing || library.readingRatings || library.searchIndexing {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(10))
    }
    let opened = start.duration(to: .now)
    try #require(library.items.count == count)
    #expect(library.ratings.count == count)
    #expect(library.storage.kept.count == count)
    library.searchQuery = "photo"
    #expect(library.matching && library.items.isEmpty)
    library.searchQuery = "missing"
    library.clearSearch()
    library.filter = PhotoFilter(rating: 3)
    while library.matching {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(library.items.count == count / 5)
    #expect(library.items.allSatisfy { library.ratings[$0.id] == 3 })
    library.beginSelection(all: true)
    #expect(library.exportPhotos.count == count / 5)
    library.pick(0, modifiers: [])
    #expect(library.exportPhotos.count == count / 5 - 1)
    library.endSelection()
    let navigating = ContinuousClock().measure {
        for i in 0..<200 {
            library.mode = i.isMultiple(of: 2) ? .export : .preview
            library.select(library.items.count - 1 - i)
            _ = library.lowStarRAWCounts
        }
    }
    #expect(library.workspace.position.photo == library.selected?.id)
    library.filter = PhotoFilter()
    let reference = library.photos[0]
    let near = library.photos[1]
    let far = library.photos[2]
    library.mergeSemanticVectors([reference.id: [1, 0], near.id: [1, 0], far.id: [0.8, 0.6]])
    library.findVisuallySimilar(to: reference)
    library.setVisualThreshold(0.6)
    library.setVisualThreshold(0.95)
    while library.visualSearching {
        try #require(ContinuousClock.now < deadline)
        try await Task.sleep(for: .milliseconds(2))
    }
    #expect(library.visualResults == [near])
    library.setVisualThreshold(0.6)
    library.clearSearch()
    await Task.yield()
    #expect(!library.visualSearchActive && library.items.count == count)
    if ProcessInfo.processInfo.environment["SWIFTCULL_UI_TEST"] == "1" {
        try await checkBrowserLayout(library)
    }
    #expect(library.issue == nil)
    print("\(count) JPEGs, cached startup \(opened), 200 filtered selections and mode changes \(navigating)")
}

@Test func workspacePositionSaveIsIncrementalAndKeepsOtherSections() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let session = root.appending(path: "Library.json")
    let folder = root.appending(path: "photos", directoryHint: .isDirectory)
    let photo = folder.appending(path: "a.jpg")
    var workspace = Workspace()
    workspace.add([folder], recursive: false)
    workspace.addresses = [photo.path: PhotoAddress(name: "A", formatted: "B", latitude: 1, longitude: 2)]
    workspace.coordinates = [photo.path: try #require(PhotoCoordinate(latitude: 1, longitude: 2))]
    workspace.position = Workspace.Position(photo: photo, index: 3, inBin: false, discarded: nil, binIndex: 0)
    let database = WorkspaceDatabase(file: Workspace.databaseFile(for: session))
    try database.overwrite(workspace)

    let position = Workspace.Position(photo: photo, index: 7, inBin: true, discarded: photo, binIndex: 2)
    try database.savePosition(position, scope: workspace.positionScope)
    let restored = try Workspace.read(from: session)
    #expect(restored.position == position)
    #expect(restored.addresses == workspace.addresses)
    #expect(restored.coordinates == workspace.coordinates)

    var updated = restored
    let changed = PhotoAddress(name: "C", formatted: "D", latitude: 3, longitude: 4)
    updated.addresses?[photo.path] = changed
    try database.save(updated)
    let reopened = try Workspace.read(from: session)
    #expect(reopened.addresses?[photo.path] == changed)
    #expect(reopened.position == position)
}

@Test func workspaceBackupIsDailyAndRolling() throws {
    let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let databaseURL = root.appending(path: "Edits.sqlite")
    let folder = root.appending(path: "photos", directoryHint: .isDirectory)
    var workspace = Workspace()
    workspace.add([folder], recursive: false)
    let database = WorkspaceDatabase(file: databaseURL)
    try database.overwrite(workspace)

    let day = Date(timeIntervalSince1970: 1_767_225_600)
    try WorkspaceBackup.backupIfNeeded(database: databaseURL, now: day)
    try WorkspaceBackup.backupIfNeeded(database: databaseURL, now: day.addingTimeInterval(3600))
    let directory = WorkspaceBackup.directory(for: databaseURL)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).count == 1)

    for offset in 1...3 {
        try WorkspaceBackup.backupIfNeeded(database: databaseURL, now: day.addingTimeInterval(Double(offset) * 86_400))
    }
    let backups = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "sqlite" }
    #expect(backups.count == WorkspaceBackup.keep)
    for backup in backups {
        #expect(try Workspace.read(from: backup).folders == workspace.folders)
    }
}

// Opt in on a Mac with a window server. Never order the test window on screen.
@MainActor private func checkBrowserLayout(_ library: Library) async throws {
    _ = NSApplication.shared
    library.mode = .preview
    library.grid = true
    library.select(0)
    let suite = "SwiftCull.Layout.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    func scrollViews(in view: NSView) -> [NSScrollView] {
        if let scroll = view as? NSScrollView { return [scroll] }
        return view.subviews.flatMap { scrollViews(in: $0) }
    }
    for size in [CGSize(width: 680, height: 490), CGSize(width: 1220, height: 820)] {
        for sidebar in [true, false] {
            defaults.set(sidebar, forKey: "showQuickFolders")
            let content = Browser(library: library, compact: .constant(size.width < 862), inspector: .constant(true))
                .defaultAppStorage(defaults)
            let host = NSHostingView(rootView: content)
            let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: .borderless,
                                  backing: .buffered, defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            host.layoutSubtreeIfNeeded()
            let grid = try #require(scrollViews(in: host).first { ($0.documentView?.frame.height ?? 0) > 4 * size.height })
            let clip = grid.contentView
            #expect(host.bounds.size == size)
            // NSScrollView may reserve extra space outside its clip view for the system scrollbar.
            let expectedWidth = size.width - (sidebar ? 273 : 0)
            #expect(abs(clip.bounds.width - expectedWidth) < 1)
            clip.scroll(to: CGPoint(x: 0, y: size.height * 2))
            grid.reflectScrolledClipView(clip)
            try await Task.sleep(for: .milliseconds(50))
            #expect(clip.bounds.minY > 0)
            print("Offscreen \(size) sidebar \(sidebar), visible width \(clip.bounds.width), scroll \(clip.bounds.minY)")
        }
    }
}
