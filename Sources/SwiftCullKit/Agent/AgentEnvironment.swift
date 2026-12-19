import Foundation

enum AgentError: Error, LocalizedError, Sendable {
    case usage(String)
    case notFound(String)
    case writeDisabled
    case unavailable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .usage(let message): message
        case .notFound(let message): message
        case .writeDisabled:
            "写入已禁用。请在 SwiftCull「设置 → 自动化」中打开「允许命令行与 MCP 写入图库」，或使用 --allow-writes / 设置环境变量 SWIFTCULL_ALLOW_WRITES=1。"
        case .unavailable(let message): message
        case .failed(let message): message
        }
    }
}

/// Shared on/off preference written by 设置 → 自动化 and read by every CLI/MCP process.
/// Stored next to `Edits.sqlite` so `--home` / `SWIFTCULL_HOME` libraries stay self-contained.
struct AgentPreferences: Codable, Equatable, Sendable {
    var mcpEnabled = false
    var allowWrites = false

    static let fileName = "AgentSettings.json"

    init(mcpEnabled: Bool = false, allowWrites: Bool = false) {
        self.mcpEnabled = mcpEnabled
        self.allowWrites = allowWrites
    }

    private enum CodingKeys: String, CodingKey {
        case mcpEnabled
        case allowWrites
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mcpEnabled = try container.decodeIfPresent(Bool.self, forKey: .mcpEnabled) ?? false
        allowWrites = try container.decodeIfPresent(Bool.self, forKey: .allowWrites) ?? false
    }

    static func url(in supportDirectory: URL) -> URL {
        supportDirectory.appending(path: fileName, directoryHint: .notDirectory)
    }

    static func load(from supportDirectory: URL) -> AgentPreferences {
        guard let data = try? Data(contentsOf: url(in: supportDirectory)) else { return AgentPreferences() }
        return (try? JSONDecoder().decode(AgentPreferences.self, from: data)) ?? AgentPreferences()
    }

    func save(to supportDirectory: URL) throws {
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url(in: supportDirectory), options: .atomic)
    }
}

/// Resolves every on-disk location the headless tools touch. Unlike the app's defaults,
/// this never depends on the current working directory or `Bundle.main` identity, so the
/// CLI and the GUI always converge on the same `Edits.sqlite` and caches.
struct AgentEnvironment: Sendable {
    let supportDirectory: URL
    let cacheDirectory: URL
    let allowWrites: Bool
    /// Whether `swiftcull mcp` is allowed to start (设置 → 自动化 switch).
    var mcpEnabled = false

    var sessionFile: URL { supportDirectory.appending(path: "Edits.sqlite", directoryHint: .notDirectory) }
    var metadataCacheRoot: URL { cacheDirectory.appending(path: "Metadata", directoryHint: .isDirectory) }
    var searchIndexRoot: URL { cacheDirectory.appending(path: "Search", directoryHint: .isDirectory) }
    var modelsDirectory: URL { supportDirectory.appending(path: "Models", directoryHint: .isDirectory) }
    var exportedFile: URL { supportDirectory.appending(path: "Exported.json", directoryHint: .notDirectory) }
    var ledgerFile: URL { supportDirectory.appending(path: "StatsLedger.json", directoryHint: .notDirectory) }
    var gpxTracksFile: URL { supportDirectory.appending(path: "GPXTracks.json", directoryHint: .notDirectory) }

    /// Write permission precedence: explicit `--allow-writes` > `SWIFTCULL_ALLOW_WRITES`
    /// (both `1` and `0` are honored) > the shared 设置 → 自动化 switch.
    static func resolve(home: String? = nil, cache: String? = nil, allowWrites: Bool = false,
                        environment: [String: String] = ProcessInfo.processInfo.environment) -> AgentEnvironment {
        let homeValue = nonEmpty(home) ?? nonEmpty(environment["SWIFTCULL_HOME"])
        let support: URL
        if let homeValue {
            support = URL(filePath: expand(homeValue), directoryHint: .isDirectory)
        } else {
            support = Workspace.supportDirectory
        }
        let cacheValue = nonEmpty(cache) ?? nonEmpty(environment["SWIFTCULL_CACHE"])
        let cacheDirectory: URL
        if let cacheValue {
            cacheDirectory = URL(filePath: expand(cacheValue), directoryHint: .isDirectory)
        } else if homeValue != nil {
            cacheDirectory = support.appending(path: "Cache", directoryHint: .isDirectory)
        } else {
            cacheDirectory = URL.cachesDirectory.appending(path: Workspace.appDirectory, directoryHint: .isDirectory)
        }
        let preferences = AgentPreferences.load(from: support)
        let writes: Bool
        if allowWrites {
            writes = true
        } else if let envWrites = environment["SWIFTCULL_ALLOW_WRITES"]?.lowercased() {
            writes = ["1", "true", "yes"].contains(envWrites)
        } else {
            writes = preferences.allowWrites
        }
        return AgentEnvironment(supportDirectory: support, cacheDirectory: cacheDirectory,
                                allowWrites: writes, mcpEnabled: preferences.mcpEnabled)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    private static func expand(_ path: String) -> String {
        (path as NSString).expandingTildeInPath
    }
}
