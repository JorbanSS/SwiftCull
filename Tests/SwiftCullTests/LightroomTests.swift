import Foundation
import Testing
@testable import SwiftCullKit

private struct SyncFixture {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let store: EditStore
    let bridge: LightroomBridge
    let photo: Photo
    var request: URL { root.appending(path: "Lightroom/request.tsv") }
    var response: URL { root.appending(path: "Lightroom/response.tsv") }

    init() throws {
        store = EditStore(session: root.appending(path: "Edits.sqlite"))
        bridge = LightroomBridge(store: store)
        photo = Photo(preview: root.appending(path: "源%.JPG"), raw: root.appending(path: "源%.NEF"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for file in photo.files { try Data("sample".utf8).write(to: file) }
    }

    func tick() async throws -> LightroomBridge.Result {
        try await bridge.poll(photos: [photo], revision: 1, selected: photo, priority: [photo])
    }

    func reply(_ rows: String = "", folders: [String]? = nil, inventory: [String]? = nil,
                addResults: [(String, String)] = []) throws {
        let token = try #require(String(contentsOf: request, encoding: .utf8).split(separator: "\n").first?.split(separator: "\t").first)
        var header = token + "\tok\t"
        let items = inventory ?? (folders ?? []).map { "F\t" + LightroomBridge.escape($0) }
        var body = ""
        if token.hasSuffix("-af") {
            header += "\tmanifest\t\(items.count)\tadd"
            body = items.map { $0 + "\n" }.joined()
            for (path, status) in addResults {
                body += "A\t" + LightroomBridge.escape(path) + "\t" + status + "\n"
            }
        } else if let folders {
            let value = folders.joined(separator: "\n")
                .replacingOccurrences(of: "%", with: "%25")
                .replacingOccurrences(of: "\n", with: "%0A")
            header += "\t" + value
        }
        try Data((header + "\n" + body + rows).utf8).write(to: response, options: .atomic)
    }
}

@Test func lightroomSyncPreservesConcurrentLocalFieldsAndRejectsStaleResponses() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    try f.store.write(["rating": "4", "location": "福州\t100%\nA"], to: f.photo)
    _ = try await f.tick()
    try f.reply()
    _ = try await f.tick()
    let request = try String(contentsOf: f.request, encoding: .utf8)
    #expect(request.contains("源%25.NEF") && request.contains("!4\t-\t-\t!福州%09100%25%0AA"))
    #expect(request.split(separator: "\n").count == 2)
    try f.store.write(["rating": "5"], to: f.photo)
    try f.reply("0\t=4\t=Purple\t=-1\t=福州%09100%25%0AA\t=25.6,-90\t=-8\n")
    let changes = try await f.tick().changes
    #expect(changes.count == 1)
    let edit = try f.store.read(f.photo)
    #expect(edit.pending == ["rating"])
    let meta = edit.applying()
    #expect(meta.rating == 5 && meta.colorLabel == .purple && meta.flag == .rejected)
    #expect(meta.location == "福州\t100%\nA" && meta.altitude == -8 && meta.longitude == -90)
    #expect(try await f.tick().changes.isEmpty)
    try f.reply("0\t=5\t=\t=0\t=\t=\t=\n")
    _ = try await f.tick()
    let cleared = try f.store.read(f.photo)
    #expect(cleared.pending.isEmpty && cleared.applying().latitude == nil && cleared.applying().colorLabel == nil)
    #expect(!SidecarStore.exists(for: f.photo.id))
    await f.bridge.stop()
    #expect(!FileManager.default.fileExists(atPath: f.request.path))
    #expect(!FileManager.default.fileExists(atPath: f.response.path))
}

@Test func lightroomInvalidReplyRollsBackAndOfflineEditsSurvive() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    try f.store.write(["pick": "1"], to: f.photo)
    _ = try await f.tick()
    try f.reply()
    _ = try await f.tick()
    try f.reply("0\t=2\t=Green\t=1\t=\t=\t=\n1\t=5\t=\t=0\t=\t=\t=\n")
    await #expect(throws: (any Error).self) { try await f.tick() }
    let reopened = EditStore(session: f.root.appending(path: "Edits.sqlite"))
    let edit = try reopened.read(f.photo)
    #expect(edit.pending == ["pick"] && edit.values == ["pick": "1"])
    _ = try reopened.markDiscarded([f.photo])
    #expect(try reopened.read(f.photo) == edit)
    _ = try reopened.processTrash([f.photo], restoring: true, storage: StorageIndex())
    #expect(try reopened.read(f.photo) == edit)
    try Data("replacement".utf8).write(to: f.photo.id, options: .atomic)
    #expect(try reopened.read(f.photo).values.isEmpty)
}

