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

    func reply(_ rows: String = "", folders: [String]? = nil) throws {
        let token = try #require(String(contentsOf: request, encoding: .utf8).split(separator: "\n").first?.split(separator: "\t").first)
        var header = token + "\tok\t"
        if let folders {
            let value = folders.joined(separator: "\n")
                .replacingOccurrences(of: "%", with: "%25")
                .replacingOccurrences(of: "\n", with: "%0A")
            header += "\t" + value
        }
        try Data((header + "\n" + rows).utf8).write(to: response, options: .atomic)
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

    var recursive = Workspace()
    recursive.add([root], recursive: true)
    let covered = recursive.syncLightroomFolders([first, second])
    #expect(covered.added.isEmpty && covered.changed)
    #expect(recursive.folders.count == 1 && recursive.folders[0].recursive)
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
    _ = try await f.tick()
    try runPlugin()
    let changes = try await f.tick().changes
    #expect(changes.count == 1)
    let edit = try f.store.read(f.photo)
    #expect(edit.pending.isEmpty)
    #expect(edit.values == ["rating": "5", "pick": "1", "label": "Blue", "gps": "23.1,118.2",
                            "altitude": "42", "location": "福州\t100%\nA"])
}
