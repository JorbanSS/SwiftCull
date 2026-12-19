import CoreML
import Foundation

/// The pinned Apple Archive contains the Core ML package, alignment template and Apache license.
struct FaceModel: Sendable {
    static let downloadURL = URL(string: "https://huggingface.co/pallepadehat/recall-sface-coreml/resolve/3d444113651907f65d420a5dd5319ba4c5e7623a/sface.aar")!
    static let checksum = "9233e05deb35542328d439199b55bf7b0b9a5c653e3fad07ce47b5bbcecc2d3a"
    let root: URL
    var folder: URL { root.appending(path: "SFace") }
    var compiled: URL { folder.appending(path: "FaceEncoder.mlmodelc") }
    var installed: Bool { FileManager.default.fileExists(atPath: compiled.path) }

    func install(progress: @escaping @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let staging = root.appending(path: ".sface-\(UUID())")
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }
        let archive = staging.appending(path: "sface.aar")
        _ = try await SemanticModelDownloader(modelsDir: root).download(Self.downloadURL, to: archive, progress: progress)
        try prepare(archive, in: staging)
    }

    func prepare(_ archive: URL, in staging: URL) throws {
        try Task.checkCancellation()
        try SemanticModelDownloader.verify(archive, expected: Self.checksum)
        let fm = FileManager.default
        let extracted = staging.appending(path: "extracted")
        try fm.createDirectory(at: extracted, withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/aa")
        process.arguments = ["extract", "-i", archive.path, "-d", extracted.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw SemanticModelError.unzipFailed("SFace") }
        try Task.checkCancellation()
        let package = extracted.appending(path: "FaceEncoder.mlpackage")
        let output = try MLModel.compileModel(at: package)
        defer { try? fm.removeItem(at: output) }
        _ = try MLModel(contentsOf: output)
        try fm.removeItem(at: package)
        try fm.moveItem(at: output, to: extracted.appending(path: compiled.lastPathComponent))
        try Task.checkCancellation()
        if fm.fileExists(atPath: folder.path) {
            _ = try fm.replaceItemAt(folder, withItemAt: extracted)
        } else {
            try fm.moveItem(at: extracted, to: folder)
        }
    }
}
