import Accelerate
import Foundation
import SQLite3

enum PeopleAlbum: Hashable, Codable, Sendable {
    case overview
    case individual(UUID)
    case together([UUID]) // Empty means every group photo.
}

struct PeopleAlbumThresholds: Equatable, Sendable {
    static let range = 1...10_000
    static let defaultMinimum = 3
    static let individualKey = "peopleMinimumAlbumPhotos"
    static let groupKey = "peopleMinimumGroupPhotos"

    let individual: Int
    let group: Int

    init(individual: Int = defaultMinimum, group: Int = defaultMinimum) {
        self.individual = min(Self.range.upperBound, max(Self.range.lowerBound, individual))
        self.group = min(Self.range.upperBound, max(Self.range.lowerBound, group))
    }

    init(defaults: UserDefaults) {
        self.init(individual: defaults.object(forKey: Self.individualKey) as? Int ?? Self.defaultMinimum,
                  group: defaults.object(forKey: Self.groupKey) as? Int ?? Self.defaultMinimum)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(individual, forKey: Self.individualKey)
        defaults.set(group, forKey: Self.groupKey)
    }
}

struct PeopleSnapshot: Sendable {
    struct Face: Identifiable, Sendable {
        let id: UUID
        let photo: Photo
        let rect: CGRect
    }
    struct Subject: Identifiable, Sendable {
        let id: UUID
        let kind: Portrait.Kind
        var cover: Face
        let name: String
        let hidden: Bool
        var title: String { name.isEmpty ? "未命名\(kind.rawValue)" : name }
    }
    var subjects = [UUID: Subject]()
    var visible = [Subject]()
    var hidden = [Subject]()
    var faces = [URL: [Face]]()
    var albums = [PeopleAlbum: [Photo]]()
    var groups = [PeopleAlbum]()

    // Both lists are sorted by descending album size when built off the main actor.
    // A threshold change only moves the visible boundary; no scan or full-library filtering is needed.
    func visibleSubjects(minimum: Int) -> ArraySlice<Subject> {
        prefixMeeting(visible, minimum: minimum) { albums[.individual($0.id)]?.count ?? 0 }
    }

    func visibleGroups(minimum: Int) -> ArraySlice<PeopleAlbum> {
        prefixMeeting(groups, minimum: minimum) { albums[$0]?.count ?? 0 }
    }

    private func prefixMeeting<Element>(_ sorted: [Element], minimum: Int,
                                        count: (Element) -> Int) -> ArraySlice<Element> {
        var lower = 0
        var upper = sorted.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if count(sorted[middle]) >= minimum { lower = middle + 1 }
            else { upper = middle }
        }
        return sorted.prefix(lower)
    }

    func title(_ album: PeopleAlbum) -> String {
        switch album {
        case .overview: "人物与宠物"
        case .individual(let id): subjects[id]?.title ?? "人物与宠物"
        case .together(let ids): ids.isEmpty ? "全部合照" : ids.compactMap { subjects[$0]?.title }.joined(separator: "、")
        }
    }
}

enum PeopleEdit: Sendable {
    case rename(UUID, String)
    case hide(UUID, Bool)
    case merge(UUID, into: UUID)
    case remove(UUID, photo: URL)
}

private struct PeoplePreferences: Codable {
    var names = [UUID: String]()
    var hidden = Set<UUID>()
    var aliases = [UUID: UUID]()

    mutating func merge(_ source: UUID, into target: UUID) {
        // Flatten aliases so previously merged photos, including offline ones, follow the target.
        for (key, value) in aliases where value == source { aliases[key] = target }
        aliases[source] = target
        if names[target] == nil { names[target] = names[source] }
        names[source] = nil
    }
}

private struct Match: Codable {
    let subject: UUID
    let portrait: Portrait
}

/// Compare against one normalized centroid per identity. Never infer two occurrences
/// of the same subject in one photo, or automatically join two existing albums.
private struct PortraitMatcher {
    struct Center {
        var sum: [Float]
        var unit: [Float]
    }
    var centers = [Portrait.Kind: [UUID: Center]]()