@Test func lightroomFolderSyncAddsOnlyNewFoldersAndHonorsManualRemoval() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    _ = try await f.tick()
    let root = f.root.standardizedFileURL
    let first = root.appending(path: "2026年/夏", directoryHint: .isDirectory)
    let second = root.appending(path: "2026年/秋", directoryHint: .isDirectory)
    try f.reply(folders: [first.path, second.path])
    let parsed = try #require(try await f.tick().folders)
    #expect(parsed.map(\.path) == [first.path, second.path])

    var workspace = Workspace()
    let added = workspace.syncLightroomFolders(parsed)
    #expect(Set(added.added.map(\.path)) == [first.path, second.path] && added.changed)
    #expect(workspace.folders.allSatisfy { !$0.recursive })
    let unchanged = workspace.syncLightroomFolders(parsed)
    #expect(unchanged.added.isEmpty && !unchanged.changed)

    workspace.remove(try #require(workspace.folders.first { $0.id.path == first.path }))
    let afterManualRemoval = workspace.syncLightroomFolders(parsed)
    #expect(afterManualRemoval.added.isEmpty && !afterManualRemoval.changed)
    #expect(workspace.folders.map(\.id.path) == [second.path])

    let third = root.appending(path: "2027年", directoryHint: .isDirectory)
    let next = workspace.syncLightroomFolders([first, second, third])
    #expect(next.added.map(\.path) == [third.path] && next.changed)
    let restored = try JSONDecoder().decode(Workspace.self, from: JSONEncoder().encode(workspace))
    #expect(restored.lightroomFolders == workspace.lightroomFolders)
    try workspace.save(to: f.store.file)
    var reopened = try Workspace.read(from: f.store.file)
    _ = reopened.syncLightroomFolders([], members: [:])
    _ = reopened.syncLightroomFolders([first], members: [first.path: []])
    #expect(!reopened.folders.contains { $0.url == first })

    var recursive = Workspace()
    recursive.add([root], recursive: true)
    let covered = recursive.syncLightroomFolders([first, second])
    #expect(covered.added.isEmpty && covered.changed)
    #expect(recursive.folders.count == 1 && recursive.folders[0].recursive)
}

@Test func lightroomInventoryTracksMembershipAndPreservesLocalTrash() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    let root = f.root.standardizedFileURL
    let raw = try #require(f.photo.raw)
    let jpg = f.photo.preview
    _ = try await f.tick()
    try f.reply(inventory: [
        "F\t" + LightroomBridge.escape(root.path),
        "P\t" + LightroomBridge.escape(raw.lastPathComponent),
    ])
    let result = try await f.tick()
    let folders = try #require(result.folders)
    let members = try #require(result.members)
    var workspace = Workspace()
    #expect(workspace.syncLightroomFolders(folders, members: members).needsScan)
    try workspace.save(to: f.store.file)
    workspace = try Workspace.read(from: f.store.file)
     #expect(workspace.lightroomKnown?[root.path] == members[root.path])
    let initial = try Catalog.scan(workspace.folders, store: f.store,
                                   lightroomRemoved: workspace.lightroomRemoved ?? [:])
    let pair = try #require(initial.allPhotos.first)
    #expect(pair.files.count == 2)
    #expect(workspace.lightroomAdditions(for: initial.allPhotos, storage: initial.storage) == [PhotoPath.canonical(jpg)])
    let both = [root.path: Set(f.photo.files.map(\.lastPathComponent))]
    #expect(!workspace.syncLightroomFolders(folders, members: both).needsScan)
    #expect(workspace.lightroomAdditions(for: initial.allPhotos, storage: initial.storage).isEmpty)
    _ = try f.store.markDiscarded([pair])
    let kept = workspace.syncLightroomFolders([], members: [:], keepingTrashIn: [root.path])
    #expect(!kept.needsScan && workspace.folders.map(\.id) == [root])
    let trash = try Catalog.scan(workspace.folders, store: f.store,
                                 lightroomRemoved: workspace.lightroomRemoved ?? [:])
    #expect(trash.allDiscarded == [pair] && trash.allPhotos.isEmpty)
    _ = try f.store.processTrash([pair], restoring: true, storage: trash.storage)
    workspace.active = root
    #expect(workspace.syncLightroomFolders([], members: [:]).needsScan)
    #expect(workspace.folders.isEmpty && workspace.active == nil)
    #expect(f.photo.files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })

    var local = Workspace()
    local.add([root], recursive: false)
    #expect(local.syncLightroomFolders(folders, members: members, skipped: [jpg.path]).changed)
    #expect(local.lightroomRemoved?[root.path]?.contains(jpg.lastPathComponent) == true)
    #expect(local.lightroomAdditions(for: initial.allPhotos, storage: initial.storage).isEmpty)
    local.clearLightroomRemoved(under: root)
    #expect(local.lightroomRemoved == nil)
    #expect(local.lightroomAdditions(for: initial.allPhotos, storage: initial.storage) == [PhotoPath.canonical(jpg)])
    local.add([root], recursive: true)
    #expect(local.syncLightroomFolders(folders, members: members).added.isEmpty)
}

