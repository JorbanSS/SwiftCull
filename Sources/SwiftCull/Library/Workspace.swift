import Foundation

/// Small, durable browsing state. The filesystem remains authoritative for photos and ratings.
struct Workspace: Codable, Sendable {
    struct Folder: Codable, Identifiable, Equatable, Sendable {
        let url: URL
        var recursive: Bool
        var id: URL { url }
    }

    struct Position: Codable, Sendable {
        var photo: URL?
        var index = 0
        var inBin = false
        var discarded: URL?
        var binIndex = 0
    }

    var folders: [Folder] = []
    var active: URL?
    var addresses: [String: PhotoAddress]?
    private var positions: [String: Position] = [:]
    private var scope: String { active?.path ?? "*" }

    var position: Position {
        get { positions[scope] ?? Position() }
        set { positions[scope] = newValue }
    }

    var sources: [Folder] {
        folders.filter { active == nil || active == $0.url }
    }

    mutating func add(_ urls: [URL], recursive: Bool) {
        for url in urls {
            let directory = URL(filePath: url.path, directoryHint: .isDirectory)
            if let i = folders.firstIndex(where: { $0.url == directory }) {
                folders[i].recursive = recursive
            } else {
                folders.append(Folder(url: directory, recursive: recursive))
            }
        }
        active = nil
        position.inBin = false
    }

    mutating func remove(_ folder: Folder) {
        folders.removeAll { $0.id == folder.id }
        positions[folder.url.path] = nil
        if active == folder.url { active = nil }
        if folders.isEmpty { positions = [:] }
    }

    static let appDirectory = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "SwiftCull"
    static let file = URL.applicationSupportDirectory.appending(path: appDirectory).appending(path: "Library.json")

    static func read(from url: URL) throws -> Workspace {
        guard FileManager.default.fileExists(atPath: url.path) else { return Workspace() }
        return try JSONDecoder().decode(Workspace.self, from: Data(contentsOf: url))
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
