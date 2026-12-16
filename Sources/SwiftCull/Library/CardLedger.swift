import Foundation

/// Local fingerprints of files already copied off a card or camera.
/// A fingerprint combines the capture timestamp, original filename and byte size.
struct CardLedger: Codable, Sendable {
    struct Fingerprint: Codable, Hashable, Sendable {
        var timestamp: String
        var name: String
        var size: Int64
    }

    private(set) var fingerprints: Set<Fingerprint> = []

    static let file = URL.applicationSupportDirectory
        .appending(path: Workspace.appDirectory, directoryHint: .isDirectory)
        .appending(path: "CardLedger.json", directoryHint: .notDirectory)

    var count: Int { fingerprints.count }

    func contains(_ fingerprint: Fingerprint) -> Bool {
        fingerprints.contains(fingerprint)
    }

    func contains(all list: [Fingerprint]) -> Bool {
        !list.isEmpty && list.allSatisfy { fingerprints.contains($0) }
    }

    mutating func insert(_ list: [Fingerprint]) {
        fingerprints.formUnion(list)
    }

    static func read(from url: URL = CardLedger.file) -> CardLedger {
        guard let data = try? Data(contentsOf: url),
              let ledger = try? JSONDecoder().decode(CardLedger.self, from: data) else {
            return CardLedger()
        }
        return ledger
    }

    func save(to url: URL = CardLedger.file) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
    }

    static func timestamp(for capture: PhotoFilter.Capture?) -> String {
        guard let capture else { return "" }
        let raw = capture.taken.isEmpty ? capture.day : capture.taken
        guard raw.count >= 10 else { return raw }
        let date = raw.prefix(10).replacingOccurrences(of: ":", with: "-")
        return date + raw.dropFirst(10)
    }
}
