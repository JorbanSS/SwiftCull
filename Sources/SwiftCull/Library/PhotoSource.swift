import Foundation
import SQLite3

/// Single browsing/selection source shared by the sidebar, preview, quick filter,
/// export, dashboard and creation entry points.
enum PhotoSource: Hashable, Codable, Sendable {
    case allPhotos
    case folder(URL)
    case smartFolder(SmartFolderID)
    case collection(UUID)
    case trash

    var isTrash: Bool {
        if case .trash = self { return true }
        return false
    }
}

enum PhotoPath {
    /// Canonical main-file path used by collections and cross-folder deduplication.
    /// Normalizes Foundation's `/private/tmp` and `/private/var` aliases without touching the disk.
    static func canonical(_ url: URL) -> String {
        canonical(url.path)
    }

    static func canonical(_ path: String) -> String {
        var value = URL(fileURLWithPath: path).standardizedFileURL.path
        for prefix in ["/private/tmp", "/private/var", "/private/etc"] {
            if value == prefix || value.hasPrefix(prefix + "/") {
                value.removeFirst("/private".count)
                break
            }
        }
        return value
    }

    static func canonicalPath(for photo: Photo) -> String {
        canonical(photo.preview)
    }
}

// MARK: - Smart folders

enum SmartFolderGroup: String, CaseIterable, Identifiable, Sendable {
    case common, category, maintenance

    var id: String { rawValue }

    var title: String {
        switch self {
        case .common: "常用"
        case .category: "类别"
        case .maintenance: "拍摄参数与清理"
        }
    }
}

enum SmartFolderID: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case fiveStar
    case fourPlus
    case picked
    case yesterday
    case lastSevenDays
    case unrated
    case exported

    case landscape
    case portrait
    case street
    case starry
    case architecture
    case night
    case food
    case pet

    case located
    case longExposure
    case wideAperture
    case rawCleanup

    var id: String { rawValue }

    var group: SmartFolderGroup {
        switch self {
        case .fiveStar, .fourPlus, .picked, .yesterday, .lastSevenDays, .unrated, .exported:
            .common
        case .landscape, .portrait, .street, .starry, .architecture, .night, .food, .pet:
            .category
        case .located, .longExposure, .wideAperture, .rawCleanup:
            .maintenance
        }
    }

    var title: String {
        switch self {
        case .fiveStar: "五星级"
        case .fourPlus: "四星级及以上"
        case .picked: "已选取"
        case .yesterday: "昨天"
        case .lastSevenDays: "最近 7 天"
        case .unrated: "未筛选"
        case .exported: "已导出"
        case .landscape: "风光"
        case .portrait: "人像"
        case .street: "扫街"
        case .starry: "星空"
        case .architecture: "建筑"
        case .night: "夜景"
        case .food: "美食"
        case .pet: "宠物"
        case .located: "有位置坐标"
        case .longExposure: "慢门长曝光"
        case .wideAperture: "大光圈"
        case .rawCleanup: "待清理 RAW"
        }
    }

    var systemImage: String {
        switch self {
        case .fiveStar: "star.fill"
        case .fourPlus: "star.leadinghalf.filled"
        case .picked: "flag.fill"
        case .yesterday: "calendar"
        case .lastSevenDays: "calendar.badge.clock"
        case .unrated: "questionmark.circle"
        case .exported: "square.and.arrow.up"
        case .landscape: "mountain.2"
        case .portrait: "person.crop.rectangle"
        case .street: "building.2.crop.circle"
        case .starry: "sparkles"
        case .architecture: "building.columns"
        case .night: "moon.stars"
        case .food: "fork.knife"
        case .pet: "pawprint"
        case .located: "mappin.and.ellipse"
        case .longExposure: "timer"
        case .wideAperture: "camera.aperture"
        case .rawCleanup: "internaldrive"
        }
    }

    var isCategory: Bool {
        group == .category
    }
}

