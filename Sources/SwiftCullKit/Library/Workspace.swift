import Foundation
import SQLite3

/// Small, durable browsing state. Edits.sqlite holds durable metadata overrides.
/// Persisted in `Edits.sqlite` alongside edits and collections.
struct Workspace: Codable, Equatable, Sendable {
    struct Folder: Codable, Identifiable, Equatable, Sendable {
        let url: URL
        var recursive: Bool
        /// nil for local imports (including older imports with unknown provenance).
        var lightroomFiles: Set<String>?
        var id: URL { url }
    }

    struct Position: Codable, Equatable, Sendable {
        var photo: URL?
        var index = 0
        var inBin = false
        var discarded: URL?
        var binIndex = 0
    }

    var folders: [Folder] = []
    var active: URL?
    var excluded: Set<URL>?
    /// Folder paths last reported by Lightroom. Used to add newly created folders without re-adding manual removals.
    var lightroomFolders: [String]?
    /// Last Lightroom membership per actual directory, including directories imported manually.
    var lightroomKnown: [String: Set<String>]?
    /// Files removed in Lightroom or rejected by its importer. These are not pushed again automatically.
    var lightroomRemoved: [String: Set<String>]?
    var ignoredLightroomFolders: Set<String>?

    mutating func exclude(_ url: URL) {
        if excluded == nil { excluded = [] }
        excluded?.insert(url)
        folders.removeAll { $0.url.pathComponents.starts(with: url.pathComponents) }
        if active?.pathComponents.starts(with: url.pathComponents) == true { active = nil }
        if folders.isEmpty { positions = [:] }
    }
    var transforms: [String: PhotoTransform]?
    var addresses: [String: PhotoAddress]?
    /// Last known GPS coordinate per photo path, kept in the workspace so the footprint map opens instantly.
    var coordinates: [String: PhotoCoordinate]?
    /// Reverse geocoding cache keyed by the ~100 m coordinate grid.
    var geocodeCache: [String: String]?
    private var positions: [String: Position] = [:]
    private var scope: String { active?.path ?? "*" }
    var positionScope: String { scope }

    var position: Position {
        get { positions[scope] ?? Position() }
        set { positions[scope] = newValue }
    }

