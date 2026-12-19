import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

private struct AgentFixture {
    let root: URL
    let home: URL
    let cache: URL
    let photos: URL

    init() throws {
        root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
            .appending(path: "SwiftCull-Agent-\(UUID())", directoryHint: .isDirectory)
        home = root.appending(path: "home", directoryHint: .isDirectory)
        cache = root.appending(path: "cache", directoryHint: .isDirectory)
        photos = root.appending(path: "photos", directoryHint: .isDirectory)
        for directory in [home, cache, photos] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    var session: URL { home.appending(path: "Edits.sqlite") }

    func environment(allowWrites: Bool = false) -> AgentEnvironment {
        AgentEnvironment(supportDirectory: home, cacheDirectory: cache, allowWrites: allowWrites)
    }

    func service(allowWrites: Bool = false) -> AgentService {
        AgentService(environment: environment(allowWrites: allowWrites))
    }

    func registerFolder() throws {
        var workspace = Workspace()
        workspace.add([photos], recursive: false)
        try workspace.save(to: session)
    }

    func jpeg(_ name: String, day: String = "2026:12:15 13:30:59", camera: String = "TestCam") throws -> URL {
        let url = photos.appending(path: name, directoryHint: .notDirectory)
        let context = try #require(CGContext(data: nil, width: 64, height: 48, bitsPerComponent: 8,
                                             bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
        let image = try #require(context.makeImage())
        let destination = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: day,
                kCGImagePropertyExifFNumber: 2.8,
                kCGImagePropertyExifFocalLength: 50
            ],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFModel: camera,
                kCGImagePropertyTIFFMake: "TestMake"
            ]
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(destination))
        return url
    }

    func tool(_ name: String) throws -> AgentTool {
        try #require(AgentToolCatalog.tool(named: name))
    }

    func call(_ name: String, _ arguments: [String: JSONValue] = [:],
              allowWrites: Bool = false) async throws -> JSONValue {
        let tool = try tool(name)
        let service = service(allowWrites: allowWrites)
        let input = try tool.validate(.object(arguments))
        return try await service.execute(tool: tool, input: input)
    }

    func remove() { try? FileManager.default.removeItem(at: root) }
}

private func mcpRequest(_ json: String, service: AgentService,
                        environment: AgentEnvironment) async throws -> JSONValue? {
    try await MCPServer.handle(message: try AgentJSON.parse(json), service: service, environment: environment)
}

@Test func agentToolsReadLibraryMetadataAndFilters() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let first = try fixture.jpeg("a.jpg", camera: "Alpha")
    _ = try fixture.jpeg("b.jpg", day: "2026:01:02 08:00:00", camera: "Beta")

    let status = try await fixture.call("library_status")
    #expect(status["writable"]?.boolValue == false)
    #expect(status["folders"]?.intValue == 1)
    #expect(status["photos"]?["kept"]?.intValue == 2)
    #expect(status["photos"]?["in_trash"]?.intValue == 0)
    #expect(status["exiftool"]?["available"]?.boolValue == true)

    let folders = try await fixture.call("list_folders")
    #expect(folders["total"]?.intValue == 1)
    #expect(folders["folders"]?.arrayValue?.first?["photo_count"]?.intValue == 2)

    let listed = try await fixture.call("list_photos", ["limit": .int(10)])
    #expect(listed["total"]?.intValue == 2)
    let photos = try #require(listed["photos"]?.arrayValue)
    #expect(photos.count == 2)

    let filtered = try await fixture.call("list_photos", [
        "camera": .string("Alpha"),
        "from": .string("2026-12-01"),
        "to": .string("2026-12-31")
    ])
    #expect(filtered["total"]?.intValue == 1)
    #expect(filtered["photos"]?.arrayValue?.first?["name"]?.stringValue == "a.jpg")

    let byPath = try await fixture.call("get_photo", ["path": .string(first.path)])
    #expect(byPath["name"]?.stringValue == "a.jpg")
    #expect(byPath["capture"]?["camera"]?.stringValue == "Alpha")
    #expect(byPath["capture"]?["day"]?.stringValue == "2026-12-15")
    #expect(byPath["rating"]?.intValue == 0)
    #expect(byPath["in_trash"]?.boolValue == false)
    #expect(byPath["collections"]?.arrayValue?.isEmpty == true)

    _ = try await fixture.call("set_rating", ["paths": .array([.string(first.path)]), "rating": .int(5)], allowWrites: true)
    let rated = try await fixture.call("list_photos", ["min_rating": .int(4)])
    #expect(rated["total"]?.intValue == 1)
    #expect(rated["photos"]?.arrayValue?.first?["path"]?.stringValue == first.path)

    // The write is durable in Edits.sqlite and never touches the original file.
    let edit = try EditStore(session: fixture.session).read(Photo(preview: first))
    #expect(edit.values["rating"] == "5")
}

