import Foundation

struct GPXArchivedTrack: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var name: String
    var source: String
    var importedAt: Date
    var points: [GPXPoint]
    var pointCount: Int

    var lineCoordinates: [PhotoCoordinate] {
        points.compactMap(\.coordinate)
    }
}

/// Lightweight archive of imported GPX tracks in Application Support/SwiftCull/GPXTracks.json.
enum GPXTrackStore {
    static func load(from url: URL) -> [GPXArchivedTrack] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([GPXArchivedTrack].self, from: data)) ?? []
    }

    static func save(_ tracks: [GPXArchivedTrack], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(tracks).write(to: url, options: .atomic)
    }

    static let maximumPoints = 1800

    static func archive(_ parsed: [GPXTrack], source: String, now: Date = .now) -> [GPXArchivedTrack] {
        let base = (source as NSString).deletingPathExtension
        return parsed.compactMap { track in
            guard !track.points.isEmpty else { return nil }
            let simplified = simplify(track.points, limit: maximumPoints)
            let name = track.name?.trimmingCharacters(in: .whitespacesAndNewlines)
            return GPXArchivedTrack(id: UUID(), name: name?.isEmpty == false ? name! : base,
                                    source: source, importedAt: now, points: simplified,
                                    pointCount: track.points.count)
        }
    }

    /// Uniform stride plus first/last retains route shape while keeping the archive small.
    static func simplify(_ points: [GPXPoint], limit: Int) -> [GPXPoint] {
        guard limit > 2, points.count > limit else { return points }
        let stride = Int(ceil(Double(points.count - 1) / Double(limit - 1)))
        var sampled: [GPXPoint] = []
        sampled.reserveCapacity(limit)
        var index = 0
        while index < points.count {
            sampled.append(points[index])
            index += stride
        }
        if let last = points.last, sampled.last != last { sampled.append(last) }
        return sampled
    }
}