    mutating func learn(_ portrait: Portrait, as id: UUID) {
        let v = portrait.vector
        guard !v.isEmpty else { return }
        var sum = v
        if let prior = centers[portrait.kind]?[id], prior.sum.count == v.count {
            sum = vDSP.add(prior.sum, v)
        }
        centers[portrait.kind, default: [:]][id] = Center(sum: sum, unit: Portrait.normalized(sum))
    }

    func identify(_ portrait: Portrait, excluding used: Set<UUID>) throws -> UUID {
        guard !portrait.vector.isEmpty, let candidates = centers[portrait.kind] else { return UUID() }
        let threshold: Float = portrait.kind == .person ? 0.50 : 0.78
        var best: Float = -1, second: Float = -1, winner: UUID?
        for (id, center) in candidates where center.unit.count == portrait.vector.count {
            try Task.checkCancellation()
            let score = vDSP.dot(center.unit, portrait.vector)
            if score > best {
                second = best
                best = score
                winner = id
            } else { second = max(second, score) }
        }
        guard let winner, best >= threshold, best - second >= 0.05, !used.contains(winner) else { return UUID() }
        return winner
    }
}

/// One row per file version, including completed photos with no detections. Removing
/// an association leaves its row intact so an incremental scan won't undo the edit.
struct PeopleIndex {
    private var preferences = PeoplePreferences()
    private var keys = [URL: String]()
    private var records = [URL: [Match]]()
    private var matcher = PortraitMatcher()
    private var dirty = Set<URL>()
    private var preferencesChanged = false

    func contains(_ photo: Photo) -> Bool { records[photo.id] != nil }
    func canRead(_ photo: Photo) -> Bool { keys[photo.id] != nil }

    mutating func add(_ portraits: [Portrait], for photo: Photo) throws {
        guard canRead(photo), !contains(photo) else { return }
        var used = Set<UUID>()
        var matches = [Match]()
        for portrait in portraits {
            let id = try matcher.identify(portrait, excluding: used)
            used.insert(id)
            matcher.learn(portrait, as: id)
            matches.append(Match(subject: id, portrait: portrait))
        }
        records[photo.id] = matches
        dirty.insert(photo.id)
    }

    private func resolved(_ match: Match) -> UUID { preferences.aliases[match.subject] ?? match.subject }

    mutating func apply(_ edit: PeopleEdit, in snapshot: PeopleSnapshot) throws {
        let invalid = FileIssue("相册已更新，请重新选择。")
        switch edit {
        case .rename(let id, let name):
            guard snapshot.subjects[id] != nil else { throw invalid }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            preferences.names[id] = trimmed.isEmpty ? nil : trimmed
        case .hide(let id, let hidden):
            guard snapshot.subjects[id] != nil else { throw invalid }
            if hidden { preferences.hidden.insert(id) } else { preferences.hidden.remove(id) }
        case .merge(let source, let target):
            guard source != target, let first = snapshot.subjects[source], let second = snapshot.subjects[target],
                  first.kind == second.kind, !first.hidden, !second.hidden else { throw invalid }
            preferences.merge(source, into: target)
        case .remove(let id, let url):
            guard let matches = records[url], matches.contains(where: { resolved($0) == id }) else { throw invalid }
            records[url] = matches.filter { resolved($0) != id }
            dirty.insert(url)
            return
        }
        preferencesChanged = true
    }