    var allPositions: [String: Position] {
        get { positions }
        set { positions = newValue }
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
            ignoredLightroomFolders?.remove(directory.path)
            if let i = folders.firstIndex(where: { $0.url == directory }) {
                folders[i].recursive = recursive
                folders[i].lightroomFiles = nil
            } else {
                folders.append(Folder(url: directory, recursive: recursive))
            }
        }
        active = nil
        position.inBin = false
    }

    mutating func syncLightroomFolders(_ urls: [URL], members: [String: Set<String>]? = nil,
                                      keepingTrashIn protected: Set<String> = [], skipped: [String] = [])
        -> (added: [URL], changed: Bool, needsScan: Bool) {
        let normalized = Set(urls.map { URL(fileURLWithPath: PhotoPath.canonical($0), isDirectory: true) })
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        let paths = normalized.map(\.path)
        let previous = Set((lightroomFolders ?? []).map(PhotoPath.canonical))
        let before = folders
        let oldKnown = lightroomKnown
        let oldRemoved = lightroomRemoved
        let followedBefore = Set(folders.filter { $0.lightroomFiles != nil }.map { PhotoPath.canonical($0.url) })
        let protected = Set(protected.map(PhotoPath.canonical))
        let incoming = members.map { source in
            Dictionary(uniqueKeysWithValues: source.map { (PhotoPath.canonical($0.key), $0.value) })
        }
        if let incoming {
            if lightroomKnown == nil { lightroomKnown = [:] }
            if lightroomRemoved == nil { lightroomRemoved = [:] }
            let missingDirectories = (lightroomKnown ?? [:]).keys.filter { incoming[$0] == nil }
            for directory in Array(missingDirectories) {
                let previous = lightroomKnown?[directory] ?? []
                if !previous.isEmpty, !protected.contains(where: { $0 == directory || $0.hasPrefix(directory + "/") }) {
                    lightroomRemoved?[directory, default: []].formUnion(previous)
                }
                lightroomKnown?[directory] = []
            }
            for (directory, current) in incoming {
                let previous = lightroomKnown?[directory] ?? []
                let dropped = previous.subtracting(current)
                if !dropped.isEmpty, !protected.contains(where: { $0 == directory || $0.hasPrefix(directory + "/") }) {
                    lightroomRemoved?[directory, default: []].formUnion(dropped)
                }
                if var removed = lightroomRemoved?[directory], !removed.isDisjoint(with: current) {
                    removed.subtract(current)
                    lightroomRemoved?[directory] = removed.isEmpty ? nil : removed
                }
                lightroomKnown?[directory] = current
            }
            folders.removeAll { folder in
                guard folder.lightroomFiles != nil, incoming[folder.url.path] == nil else { return false }
                let path = PhotoPath.canonical(folder.url)
                return !protected.contains { $0 == path || $0.hasPrefix(path + "/") }
            }
            for i in folders.indices where folders[i].lightroomFiles != nil {
                folders[i].lightroomFiles = incoming[folders[i].url.path] ?? []
            }
        }
        if !skipped.isEmpty, lightroomRemoved == nil { lightroomRemoved = [:] }
        for path in skipped {
            let url = URL(filePath: PhotoPath.canonical(path))
            let directory = PhotoPath.canonical(url.deletingLastPathComponent())
            lightroomRemoved?[directory, default: []].insert(url.lastPathComponent)
        }
        let existing = Set(folders.map(\.id))
        let recursive = folders.filter(\.recursive)
        var added: [URL] = []
        for url in normalized where !previous.contains(url.path) && !existing.contains(url) {
            if ignoredLightroomFolders?.contains(where: { PhotoPath.canonical($0) == url.path }) == true { continue }
            if excluded?.contains(where: { url.pathComponents.starts(with: $0.pathComponents) }) == true { continue }
            if recursive.contains(where: { url.pathComponents.starts(with: $0.id.pathComponents) }) { continue }
            folders.append(Folder(url: url, recursive: false, lightroomFiles: incoming?[url.path]))
            if let current = incoming?[url.path] { lightroomKnown?[url.path] = current }
            added.append(url)
        }
        let followedAfter = Set(folders.filter { $0.lightroomFiles != nil }.map { PhotoPath.canonical($0.url) })
        let followed = followedBefore.union(followedAfter)
        let changedRemoved = Set((oldRemoved ?? [:]).keys).union((lightroomRemoved ?? [:]).keys).contains { directory in
            let affects = followed.contains { directory == $0 || directory.hasPrefix($0 + "/") }
            return affects && oldRemoved?[directory] != lightroomRemoved?[directory]
        }
        let layoutChanged = folders.map { [$0.url.absoluteString, $0.recursive ? "1" : "0"] }
            != before.map { [$0.url.absoluteString, $0.recursive ? "1" : "0"] }
        let needsScan = layoutChanged || changedRemoved
        if needsScan, active != nil, sources.isEmpty { active = nil }
        let changed = lightroomFolders != paths || folders != before || oldKnown != lightroomKnown || oldRemoved != lightroomRemoved
        if changed { lightroomFolders = paths }
        return (added, changed, needsScan)
    }

    mutating func markLightroomSkipped(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        if lightroomRemoved == nil { lightroomRemoved = [:] }
        for path in paths {
            let url = URL(filePath: PhotoPath.canonical(path))
            let directory = PhotoPath.canonical(url.deletingLastPathComponent())
            lightroomRemoved?[directory, default: []].insert(url.lastPathComponent)
        }
    }

    mutating func clearLightroomRemoved(under root: URL) {
        guard let removed = lightroomRemoved else { return }
        let base = PhotoPath.canonical(root)
        let prefix = base + "/"
        for key in removed.keys where key == base || key.hasPrefix(prefix) {
            lightroomRemoved?[key] = nil
        }
        if lightroomRemoved?.isEmpty == true { lightroomRemoved = nil }
    }

    func lightroomAdditions(for photos: [Photo], storage: StorageIndex) -> [String] {
        let roots = folders.map(\.url)
        var result: [String] = []
        for photo in photos where roots.contains(where: { storage.includes(photo, root: $0) }) {
            for file in photo.files {
                let directory = PhotoPath.canonical(file.deletingLastPathComponent())
                let name = file.lastPathComponent
                if lightroomKnown?[directory]?.contains(name) == true { continue }
                if lightroomRemoved?[directory]?.contains(name) == true { continue }
                result.append(PhotoPath.canonical(file))
            }
        }
        return result
    }

    func hasLightroomRemoved(under root: URL) -> Bool {
        guard let removed = lightroomRemoved else { return false }
        let base = PhotoPath.canonical(root)
        let prefix = base + "/"
        return removed.keys.contains { key in
            (key == base || key.hasPrefix(prefix)) && removed[key]?.isEmpty == false
        }
    }

    mutating func remove(_ folder: Folder) {
        if folder.lightroomFiles != nil || lightroomFolders?.contains(folder.url.path) == true {
            if ignoredLightroomFolders == nil { ignoredLightroomFolders = [] }
            ignoredLightroomFolders?.insert(folder.url.path)
        }
        folders.removeAll { $0.id == folder.id }
        positions[folder.url.path] = nil
        if active == folder.url || sources.isEmpty { active = nil }
        if folders.isEmpty { positions = [:] }
    }

    /// Directory name shared by the app and the CLI/MCP executables. Only an app bundle
    /// may rename it; command-line binaries always resolve to the installed app's folder
    /// so both processes read and write the same library.
    static let appDirectory: String = {
        guard Bundle.main.bundleURL.pathExtension == "app",
              let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String,
              !name.isEmpty else { return "SwiftCull" }
        return name
    }()
    static let supportDirectory = URL.applicationSupportDirectory.appending(path: appDirectory, directoryHint: .isDirectory)
    /// One durable application database for edits, workspace state and collections.
    static let file = supportDirectory.appending(path: "Edits.sqlite", directoryHint: .notDirectory)

    static func read(from url: URL) throws -> Workspace {
        guard FileManager.default.fileExists(atPath: url.path), WorkspaceDatabase.isSQLite(url) else {
            return Workspace()
        }
        return try WorkspaceDatabase(file: url).loadExisting()
    }

    func save(to url: URL) throws {
        try WorkspaceDatabase(file: url).overwrite(self)
    }
}

