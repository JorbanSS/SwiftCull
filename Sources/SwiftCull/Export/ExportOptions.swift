import Foundation
import Observation

@Observable @MainActor
final class ExportOptions {
    var quality = 92.0
    var bySize = false
    var limit = 500
    var watermark = Watermark()
    var naming = FileNaming()
}

struct WatermarkPresets {
    var file = Workspace.file.deletingLastPathComponent().appending(path: "Watermarks.plist")

    func read() throws -> [String: Watermark] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [:] }
        return try PropertyListDecoder().decode([String: Watermark].self, from: Data(contentsOf: file))
    }

    func save(_ values: [String: Watermark]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListEncoder().encode(values).write(to: file, options: .atomic)
    }
}