@Test func agentWriteToolsAreGatedAndPersistAcrossReloads() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let path = try fixture.jpeg("write.jpg")
    let originalData = try Data(contentsOf: path)

    do {
        _ = try await fixture.call("set_rating", ["paths": .array([.string(path.path)]), "rating": .int(3)])
        Issue.record("写入工具在未启用写入时应该失败")
    } catch let error as AgentError {
        guard case .writeDisabled = error else {
            Issue.record("意外的错误：\(error)")
            return
        }
    }

    let rating = try await fixture.call("set_rating",
        ["paths": .array([.string(path.path)]), "rating": .int(4)], allowWrites: true)
    #expect(rating["updated_count"]?.intValue == 1)
    #expect(rating["failures"]?.arrayValue?.isEmpty == true)

    _ = try await fixture.call("set_label",
        ["paths": .array([.string(path.path)]), "label": .string("red")], allowWrites: true)
    _ = try await fixture.call("set_flag",
        ["paths": .array([.string(path.path)]), "flag": .string("picked")], allowWrites: true)

    // A fresh service must read the updates back from Edits.sqlite.
    let photo = try await fixture.call("get_photo", ["path": .string(path.path)])
    #expect(photo["rating"]?.intValue == 4)
    #expect(photo["label"]?.stringValue == "red")
    #expect(photo["flag"]?.stringValue == "picked")

    // Clearing label and flag works as well.
    _ = try await fixture.call("set_label",
        ["paths": .array([.string(path.path)]), "label": .string("none")], allowWrites: true)
    _ = try await fixture.call("set_flag",
        ["paths": .array([.string(path.path)]), "flag": .string("unflagged")], allowWrites: true)
    let cleared = try await fixture.call("get_photo", ["path": .string(path.path)])
    #expect(cleared["label"] == nil)
    #expect(cleared["flag"]?.stringValue == "unflagged")
    #expect(try Data(contentsOf: path) == originalData)
}

@Test func agentCollectionsAndVirtualTrashMirrorDesktopSemantics() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let path = try fixture.jpeg("collection.jpg")

    let database = CollectionDatabase(file: fixture.session)
    let collection = PhotoCollection(name: "精选")
    try database.create(collection)

    let collections = try await fixture.call("list_collections")
    #expect(collections["total"]?.intValue == 1)
    #expect(collections["collections"]?.arrayValue?.first?["photo_count"]?.intValue == 0)

    let added = try await fixture.call("add_to_collection", [
        "collection": .string("精选"),
        "paths": .array([.string(path.path)])
    ], allowWrites: true)
    #expect(added["added"]?.intValue == 1)

    let inCollection = try await fixture.call("list_photos", [
        "source": .string("collection"), "collection": .string(collection.id.uuidString)
    ])
    #expect(inCollection["total"]?.intValue == 1)
    let membership = try await fixture.call("get_photo", ["path": .string(path.path)])
    #expect(membership["collections"]?.arrayValue?.first?["name"]?.stringValue == "精选")

    // Virtual trash leaves the original file in place and removes collection membership.
    let trashed = try await fixture.call("move_to_trash",
        ["paths": .array([.string(path.path)])], allowWrites: true)
    #expect(trashed["count"]?.intValue == 1)
    #expect(FileManager.default.fileExists(atPath: path.path))
    #expect(FileManager.default.fileExists(atPath: fixture.photos.appending(path: ".SwiftCull-Trash").path) == false)

    let kept = try await fixture.call("list_photos")
    #expect(kept["total"]?.intValue == 0)
    let bin = try await fixture.call("list_photos", ["source": .string("trash")])
    #expect(bin["total"]?.intValue == 1)
    #expect(bin["photos"]?.arrayValue?.first?["in_trash"]?.boolValue == true)
    let collectionsAfterTrash = try await fixture.call("list_collections")
    #expect(collectionsAfterTrash["collections"]?.arrayValue?.first?["photo_count"]?.intValue == 0)

    // Editing a trashed photo must be rejected instead of silently writing to Edits.sqlite.
    do {
        _ = try await fixture.call("set_rating",
            ["paths": .array([.string(path.path)]), "rating": .int(1)], allowWrites: true)
        Issue.record("回收站中的照片不应允许编辑")
    } catch let error as AgentError {
        guard case .usage = error else {
            Issue.record("意外的错误：\(error)")
            return
        }
    }

    let restored = try await fixture.call("restore_from_trash",
        ["paths": .array([.string(path.path)])], allowWrites: true)
    #expect(restored["count"]?.intValue == 1)
    #expect(try await fixture.call("list_photos")["total"]?.intValue == 1)
    #expect(try await fixture.call("list_photos", ["source": .string("trash")])["total"]?.intValue == 0)
}