struct SmartFolderContext: Sendable {
    var ratings: [URL: Int] = [:]
    var flags: [URL: PhotoFlag] = [:]
    var captures: [URL: PhotoFilter.Capture] = [:]
    var exportedPaths: Set<String> = []
    var coordinates: [String: PhotoCoordinate] = [:]
    var addresses: [String: PhotoAddress] = [:]
    var annotations: [URL: SearchAnnotation] = [:]
    var semanticVectors: [URL: [Float]] = [:]
    var semanticPrototypes: [SmartFolderID: [Float]] = [:]
    let yesterdayDay: String
    let recentDays: Set<String>

    init(ratings: [URL: Int] = [:], flags: [URL: PhotoFlag] = [:],
         captures: [URL: PhotoFilter.Capture] = [:], exportedPaths: Set<String> = [],
         coordinates: [String: PhotoCoordinate] = [:], addresses: [String: PhotoAddress] = [:],
         annotations: [URL: SearchAnnotation] = [:], semanticVectors: [URL: [Float]] = [:],
         semanticPrototypes: [SmartFolderID: [Float]] = [:],
         now: Date = Date(), calendar: Calendar = .current) {
        self.ratings = ratings
        self.flags = flags
        self.captures = captures
        self.exportedPaths = exportedPaths
        self.coordinates = coordinates
        self.addresses = addresses
        self.annotations = annotations
        self.semanticVectors = semanticVectors
        self.semanticPrototypes = semanticPrototypes
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        self.yesterdayDay = Self.dayString(yesterday, calendar: calendar)
        let days = (0..<7).compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        self.recentDays = Set(days.map { Self.dayString($0, calendar: calendar) })
    }