/// SQLite-backed workspace store. Only changed sections/rows are written incrementally.
final class WorkspaceDatabase: @unchecked Sendable {
    let file: URL
    private let lock = NSLock()
    private var lastSaved: Workspace?
    private var connection: Connection?

    init(file: URL) {
        self.file = file
    }

    func load() throws -> Workspace {
        lock.lock()
        defer { lock.unlock() }
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else {
            closeConnection()
            lastSaved = nil
            return Workspace()
        }
        guard Self.isSQLite(file) else {
            closeConnection()
            throw FileIssue("图库数据库格式不受支持。")
        }
        let loaded = try readFromDatabase()
        lastSaved = loaded
        return loaded
    }

    func loadExisting() throws -> Workspace {
        lock.lock()
        defer { lock.unlock() }
        let loaded = try readFromDatabase()
        lastSaved = loaded
        return loaded
    }

    func overwrite(_ workspace: Workspace) throws {
        lock.lock()
        defer { lock.unlock() }
        try validateExistingFile()
        try writeFull(workspace)
        lastSaved = workspace
    }

    /// Navigation updates one scope's row without scanning the photo-sized tables.
    func savePosition(_ position: Workspace.Position, scope: String) throws {
        lock.lock()
        defer { lock.unlock() }
        try validateExistingFile()
        let db = try currentConnection()
        try db.execute("BEGIN IMMEDIATE")
        do {
            try db.run("INSERT OR REPLACE INTO folder_positions(scope, photo, position, in_bin, discarded, bin_index) VALUES(?, ?, ?, ?, ?, ?)",
                       [.text(scope), .text(position.photo?.absoluteString), .int(position.index),
                        .int(position.inBin ? 1 : 0), .text(position.discarded?.absoluteString), .int(position.binIndex)])
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
        if var saved = lastSaved, saved.allPositions[scope] != position {
            var positions = saved.allPositions
            positions[scope] = position
            saved.allPositions = positions
            lastSaved = saved
        }
    }

    func save(_ workspace: Workspace) throws {
        lock.lock()
        defer { lock.unlock() }
        if let lastSaved, lastSaved == workspace { return }
        try validateExistingFile()
        let fm = FileManager.default
        let previous: Workspace? = fm.fileExists(atPath: file.path) ? lastSaved : nil
        try writeDiff(from: previous, to: workspace)
        lastSaved = workspace
    }

    private func validateExistingFile() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else {
            closeConnection()
            return
        }
        guard Self.isSQLite(file) else {
            closeConnection()
            throw FileIssue("图库数据库格式不受支持。")
        }
    }