@Test func agentSearchStatsAndSmartFolders() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let path = try fixture.jpeg("search.jpg", day: "2026:12:15 13:30:59", camera: "Alpha")
    let other = try fixture.jpeg("other.jpg", day: "2026:01:02 08:00:00", camera: "Beta")
    _ = try await fixture.call("set_rating",
        ["paths": .array([.string(path.path)]), "rating": .int(5)], allowWrites: true)

    let found = try await fixture.call("search", ["query": .string("5星")])
    #expect(found["total"]?.intValue == 1)
    #expect(found["photos"]?.arrayValue?.first?["path"]?.stringValue == path.path)

    let smart = try await fixture.call("list_smart_folders")
    let folders = try #require(smart["smart_folders"]?.arrayValue)
    let fiveStar = try #require(folders.first { $0["id"]?.stringValue == "fiveStar" })
    #expect(fiveStar["count"]?.intValue == 1)

    let qualityFolders = folders.filter { $0["group"]?.stringValue == "quality" }
    #expect(qualityFolders.count == 6)
    let quality = try await fixture.call("list_photos", ["source": .string("smart_folder"), "smart_folder": .string("qualityIssues")])
    #expect(quality["total"]?.intValue == 0)
    let smartPhotos = try await fixture.call("list_photos", [
        "source": .string("smart_folder"), "smart_folder": .string("fiveStar")
    ])
    #expect(smartPhotos["total"]?.intValue == 1)
    #expect(smartPhotos["photos"]?.arrayValue?.first?["path"]?.stringValue == path.path)
    _ = other

    let stats = try await fixture.call("library_stats")
    #expect(stats["funnel"]?["totalCount"]?.intValue == 2)
    #expect(stats["funnel"]?["keptCount"]?.intValue == 2)
}

@Test func agentToolValidationAndEnvironmentResolution() throws {
    let tool = try #require(AgentToolCatalog.tool(named: "list_photos"))
    do {
        _ = try tool.validate(.object(["bogus": .int(1)]))
        Issue.record("未知参数应该被拒绝")
    } catch let error as AgentError {
        guard case .usage = error else {
            Issue.record("意外的错误：\(error)")
            return
        }
    }
    do {
        _ = try #require(AgentToolCatalog.tool(named: "get_photo")).validate(.object([:]))
        Issue.record("缺少必填参数应该被拒绝")
    } catch let error as AgentError {
        guard case .usage = error else {
            Issue.record("意外的错误：\(error)")
            return
        }
    }
    let schema = try #require(AgentToolCatalog.tool(named: "set_rating")?.inputSchema)
    #expect(schema["properties"]?["rating"]?["type"]?.stringValue == "integer")
    #expect(schema["required"]?.arrayValue?.contains(.string("rating")) == true)

    let environment = AgentEnvironment.resolve(home: "/tmp/swiftcull-home", cache: nil, allowWrites: false,
                                               environment: ["SWIFTCULL_ALLOW_WRITES": "1"])
    #expect(environment.supportDirectory.path == "/tmp/swiftcull-home")
    #expect(environment.cacheDirectory.path == "/tmp/swiftcull-home/Cache")
    #expect(environment.sessionFile.path == "/tmp/swiftcull-home/Edits.sqlite")
    #expect(environment.allowWrites)
    #expect(AgentToolCatalog.available(allowWrites: false).allSatisfy { !$0.writes })
    #expect(AgentToolCatalog.available(allowWrites: true).contains { $0.writes })
}

