import Foundation

struct CardRecord: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let date: Date
    let sourceName: String
    let sourcePath: String
    let sourceIdentity: String
    let sourceSignature: String?
    let destination: URL
    let total: Int
    let completed: Int
    let skipped: Int
    let skippedFiles: Int
    let failed: Int
    let files: Int
    let bytes: Int64
    let duration: Double
    let hashVerified: Bool
    let verifiedFiles: Int
    let ejected: Bool
    let cancelled: Bool
    let isRetry: Bool
    let failureMessages: [String]

    var summary: String {
        if cancelled { return "已取消，已清理本次写入的文件" }
        var parts = ["拷贝 \(completed) 张"]
        if skipped > 0 { parts.append("跳过已存在 \(skipped) 张") }
        if failed > 0 { parts.append("失败 \(failed) 张") }
        parts.append("\(files) 个文件")
        if bytes > 0 { parts.append(bytes.formatted(.byteCount(style: .file))) }
        if duration > 0 { parts.append(String(format: "%.1f 秒", duration)) }
        if hashVerified { parts.append("SHA-256 校验 \(verifiedFiles) 个文件") }
        if ejected { parts.append("已安全推出存储卡") }
        return parts.joined(separator: " · ")
    }
}

enum CardHistoryStore {
    static let file = URL.applicationSupportDirectory
        .appending(path: "SwiftCull")
        .appending(path: "CardHistory.json")
    static let limit = 100

    static func load(from url: URL) -> [CardRecord] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([CardRecord].self, from: data)) ?? []
    }

    static func save(_ records: [CardRecord], to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(records).write(to: url, options: .atomic)
    }

    static func appended(_ record: CardRecord, to records: [CardRecord]) -> [CardRecord] {
        var updated = records
        updated.insert(record, at: 0)
        if updated.count > limit { updated.removeLast(updated.count - limit) }
        return updated
    }
}