@Test func lightroomBidirectionalAdditionsUseAddWithoutMoving() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    let root = f.root.standardizedFileURL
    let raw = try #require(f.photo.raw)
    let jpg = f.photo.preview
    _ = try await f.tick()
    try f.reply(inventory: [
        "F\t" + LightroomBridge.escape(root.path),
        "P\t" + LightroomBridge.escape(raw.lastPathComponent),
    ])
    let request = try await f.bridge.poll(photos: [f.photo], revision: 1, selected: f.photo,
                                          priority: [f.photo], additions: [jpg.path])
    #expect(request.status == "已连接 Lightroom Classic")
    let payload = try String(contentsOf: f.request, encoding: .utf8)
    #expect(payload.contains("A\t" + LightroomBridge.escape(jpg.path) + "\n"))
    try f.reply(inventory: [
        "F\t" + LightroomBridge.escape(root.path),
        "P\t" + LightroomBridge.escape(raw.lastPathComponent),
        "P\t" + LightroomBridge.escape(jpg.lastPathComponent),
    ], addResults: [(jpg.path, "ok")])
    let added = try await f.tick()
    #expect(added.addResults.count == 1 && added.addResults[0].path == jpg.path && !added.addResults[0].skipped)
    #expect(added.members?[root.path] == Set([raw.lastPathComponent, jpg.lastPathComponent]))
    try f.reply()
    _ = try await f.bridge.poll(photos: [f.photo], revision: 1, selected: f.photo,
                                priority: [f.photo], additions: [raw.path])
    let pending = try String(contentsOf: f.request, encoding: .utf8)
    #expect(pending.contains("A\t" + LightroomBridge.escape(raw.path) + "\n"))
    try f.reply(addResults: [(raw.path, "skip")])
    let skipped = try await f.tick()
    #expect(skipped.addResults.count == 1 && skipped.addResults[0].skipped)
    #expect(skipped.status.contains("未加入"))
}

@Test func lightroomIncompleteInventoryCannotRemoveFolders() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    _ = try await f.tick()
    let token = try #require(String(contentsOf: f.request, encoding: .utf8).split(separator: "\n").first)
    for rows in ["F\t/test\n", "F\t/test\nP\t../file\n", "P\tx\nF\t/test\n"] {
        try Data("\(token)\tok\t\tmanifest\t2\tadd\n\(rows)".utf8).write(to: f.response)
        await #expect(throws: (any Error).self) { try await f.tick() }
    }
    try Data("\(token)\tok\t\tmanifest\t0\tadd\n".utf8).write(to: f.response)
    #expect(try await f.tick().members == [:])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SWIFTCULL_LUA"] != nil))
func lightroomLuaBridgeRoundTrip() async throws {
    let f = try SyncFixture()
    defer { try? FileManager.default.removeItem(at: f.root) }
    func runPlugin() throws {
        let task = Process()
        task.executableURL = URL(filePath: try #require(ProcessInfo.processInfo.environment["SWIFTCULL_LUA"]))
        task.arguments = ["Tests/Lightroom/PluginTests.lua", f.request.path, f.response.path]
        try task.run()
        task.waitUntilExit()
        try #require(task.terminationStatus == 0)
    }
    try f.store.write(["rating": "5", "pick": "1", "gps": "23.1,118.2", "altitude": "42"], to: f.photo)
    _ = try await f.tick()
    try runPlugin()
    let inventory = try await f.tick()
    #expect(inventory.members?["/test"] == ["源.NEF"])
    try runPlugin()
    let changes = try await f.tick().changes
    #expect(changes.count == 1)
    let edit = try f.store.read(f.photo)
    #expect(edit.pending.isEmpty)
    #expect(edit.values == ["rating": "5", "pick": "1", "label": "Blue", "gps": "23.1,118.2",
                            "altitude": "42", "location": "福州\t100%\nA"])
}