    static func isSQLite(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 16)) ?? Data()
        return header == Data("SQLite format 3\0".utf8)
    }

    private func currentConnection() throws -> Connection {
        if let connection { return connection }
        let opened = try Connection(file)
        connection = opened
        return opened
    }

    private func closeConnection() {
        connection = nil
    }

    /// Closes the cached connection; used before replacing the database during a backup restore.
    func close() {
        lock.lock()
        defer { lock.unlock() }
        closeConnection()
    }

    private func readFromDatabase() throws -> Workspace {
        let db = try currentConnection()
        var workspace = Workspace()
        var folders: [Workspace.Folder] = []
        let folderRows = try db.prepare("SELECT path, recursive FROM folders ORDER BY position")
        defer { sqlite3_finalize(folderRows) }
        while try db.row(folderRows) {
            guard let path = text(folderRows, 0) else { continue }
            guard let url = URL(string: path) else { continue }
            folders.append(Workspace.Folder(url: url,
                                            recursive: sqlite3_column_int(folderRows, 1) != 0))
        }
        if let json = try db.scalarText("SELECT value FROM app_state WHERE key = 'lightroomFiles'") {
            let members = try JSONDecoder().decode([String: Set<String>].self, from: Data(json.utf8))
            for i in folders.indices { folders[i].lightroomFiles = members[folders[i].url.path] }
        }
        if let json = try db.scalarText("SELECT value FROM app_state WHERE key = 'lightroomKnown'") {
            workspace.lightroomKnown = try JSONDecoder().decode([String: Set<String>].self, from: Data(json.utf8))
        }
        if let json = try db.scalarText("SELECT value FROM app_state WHERE key = 'lightroomRemoved'") {
            workspace.lightroomRemoved = try JSONDecoder().decode([String: Set<String>].self, from: Data(json.utf8))
        }
        if let json = try db.scalarText("SELECT value FROM app_state WHERE key = 'ignoredLightroomFolders'") {
            workspace.ignoredLightroomFolders = try JSONDecoder().decode(Set<String>.self, from: Data(json.utf8))
        }
        workspace.folders = folders

        if let active = try db.scalarText("SELECT value FROM app_state WHERE key = 'active'") {
            workspace.active = URL(string: active)
        }

        var excluded = Set<URL>()
        let excludedRows = try db.prepare("SELECT path FROM excluded_folders")
        defer { sqlite3_finalize(excludedRows) }
        while try db.row(excludedRows) {
            if let path = text(excludedRows, 0), let url = URL(string: path) { excluded.insert(url) }
        }
        workspace.excluded = excluded.isEmpty ? nil : excluded

        var lightroom: [String] = []
        let lightroomRows = try db.prepare("SELECT path FROM lightroom_folders ORDER BY position")
        defer { sqlite3_finalize(lightroomRows) }
        while try db.row(lightroomRows) {
            if let path = text(lightroomRows, 0) { lightroom.append(path) }
        }
        workspace.lightroomFolders = lightroom.isEmpty ? nil : lightroom

        var positions: [String: Workspace.Position] = [:]
        let positionRows = try db.prepare("SELECT scope, photo, position, in_bin, discarded, bin_index FROM folder_positions")
        defer { sqlite3_finalize(positionRows) }
        while try db.row(positionRows) {
            guard let scope = text(positionRows, 0) else { continue }
            let photo = text(positionRows, 1).flatMap { URL(string: $0) }
            let discarded = text(positionRows, 4).flatMap { URL(string: $0) }
            positions[scope] = Workspace.Position(photo: photo,
                                                  index: Int(sqlite3_column_int64(positionRows, 2)),
                                                  inBin: sqlite3_column_int(positionRows, 3) != 0,
                                                  discarded: discarded,
                                                  binIndex: Int(sqlite3_column_int64(positionRows, 5)))
        }
        workspace.allPositions = positions

        var transforms: [String: PhotoTransform] = [:]
        let transformRows = try db.prepare("SELECT path, payload FROM photo_transforms")
        defer { sqlite3_finalize(transformRows) }
        while try db.row(transformRows) {
            guard let path = text(transformRows, 0), let payload = text(transformRows, 1),
                  let value = try? JSONDecoder().decode(PhotoTransform.self, from: Data(payload.utf8)) else { continue }
            transforms[path] = value
        }
        workspace.transforms = transforms.isEmpty ? nil : transforms

        var addresses: [String: PhotoAddress] = [:]
        let addressRows = try db.prepare("SELECT path, name, formatted, latitude, longitude FROM photo_addresses")
        defer { sqlite3_finalize(addressRows) }
        while try db.row(addressRows) {
            guard let path = text(addressRows, 0),
                  let name = text(addressRows, 1),
                  let formatted = text(addressRows, 2) else { continue }
            let latitude: Double? = sqlite3_column_type(addressRows, 3) == SQLITE_NULL ? nil : sqlite3_column_double(addressRows, 3)
            let longitude: Double? = sqlite3_column_type(addressRows, 4) == SQLITE_NULL ? nil : sqlite3_column_double(addressRows, 4)
            addresses[path] = PhotoAddress(name: name, formatted: formatted,
                                           latitude: latitude, longitude: longitude)
        }
        workspace.addresses = addresses.isEmpty ? nil : addresses

        var coordinates: [String: PhotoCoordinate] = [:]
        let coordinateRows = try db.prepare("SELECT path, latitude, longitude FROM photo_coordinates")
        defer { sqlite3_finalize(coordinateRows) }
        while try db.row(coordinateRows) {
            guard let path = text(coordinateRows, 0),
                  let coordinate = PhotoCoordinate(latitude: sqlite3_column_double(coordinateRows, 1),
                                                   longitude: sqlite3_column_double(coordinateRows, 2)) else { continue }
            coordinates[path] = coordinate
        }
        workspace.coordinates = coordinates.isEmpty ? nil : coordinates

        var geocode: [String: String] = [:]
        let geocodeRows = try db.prepare("SELECT key, value FROM geocode_cache")
        defer { sqlite3_finalize(geocodeRows) }
        while try db.row(geocodeRows) {
            guard let key = text(geocodeRows, 0), let value = text(geocodeRows, 1) else { continue }
            geocode[key] = value
        }
        workspace.geocodeCache = geocode.isEmpty ? nil : geocode
        return workspace
    }

    private func writeFull(_ workspace: Workspace) throws {
        let db = try currentConnection()
        try db.execute("BEGIN IMMEDIATE")
        do {
            for table in Connection.tables { try db.execute("DELETE FROM \(table)") }
            try writeSections(db, from: nil, to: workspace)
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    private func writeDiff(from previous: Workspace?, to workspace: Workspace) throws {
        let db = try currentConnection()
        try db.execute("BEGIN IMMEDIATE")
        do {
            if previous == nil {
                for table in Connection.tables { try db.execute("DELETE FROM \(table)") }
            }
            try writeSections(db, from: previous, to: workspace)
            try db.execute("COMMIT")
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    private func writeSections(_ db: Connection, from old: Workspace?, to new: Workspace) throws {
        if old == nil || old?.folders != new.folders {
            let members = Dictionary(uniqueKeysWithValues: new.folders.compactMap { folder in
                folder.lightroomFiles.map { (folder.url.path, $0) }
            })
            let json = try JSONEncoder().encode(members)
            try db.run("INSERT OR REPLACE INTO app_state(key, value) VALUES('lightroomFiles', ?)",
                       [.text(String(decoding: json, as: UTF8.self))])
            try db.execute("DELETE FROM folders")
            for (index, folder) in new.folders.enumerated() {
                try db.run("INSERT INTO folders(position, path, recursive) VALUES(?, ?, ?)",
                           [.int(index), .text(folder.url.absoluteString), .int(folder.recursive ? 1 : 0)])
            }
        }
        if old?.lightroomKnown != new.lightroomKnown {
            let json = try JSONEncoder().encode(new.lightroomKnown ?? [:])
            try db.run("INSERT OR REPLACE INTO app_state(key, value) VALUES('lightroomKnown', ?)",
                       [.text(String(decoding: json, as: UTF8.self))])
        }
        if old?.lightroomRemoved != new.lightroomRemoved {
            let json = try JSONEncoder().encode(new.lightroomRemoved ?? [:])
            try db.run("INSERT OR REPLACE INTO app_state(key, value) VALUES('lightroomRemoved', ?)",
                       [.text(String(decoding: json, as: UTF8.self))])
        }
        if old?.ignoredLightroomFolders != new.ignoredLightroomFolders {
            let json = try JSONEncoder().encode(new.ignoredLightroomFolders ?? [])
            try db.run("INSERT OR REPLACE INTO app_state(key, value) VALUES('ignoredLightroomFolders', ?)",
                       [.text(String(decoding: json, as: UTF8.self))])
        }
        if old == nil || old?.active != new.active {
            if let active = new.active {
                try db.run("INSERT OR REPLACE INTO app_state(key, value) VALUES('active', ?)",
                           [.text(active.absoluteString)])
            } else {
                try db.run("DELETE FROM app_state WHERE key = 'active'", [])
            }
        }
        if old == nil || old?.excluded != new.excluded {
            try db.execute("DELETE FROM excluded_folders")
            for url in new.excluded ?? [] {
                try db.run("INSERT OR IGNORE INTO excluded_folders(path) VALUES(?)", [.text(url.absoluteString)])
            }
        }
        if old == nil || old?.lightroomFolders != new.lightroomFolders {
            try db.execute("DELETE FROM lightroom_folders")
            for (index, path) in (new.lightroomFolders ?? []).enumerated() {
                try db.run("INSERT INTO lightroom_folders(position, path) VALUES(?, ?)",
                           [.int(index), .text(path)])
            }
        }
        try syncKeyed(db, table: "folder_positions",
                      old: old?.allPositions, new: new.allPositions,
                      full: old == nil,
                      deleteSQL: "DELETE FROM folder_positions WHERE scope = ?",
                      deleteKey: { [.text($0)] },
                      upsert: { key, value in
                          try db.run("INSERT OR REPLACE INTO folder_positions(scope, photo, position, in_bin, discarded, bin_index) VALUES(?, ?, ?, ?, ?, ?)",
                                     [.text(key), .text(value.photo?.absoluteString), .int(value.index),
                                      .int(value.inBin ? 1 : 0), .text(value.discarded?.absoluteString), .int(value.binIndex)])
                      })
        try syncKeyed(db, table: "photo_transforms",
                      old: old?.transforms, new: new.transforms,
                      full: old == nil,
                      deleteSQL: "DELETE FROM photo_transforms WHERE path = ?",
                      deleteKey: { [.text($0)] },
                      upsert: { key, value in
                          let payload = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
                          try db.run("INSERT OR REPLACE INTO photo_transforms(path, payload) VALUES(?, ?)",
                                     [.text(key), .text(payload)])
                      })
        try syncKeyed(db, table: "photo_addresses",
                      old: old?.addresses, new: new.addresses,
                      full: old == nil,
                      deleteSQL: "DELETE FROM photo_addresses WHERE path = ?",
                      deleteKey: { [.text($0)] },
                      upsert: { key, value in
                          try db.run("INSERT OR REPLACE INTO photo_addresses(path, name, formatted, latitude, longitude) VALUES(?, ?, ?, ?, ?)",
                                     [.text(key), .text(value.name), .text(value.formatted),
                                      .double(value.latitude), .double(value.longitude)])
                      })
        try syncKeyed(db, table: "photo_coordinates",
                      old: old?.coordinates, new: new.coordinates,
                      full: old == nil,
                      deleteSQL: "DELETE FROM photo_coordinates WHERE path = ?",
                      deleteKey: { [.text($0)] },
                      upsert: { key, value in
                          try db.run("INSERT OR REPLACE INTO photo_coordinates(path, latitude, longitude) VALUES(?, ?, ?)",
                                     [.text(key), .double(value.latitude), .double(value.longitude)])
                      })
        try syncKeyed(db, table: "geocode_cache",
                      old: old?.geocodeCache, new: new.geocodeCache,
                      full: old == nil,
                      deleteSQL: "DELETE FROM geocode_cache WHERE key = ?",
                      deleteKey: { [.text($0)] },
                      upsert: { key, value in
                          try db.run("INSERT OR REPLACE INTO geocode_cache(key, value) VALUES(?, ?)",
                                     [.text(key), .text(value)])
                      })
    }

    private func syncKeyed<Value: Equatable>(_ db: Connection, table: String,
                                             old: [String: Value]?, new: [String: Value]?,
                                             full: Bool,
                                             deleteSQL: String, deleteKey: (String) -> [Connection.Value],
                                             upsert: (String, Value) throws -> Void) throws {
        let newValues = new ?? [:]
        if full {
            for (key, value) in newValues { try upsert(key, value) }
            return
        }
        let oldValues = old ?? [:]
        let keys = Set(oldValues.keys).union(newValues.keys)
        for key in keys where oldValues[key] != newValues[key] {
            if let value = newValues[key] {
                try upsert(key, value)
            } else {
                try db.run(deleteSQL, deleteKey(key))
            }
        }
    }

    private func text(_ statement: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : String(cString: sqlite3_column_text(statement, column))
    }

    final class Connection {
        static let tables = ["folders", "app_state", "excluded_folders", "lightroom_folders",
                             "folder_positions", "photo_transforms", "photo_addresses",
                             "photo_coordinates", "geocode_cache"]
        enum Value {
            case text(String?)
            case int(Int)
            case double(Double?)
        }

        private let handle: OpaquePointer
        private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        private var failure: FileIssue {
            FileIssue("图库工作区数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
        }

        deinit {
            sqlite3_close(handle)
        }

        init(_ file: URL) throws {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开图库工作区数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "PRAGMA foreign_keys = ON")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS folders(position INTEGER NOT NULL, path TEXT NOT NULL, recursive INTEGER NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS app_state(key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS excluded_folders(path TEXT PRIMARY KEY NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS lightroom_folders(position INTEGER NOT NULL, path TEXT NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS folder_positions(scope TEXT PRIMARY KEY NOT NULL, photo TEXT, position INTEGER NOT NULL, in_bin INTEGER NOT NULL, discarded TEXT, bin_index INTEGER NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS photo_transforms(path TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS photo_addresses(path TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, formatted TEXT NOT NULL, latitude REAL, longitude REAL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS photo_coordinates(path TEXT PRIMARY KEY NOT NULL, latitude REAL NOT NULL, longitude REAL NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS geocode_cache(key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
                if SQLiteSupport.userVersion(raw) < 2 {
                    // Version 2 removes the legacy metadata-conflict table.
                    try Self.exec(raw, "DROP TABLE IF EXISTS metadata_resolutions")
                    SQLiteSupport.setUserVersion(raw, 2)
                }
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("图库工作区数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        func execute(_ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure }
        }

        func prepare(_ sql: String) throws -> OpaquePointer {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
                throw failure
            }
            return statement
        }

        func row(_ statement: OpaquePointer) throws -> Bool {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: true
            case SQLITE_DONE: false
            default: throw failure
            }
        }

        func scalarText(_ sql: String) throws -> String? {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            guard try row(statement), sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
            return String(cString: sqlite3_column_text(statement, 0))
        }

        func run(_ sql: String, _ values: [Value]) throws {
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            for (offset, value) in values.enumerated() {
                let index = Int32(offset + 1)
                let status: Int32
                switch value {
                case .text(let text):
                    if let text {
                        status = sqlite3_bind_text(statement, index, text, -1, transient)
                    } else {
                        status = sqlite3_bind_null(statement, index)
                    }
                case .int(let number):
                    status = sqlite3_bind_int64(statement, index, Int64(number))
                case .double(let number):
                    if let number {
                        status = sqlite3_bind_double(statement, index, number)
                    } else {
                        status = sqlite3_bind_null(statement, index)
                    }
                }
                guard status == SQLITE_OK else { throw failure }
            }
            _ = try row(statement)
        }
    }
}