    func snapshot(_ photos: [Photo]) throws -> PeopleSnapshot {
        var result = PeopleSnapshot()
        for photo in photos {
            try Task.checkCancellation()
            guard let matches = records[photo.id], !matches.isEmpty else { continue }
            var visible = [PeopleSnapshot.Face]()
            var seen = Set<UUID>()
            for match in matches {
                let id = resolved(match)
                guard seen.insert(id).inserted else { continue }
                let face = PeopleSnapshot.Face(id: id, photo: photo, rect: match.portrait.rect)
                let hidden = preferences.hidden.contains(id)
                if let subject = result.subjects[id] {
                    if face.rect.width > subject.cover.rect.width { result.subjects[id]?.cover = face }
                } else {
                    result.subjects[id] = .init(id: id, kind: match.portrait.kind, cover: face,
                                                name: preferences.names[id] ?? "", hidden: hidden)
                }
                if !hidden {
                    visible.append(face)
                    result.albums[.individual(id), default: []].append(photo)
                }
            }
            result.faces[photo.id] = visible
            if visible.count >= 2 {
                result.albums[.together([]), default: []].append(photo)
                let group = PeopleAlbum.together(visible.map(\.id).sorted())
                if result.albums[group] == nil { result.groups.append(group) }
                result.albums[group, default: []].append(photo)
            }
        }
        let albums = result.albums
        result.groups.sort { (albums[$0]?.count ?? 0) > (albums[$1]?.count ?? 0) }
        let ordered = result.subjects.values.sorted { lhs, rhs in
            let left = albums[.individual(lhs.id)]?.count ?? 0, right = albums[.individual(rhs.id)]?.count ?? 0
            return left == right ? lhs.id < rhs.id : left > right
        }
        result.hidden = ordered.filter(\.hidden)
        result.visible = ordered.filter { !$0.hidden }
        return result
    }

    private static func prepare(_ db: EditStore.Connection) throws {
        try db.execute("CREATE TABLE IF NOT EXISTS people_index(key TEXT PRIMARY KEY, value BLOB NOT NULL) WITHOUT ROWID")
    }

    static func load(_ photos: [Photo], store: EditStore) throws -> PeopleIndex {
        var index = PeopleIndex()
        var urls = [String: URL]()
        for photo in photos {
            try Task.checkCancellation()
            guard let file = FileFingerprint.read(photo.id) else { continue }
            let key = file.cacheKey(for: photo.id, version: "people-1")
            index.keys[photo.id] = key
            urls[key] = photo.id
        }
        try store.transaction { db in
            try prepare(db)
            let query = try db.prepare("SELECT key,value FROM people_index")
            defer { sqlite3_finalize(query) }
            let decoder = PropertyListDecoder()
            while try db.row(query) {
                try Task.checkCancellation()
                let key = String(cString: sqlite3_column_text(query, 0))
                guard key == "preferences" || urls[key] != nil, let bytes = sqlite3_column_blob(query, 1) else { continue }
                let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(query, 1)))
                if let url = urls[key] { index.records[url] = try decoder.decode([Match].self, from: data) }
                else { index.preferences = try decoder.decode(PeoplePreferences.self, from: data) }
            }
        }
        for matches in index.records.values {
            try Task.checkCancellation()
            for match in matches { index.matcher.learn(match.portrait, as: index.resolved(match)) }
        }
        return index
    }

    mutating func save(to store: EditStore) throws {
        guard !dirty.isEmpty || preferencesChanged else { return }
        try store.transaction { db in
            try Task.checkCancellation()
            let statement = try db.prepare("INSERT OR REPLACE INTO people_index VALUES(?,?)")
            defer { sqlite3_finalize(statement) }
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            func put<T: Encodable>(_ key: String, _ value: T) throws {
                sqlite3_reset(statement)
                try db.bindText(key, to: statement, at: 1)
                let data = try encoder.encode(value)
                try data.withUnsafeBytes { bytes in
                    guard sqlite3_bind_blob(statement, 2, bytes.baseAddress, Int32(bytes.count),
                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK else { throw FileIssue("无法保存识别结果。") }
                }
                _ = try db.row(statement)
            }
            if preferencesChanged { try put("preferences", preferences) }
            for url in dirty {
                if let key = keys[url], let matches = records[url] { try put(key, matches) }
            }
        }
        preferencesChanged = false
        dirty.removeAll()
    }

    static func clear(store: EditStore) throws {
        try store.transaction { try $0.execute("DROP TABLE IF EXISTS people_index") }
    }
}