    private static func dayString(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

enum SmartFolderEngine {
    static let minimumLabelConfidence: Float = 0.12
    static let minimumSemanticScore: Float = 0.15

    private static let landscapeLabels: Set<String> = [
        "landscape", "mountain", "lake", "forest", "beach", "ocean", "sea", "water",
        "river", "waterfall", "island", "desert", "canyon", "glacier", "volcano", "snow",
        "sky", "cloudy", "sunset_sunrise", "field", "hill", "valley", "coast", "park", "garden"
    ]
    private static let portraitLabels: Set<String> = [
        "people", "person", "adult", "child", "baby", "face", "portrait", "head", "smile",
        "wedding", "man", "woman", "boy", "girl", "family", "group"
    ]
    private static let streetLabels: Set<String> = [
        "street", "cityscape", "road", "sidewalk", "sign", "car", "automobile", "bicycle",
        "bus", "truck", "motorcycle", "storefront", "market", "urban", "crosswalk"
    ]
    private static let architectureLabels: Set<String> = [
        "building", "tower", "bridge", "house", "church", "castle", "skyscraper", "lighthouse",
        "statue", "column", "arch", "roof", "window", "door", "wall", "facade", "monument", "temple"
    ]
    private static let nightLabels: Set<String> = [
        "night_sky", "night", "moon", "cityscape", "street", "light", "fireworks", "lamp"
    ]
    private static let starLabels: Set<String> = [
        "night_sky", "night", "star", "stars", "milky_way", "galaxy", "constellation", "sky", "moon"
    ]
    private static let foodLabels: Set<String> = [
        "food", "cake", "coffee", "dessert", "fruit", "pizza", "hamburger", "sandwich",
        "sushi", "vegetable", "meal", "plate", "bowl", "bread", "drink", "restaurant", "kitchen"
    ]
    private static let petLabels: Set<String> = [
        "cat", "kitten", "adult_cat", "dog", "puppy", "adult_dog", "rabbit", "hamster",
        "bird", "fish", "pet", "animal"
    ]

    private static let categoryPrompts: [SmartFolderID: String] = [
        .landscape: "风光摄影，山脉、湖泊、海岸、森林或天空",
        .portrait: "人像摄影，人物肖像或人物特写",
        .street: "街头摄影，街道、城市与行人",
        .starry: "星空摄影，银河与夜空长曝光",
        .architecture: "建筑摄影，建筑物、桥梁或城市天际线",
        .night: "夜景摄影，夜间灯光与城市夜色",
        .food: "美食摄影，食物与饮品",
        .pet: "宠物摄影，猫、狗或其他宠物"
    ]

    static func semanticPrompt(for id: SmartFolderID) -> String? {
        categoryPrompts[id]
    }

    static func deduplicated(_ photos: [Photo]) -> [Photo] {
        var seen = Set<String>()
        return photos.filter { seen.insert(PhotoPath.canonicalPath(for: $0)).inserted }
    }

    static func evaluateAll(_ photos: [Photo], context: SmartFolderContext) -> [SmartFolderID: [Photo]] {
        var result = Dictionary(uniqueKeysWithValues: SmartFolderID.allCases.map { ($0, [Photo]()) })
        for photo in deduplicated(photos) {
            for id in SmartFolderID.allCases where matches(id, photo: photo, context: context) {
                result[id, default: []].append(photo)
            }
        }
        return result
    }

    static func matches(_ id: SmartFolderID, photo: Photo, context: SmartFolderContext) -> Bool {
        let rating = context.ratings[photo.id] ?? 0
        let flag = context.flags[photo.id] ?? .unflagged
        let capture = context.captures[photo.id]
        switch id {
        case .fiveStar:
            return rating == 5
        case .fourPlus:
            return rating >= 4
        case .picked:
            return flag == .picked
        case .yesterday:
            return capture?.day == context.yesterdayDay
        case .lastSevenDays:
            guard let day = capture?.day, !day.isEmpty else { return false }
            return context.recentDays.contains(day)
        case .unrated:
            return rating == 0 && flag.rawValue == 0
        case .exported:
            if context.exportedPaths.contains(photo.id.path) { return true }
            return photo.files.contains { context.exportedPaths.contains($0.path) }
        case .landscape:
            return matchesCategory(.landscape, labels: landscapeLabels, photo: photo, context: context)
        case .portrait:
            return matchesCategory(.portrait, labels: portraitLabels, photo: photo, context: context)
        case .street:
            return matchesCategory(.street, labels: streetLabels, photo: photo, context: context)
        case .architecture:
            return matchesCategory(.architecture, labels: architectureLabels, photo: photo, context: context)
        case .food:
            return matchesCategory(.food, labels: foodLabels, photo: photo, context: context)
        case .pet:
            return matchesCategory(.pet, labels: petLabels, photo: photo, context: context)
        case .night:
            if hasLabel(photo, in: nightLabels, context: context) { return true }
            if let hour = capture?.hour, hour >= 19 || hour < 5,
               hasLabel(photo, in: streetLabels.union(architectureLabels).union(["light", "moon"]), context: context) {
                return true
            }
            return matchesSemantic(.night, photo: photo, context: context)
        case .starry:
            let labels = labelsFor(photo, context: context)
            let starSignal = labels.contains { starLabels.contains($0.key) && $0.value >= minimumLabelConfidence }
            let exposure = capture?.exposureTime ?? 0
            let iso = capture?.iso ?? 0
            let opticalNight = (exposure >= 1 || iso >= 1600) && starSignal
            if opticalNight { return true }
            if hasLabel(photo, in: ["star", "stars", "milky_way", "galaxy", "constellation"], context: context) {
                return true
            }
            return matchesSemantic(.starry, photo: photo, context: context)
        case .located:
            if context.coordinates[photo.id.path] != nil { return true }
            if let address = context.addresses[photo.id.path],
               address.latitude != nil, address.longitude != nil { return true }
            return false
        case .longExposure:
            return (capture?.exposureTime ?? 0) >= 1
        case .wideAperture:
            guard let aperture = capture?.aperture, aperture > 0 else { return false }
            return aperture <= 2.0
        case .rawCleanup:
            guard photo.raw != nil else { return false }
            return rating <= 1 || flag == .rejected
        }
    }

    private static func labelsFor(_ photo: Photo, context: SmartFolderContext) -> [String: Float] {
        guard let labels = context.annotations[photo.id]?.labels, !labels.isEmpty else { return [:] }
        var lowered: [String: Float] = [:]
        for (key, value) in labels {
            let name = key.lowercased()
            lowered[name] = max(lowered[name] ?? 0, value)
        }
        return lowered
    }

    private static func hasLabel(_ photo: Photo, in identifiers: Set<String>, context: SmartFolderContext) -> Bool {
        let labels = labelsFor(photo, context: context)
        guard !labels.isEmpty else { return false }
        return labels.contains { identifiers.contains($0.key) && $0.value >= minimumLabelConfidence }
    }

    private static func matchesCategory(_ id: SmartFolderID, labels: Set<String>,
                                        photo: Photo, context: SmartFolderContext) -> Bool {
        if hasLabel(photo, in: labels, context: context) { return true }
        return matchesSemantic(id, photo: photo, context: context)
    }

    private static func matchesSemantic(_ id: SmartFolderID, photo: Photo, context: SmartFolderContext) -> Bool {
        guard let prototype = context.semanticPrototypes[id],
              let vector = context.semanticVectors[photo.id],
              vector.count == prototype.count, !vector.isEmpty else { return false }
        return SemanticVectors.cosine(vector, prototype) >= minimumSemanticScore
    }
}

// MARK: - Collections

struct PhotoCollection: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    let createdAt: Date
    /// Canonical paths of each member's main file (JPEG or single RAW/raster).
    var paths: [String]

    init(id: UUID = UUID(), name: String, createdAt: Date = Date(), paths: [String] = []) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.paths = paths
    }
}