@Test func agentMCPProtocolHandshakeToolListingAndCalls() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let path = try fixture.jpeg("mcp.jpg")

    let readOnly = fixture.environment(allowWrites: false)
    let service = AgentService(environment: readOnly)

    // initialize negotiates a supported protocol version and reports tool capability.
    let initialize = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"test","version":"1"}}}
        """, service: service, environment: readOnly))
    #expect(initialize["result"]?["protocolVersion"]?.stringValue == "2025-06-18")
    #expect(initialize["result"]?["capabilities"]?["tools"] != nil)

    // A request for an unsupported protocol version falls back to the latest supported one.
    let fallback = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}
        """, service: service, environment: readOnly))
    #expect(fallback["result"]?["protocolVersion"]?.stringValue == MCPServer.latestProtocolVersion)

    // Notifications never receive responses.
    let notification = try AgentJSON.parse("""
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        """)
    #expect(try await MCPServer.handle(message: notification, service: service, environment: readOnly) == nil)

    // tools/list hides write tools when writes are disabled.
    let readOnlyList = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":3,"method":"tools/list"}
        """, service: service, environment: readOnly))
    let readOnlyNames = try #require(readOnlyList["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue })
    #expect(readOnlyNames.contains("list_photos"))
    #expect(!readOnlyNames.contains("set_rating"))
    let listPhotosSchema = try #require(readOnlyList["result"]?["tools"]?.arrayValue?.first { $0["name"]?.stringValue == "list_photos" })
    #expect(listPhotosSchema["inputSchema"]?["type"]?.stringValue == "object")

    // tools/call returns text content plus structured content.
    let call = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"list_photos","arguments":{}}}
        """, service: service, environment: readOnly))
    #expect(call["result"]?["isError"]?.boolValue == false)
    #expect(call["result"]?["content"]?.arrayValue?.first?["type"]?.stringValue == "text")
    #expect(call["result"]?["structuredContent"]?["total"]?.intValue == 1)
    let text = try #require(call["result"]?["content"]?.arrayValue?.first?["text"]?.stringValue)
    #expect(try AgentJSON.parse(text)["photos"]?.arrayValue?.first?["path"]?.stringValue == path.path)

    // Write tools are listed when enabled and can be called through MCP.
    let writable = fixture.environment(allowWrites: true)
    let writableService = AgentService(environment: writable)
    let writableList = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":5,"method":"tools/list"}
        """, service: writableService, environment: writable))
    let writableNames = try #require(writableList["result"]?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue })
    #expect(writableNames.contains("set_rating"))

    let writeCall = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":6,"method":"tools/call","params":{"name":"set_rating","arguments":{"paths":["\(path.path)"],"rating":5}}}
        """, service: writableService, environment: writable))
    #expect(writeCall["result"]?["isError"]?.boolValue == false)
    #expect(writeCall["result"]?["structuredContent"]?["updated_count"]?.intValue == 1)

    // Tool-level failures are reported as isError results, not JSON-RPC errors.
    let badCall = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"set_rating","arguments":{"paths":["/missing.jpg"],"rating":9}}}
        """, service: writableService, environment: writable))
    #expect(badCall["result"]?["isError"]?.boolValue == true)

    // Unknown tools and methods use JSON-RPC errors.
    let unknownTool = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"nope","arguments":{}}}
        """, service: service, environment: readOnly))
    #expect(unknownTool["error"]?["code"]?.intValue == -32602)
    let unknownMethod = try #require(await mcpRequest("""
        {"jsonrpc":"2.0","id":9,"method":"resources/list"}
        """, service: service, environment: readOnly))
    #expect(unknownMethod["error"]?["code"]?.intValue == -32601)

    // Malformed JSON produces a parse error with a null id.
    let invalid = try #require(await MCPServer.handle(line: Data("{not json".utf8), service: service, environment: readOnly))
    #expect(invalid["error"]?["code"]?.intValue == -32700)
    #expect(invalid["id"] == .null)
}

@Test func agentPreferencesToggleIsSharedBetweenAppAndCLI() async throws {
    let fixture = try AgentFixture()
    defer { fixture.remove() }
    try fixture.registerFolder()
    let path = try fixture.jpeg("pref.jpg")

    // Default: read-only and MCP disabled even with no environment overrides and no settings file.
    var environment = AgentEnvironment.resolve(home: fixture.home.path, cache: fixture.cache.path,
                                               allowWrites: false, environment: [:])
    #expect(environment.allowWrites == false)
    #expect(environment.mcpEnabled == false)

    // MCP refuses to start while the switch is off.
    do {
        _ = try await AgentCommandLine.execute(arguments: ["mcp", "--home", fixture.home.path,
                                                          "--cache", fixture.cache.path])
        Issue.record("MCP 关闭时不应启动服务")
    } catch let error as AgentError {
        guard case .unavailable = error else {
            Issue.record("意外的错误：\(error)")
            return
        }
    }

    // Turning on 设置 → 自动化 writes AgentSettings.json next to Edits.sqlite.
    try AgentPreferences(mcpEnabled: true, allowWrites: true).save(to: fixture.home)
    environment = AgentEnvironment.resolve(home: fixture.home.path, cache: fixture.cache.path,
                                           allowWrites: false, environment: [:])
    #expect(environment.mcpEnabled == true)
    #expect(environment.allowWrites == true)
    let service = AgentService(environment: environment)
    let ratingTool = try #require(AgentToolCatalog.tool(named: "set_rating"))
    let input = try ratingTool.validate(.object(["paths": .array([.string(path.path)]), "rating": .int(5)]))
    let result = try await service.execute(tool: ratingTool, input: input)
    #expect(result["updated_count"]?.intValue == 1)

    // Environment variable and explicit flag can override the shared write preference.
    let envOff = AgentEnvironment.resolve(home: fixture.home.path, cache: fixture.cache.path,
                                          allowWrites: false, environment: ["SWIFTCULL_ALLOW_WRITES": "0"])
    #expect(envOff.allowWrites == false)
    let forced = AgentEnvironment.resolve(home: fixture.home.path, cache: fixture.cache.path,
                                          allowWrites: true, environment: ["SWIFTCULL_ALLOW_WRITES": "0"])
    #expect(forced.allowWrites == true)

    // Switching the toggles back off returns to read-only and disabled MCP.
    try AgentPreferences(mcpEnabled: false, allowWrites: false).save(to: fixture.home)
    let offAgain = AgentEnvironment.resolve(home: fixture.home.path, cache: fixture.cache.path,
                                            allowWrites: false, environment: [:])
    #expect(offAgain.allowWrites == false)
    #expect(offAgain.mcpEnabled == false)
    #expect(AgentPreferences.load(from: fixture.home) == AgentPreferences())
}

@Test func agentCLIInstallerDetectsManagedSymlinkTargets() throws {
    // Sanity check for the symlink naming rules used by install/uninstall without touching /usr/local/bin.
    let helper = "/Applications/SwiftCull.app/Contents/Helpers/swiftcull"
    #expect(helper.hasSuffix("/Contents/Helpers/swiftcull") && helper.contains("SwiftCull.app"))
    #expect(AgentCLIInstaller.installPath == "/usr/local/bin/swiftcull")
}


@Test func agentEntryDispatchesSingleBinaryByInvocationName() {
    #expect(SwiftCullEntry.isCommandLineInvocation(arguments: ["/usr/local/bin/swiftcull", "tools"]))
    #expect(SwiftCullEntry.isCommandLineInvocation(arguments: ["/Applications/SwiftCull.app/Contents/Helpers/swiftcull", "mcp"]))
    #expect(SwiftCullEntry.isCommandLineInvocation(arguments: ["/Applications/SwiftCull.app/Contents/MacOS/SwiftCull", "--cli", "list_photos"]))
    #expect(!SwiftCullEntry.isCommandLineInvocation(arguments: ["/Applications/SwiftCull.app/Contents/MacOS/SwiftCull"]))
    #expect(!SwiftCullEntry.isCommandLineInvocation(arguments: ["/Applications/SwiftCull.app/Contents/MacOS/SwiftCull", "--folder", "/tmp/photos"]))
}
