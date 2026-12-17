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
    var excluded: Set<URL>?

    mutating func exclude(_ url: URL) {
        if excluded == nil { excluded = [] }
        excluded?.insert(url)
        folders.removeAll { $0.url.pathComponents.starts(with: url.pathComponents) }
        if active?.pathComponents.starts(with: url.pathComponents) == true { active = nil }
        if folders.isEmpty { positions = [:] }
    }
    var transforms: [String: PhotoTransform]?
    var addresses: [String: PhotoAddress]?
    /// Acknowledged choices for sidecar vs embedded rating/label/flag conflicts, keyed by photo path.
    var metadataResolutions: [String: MetadataResolution]?
    /// Last known GPS coordinate per photo path, kept in Library.json so the footprint map opens instantly.
    var coordinates: [String: PhotoCoordinate]?
    /// Reverse geocoding cache keyed by the ~100 m coordinate grid.
    var geocodeCache: [String: String]?
    private var positions: [String: Position] = [:]
    private var scope: String { active?.path ?? "*" }

    var position: Position {
        get { positions[scope] ?? Position() }
        set { positions[scope] = newValue }
    }

    var sources: [Folder] {
        guard let active else { return folders }
        if let exact = folders.first(where: { $0.id == active }) { return [exact] }
        return folders.filter { $0.recursive && active.pathComponents.starts(with: $0.id.pathComponents) }
    }

    mutating func add(_ urls: [URL], recursive: Bool) {
        for url in urls {
            let directory = URL(filePath: url.path, directoryHint: .isDirectory)
            excluded?.remove(directory)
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
        if active == folder.url || sources.isEmpty { active = nil }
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