/// Durable many-to-many collection storage inside the shared `Edits.sqlite` database.
/// Each operation owns its connection and serializes writes with `BEGIN IMMEDIATE`.
struct CollectionDatabase: Sendable {
    let file: URL
    private let lock = NSLock()

    init(file: URL) {
        self.file = file
    }

    func load() throws -> [PhotoCollection] {
        try transaction { db in
            var result: [PhotoCollection] = []
            let query = try db.prepare("SELECT id, name, created_at FROM collections ORDER BY created_at, id")
            defer { sqlite3_finalize(query) }
            while try db.row(query) {
                guard let idText = sqlite3_column_text(query, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let nameText = sqlite3_column_text(query, 1) else { continue }
                let name = String(cString: nameText).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                result.append(PhotoCollection(id: id, name: name,
                                              createdAt: Date(timeIntervalSince1970: sqlite3_column_double(query, 2))))
            }
            var pathsByID: [UUID: [String]] = [:]
            let items = try db.prepare("SELECT collection_id, path FROM collection_items ORDER BY rowid")
            defer { sqlite3_finalize(items) }
            while try db.row(items) {
                guard let idText = sqlite3_column_text(items, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let pathText = sqlite3_column_text(items, 1) else { continue }
                pathsByID[id, default: []].append(String(cString: pathText))
            }
            for index in result.indices {
                result[index].paths = pathsByID[result[index].id] ?? []
            }
            return result
        }
    }

    func create(_ collection: PhotoCollection) throws {
        try transaction { db in
            let insert = try db.prepare("INSERT INTO collections(id, name, created_at) VALUES(?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            sqlite3_reset(insert)
            guard sqlite3_bind_text(insert, 1, collection.id.uuidString, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_text(insert, 2, collection.name, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_double(insert, 3, collection.createdAt.timeIntervalSince1970) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(insert)
            try db.addItems(collection.id, paths: collection.paths)
        }
    }

    /// Used by the one-time legacy JSON import inside a single transaction.
    func replaceAll(_ collections: [PhotoCollection]) throws {
        try transaction { db in
            try db.execute("DELETE FROM collection_items")
            try db.execute("DELETE FROM collections")
            let insert = try db.prepare("INSERT INTO collections(id, name, created_at) VALUES(?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            for collection in collections {
                sqlite3_reset(insert)
                guard sqlite3_bind_text(insert, 1, collection.id.uuidString, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, collection.name, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 3, collection.createdAt.timeIntervalSince1970) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(insert)
                try db.addItems(collection.id, paths: collection.paths)
            }
        }
    }

    func rename(_ id: UUID, name: String) throws {
        try transaction { db in
            let update = try db.prepare("UPDATE collections SET name = ? WHERE id = ?")
            defer { sqlite3_finalize(update) }
            guard sqlite3_bind_text(update, 1, name, -1, db.transient) == SQLITE_OK,
                  sqlite3_bind_text(update, 2, id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(update)
        }
    }

    func delete(_ id: UUID) throws {
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collections WHERE id = ?")
            defer { sqlite3_finalize(delete) }
            guard sqlite3_bind_text(delete, 1, id.uuidString, -1, db.transient) == SQLITE_OK else {
                throw db.failure
            }
            _ = try db.row(delete)
        }
    }

    func addPaths(_ id: UUID, paths: [String]) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            try db.addItems(id, paths: paths)
        }
    }

    func removePaths(_ id: UUID, paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collection_items WHERE collection_id = ? AND path = ?")
            defer { sqlite3_finalize(delete) }
            for path in paths {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, id.uuidString, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_text(delete, 2, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    func removePathsFromAll(_ paths: Set<String>) throws {
        guard !paths.isEmpty else { return }
        try transaction { db in
            let delete = try db.prepare("DELETE FROM collection_items WHERE path = ?")
            defer { sqlite3_finalize(delete) }
            for path in paths {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    func prune(validPaths: Set<String>) throws {
        try transaction { db in
            let query = try db.prepare("SELECT collection_id, path FROM collection_items")
            defer { sqlite3_finalize(query) }
            var invalid: [(String, String)] = []
            while try db.row(query) {
                guard let idText = sqlite3_column_text(query, 0),
                      let pathText = sqlite3_column_text(query, 1) else { continue }
                let path = String(cString: pathText)
                if !validPaths.contains(path) {
                    invalid.append((String(cString: idText), path))
                }
            }
            guard !invalid.isEmpty else { return }
            let delete = try db.prepare("DELETE FROM collection_items WHERE collection_id = ? AND path = ?")
            defer { sqlite3_finalize(delete) }
            for (id, path) in invalid {
                sqlite3_reset(delete)
                guard sqlite3_bind_text(delete, 1, id, -1, db.transient) == SQLITE_OK,
                      sqlite3_bind_text(delete, 2, path, -1, db.transient) == SQLITE_OK else {
                    throw db.failure
                }
                _ = try db.row(delete)
            }
        }
    }

    private func transaction<T>(_ body: (Connection) throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let db = try Connection(file)
        try db.execute("BEGIN IMMEDIATE")
        do {
            let result = try body(db)
            try db.execute("COMMIT")
            return result
        } catch {
            try? db.execute("ROLLBACK")
            throw error
        }
    }

    final class Connection {
        private let handle: OpaquePointer
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        var failure: FileIssue {
            FileIssue("收藏夹数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
        }

        init(_ file: URL) throws {
            var raw: OpaquePointer?
            guard sqlite3_open(file.path, &raw) == SQLITE_OK, let raw else {
                sqlite3_close(raw)
                throw FileIssue("无法打开收藏夹数据库。")
            }
            do {
                SQLiteSupport.configure(raw, busyTimeout: 5000, durable: true)
                try Self.exec(raw, "PRAGMA foreign_keys = ON")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS collections(id TEXT PRIMARY KEY NOT NULL, name TEXT NOT NULL, created_at REAL NOT NULL)")
                try Self.exec(raw, "CREATE TABLE IF NOT EXISTS collection_items(collection_id TEXT NOT NULL REFERENCES collections(id) ON DELETE CASCADE, path TEXT NOT NULL, added_at REAL NOT NULL, PRIMARY KEY(collection_id, path))")
                try Self.exec(raw, "CREATE INDEX IF NOT EXISTS collection_items_path ON collection_items(path)")
                if SQLiteSupport.userVersion(raw) < 1 {
                    SQLiteSupport.setUserVersion(raw, 1)
                }
            } catch {
                sqlite3_close(raw)
                throw error
            }
            handle = raw
        }

        private static func exec(_ handle: OpaquePointer, _ sql: String) throws {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
                throw FileIssue("收藏夹数据库错误。\n" + String(cString: sqlite3_errmsg(handle)))
            }
        }

        deinit {
            sqlite3_close(handle)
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

        func addItems(_ collectionID: UUID, paths: [String]) throws {
            guard !paths.isEmpty else { return }
            let insert = try prepare("INSERT OR IGNORE INTO collection_items(collection_id, path, added_at) VALUES(?, ?, ?)")
            defer { sqlite3_finalize(insert) }
            let timestamp = Date().timeIntervalSince1970
            for path in paths {
                sqlite3_reset(insert)
                guard sqlite3_bind_text(insert, 1, collectionID.uuidString, -1, transient) == SQLITE_OK,
                      sqlite3_bind_text(insert, 2, path, -1, transient) == SQLITE_OK,
                      sqlite3_bind_double(insert, 3, timestamp) == SQLITE_OK else {
                    throw failure
                }
                _ = try row(insert)
            }
        }
    }

    /// One-time import of the previous `Collections.sqlite` or `Collections.json` files.
    static func migrateLegacyIfNeeded(databaseURL: URL, legacySQLiteURL: URL,
                                     legacyJSONURL: URL, database: CollectionDatabase) {
        let fm = FileManager.default
        let existing = (try? database.load()) ?? []
        if existing.isEmpty {
            if legacySQLiteURL.standardizedFileURL != databaseURL.standardizedFileURL,
               fm.fileExists(atPath: legacySQLiteURL.path),
               WorkspaceDatabase.isSQLite(legacySQLiteURL) {
                let legacy = (try? CollectionDatabase(file: legacySQLiteURL).load()) ?? []
                let cleaned = legacy.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                if !cleaned.isEmpty { try? database.replaceAll(cleaned) }
            } else if fm.fileExists(atPath: legacyJSONURL.path) {
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                if let data = try? Data(contentsOf: legacyJSONURL),
                   let legacy = try? decoder.decode([PhotoCollection].self, from: data) {
                    let cleaned = legacy.filter { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                    if !cleaned.isEmpty { try? database.replaceAll(cleaned) }
                }
            }
        }
        for url in [legacySQLiteURL, legacyJSONURL] where fm.fileExists(atPath: url.path) {
            let backup = URL(fileURLWithPath: url.path + ".migrated")
            if fm.fileExists(atPath: backup.path) {
                try? fm.removeItem(at: url)
            } else {
                try? fm.moveItem(at: url, to: backup)
            }
        }
    }
}

struct CollectionPrompt: Identifiable {
    enum Kind {
        case create(paths: [String], selectAfter: Bool)
        case rename(UUID)
    }
    let id = UUID()
    let kind: Kind
    let initialName: String

    var title: String {
        switch kind {
        case .create: "新建收藏夹"
        case .rename: "重命名收藏夹"
        }
    }

    var actionTitle: String {
        switch kind {
        case .create: "创建"
        case .rename: "重命名"
        }
    }
}
