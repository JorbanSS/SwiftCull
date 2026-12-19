import Foundation

/// Durable, tiny ledger for "space reclaimed" wins that can no longer be derived from
/// the filesystem (permanently deleted files) or that only exist as a side effect of a
/// one-off action (compressed exports).
struct StatsLedger: Codable, Sendable, Equatable {
    struct Entry: Codable, Sendable, Identifiable, Equatable {
        enum Kind: String, Codable, Sendable {
            case deletion
            case export
        }

        var id = UUID()
        var date = Date.now
        var kind: Kind
        var bytes: Int64
        var count: Int = 1
        /// Original folder for deletions, or the export destination for exports.
        var location: String = ""
        var originalBytes: Int64 = 0
        var exportedBytes: Int64 = 0
    }

    struct Summary: Codable, Sendable, Equatable {
        var deletedBytes: Int64 = 0
        var deletedCount: Int = 0
        var exportSavedBytes: Int64 = 0
        var exportCount: Int = 0

        var totalFreedBytes: Int64 { max(0, deletedBytes + exportSavedBytes) }
    }

    var version = 1
    var entries: [Entry] = []

    var summary: Summary {
        var result = Summary()
        for entry in entries {
            switch entry.kind {
            case .deletion:
                result.deletedBytes += entry.bytes
                result.deletedCount += entry.count
            case .export:
                result.exportSavedBytes += entry.bytes
                result.exportCount += 1
            }
        }
        return result
    }

    var totalFreedBytes: Int64 { summary.totalFreedBytes }
    var recentEntries: [Entry] {
        entries.sorted { $0.date > $1.date }
    }

    /// Returns the number of bytes added to the ledger.
    @discardableResult
    mutating func recordDeletion(bytes: Int64, folder: String, count: Int = 1, date: Date = .now) -> Int64 {
        let value = max(0, bytes)
        entries.append(Entry(date: date, kind: .deletion, bytes: value, count: count, location: folder))
        return value
    }

    /// Records `max(0, original − exported)` for a successful export batch.
    /// Returns the recorded savings; zero batches are not appended.
    @discardableResult
    mutating func recordExport(originalBytes: Int64, exportedBytes: Int64, photos: Int,
                               destination: String = "", date: Date = .now) -> Int64 {
        guard originalBytes > 0, exportedBytes > 0, photos > 0 else { return 0 }
        let saved = max(0, originalBytes - exportedBytes)
        guard saved > 0 else { return 0 }
        entries.append(Entry(date: date, kind: .export, bytes: saved, count: photos,
                             location: destination, originalBytes: originalBytes, exportedBytes: exportedBytes))
        return saved
    }

    mutating func reset() {
        entries.removeAll()
    }

    static func load(from url: URL) -> StatsLedger {
        guard let data = try? Data(contentsOf: url) else { return StatsLedger() }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let ledger = try? decoder.decode(StatsLedger.self, from: data) else { return StatsLedger() }
        return ledger
    }

    func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(self).write(to: url, options: .atomic)
    }
}
