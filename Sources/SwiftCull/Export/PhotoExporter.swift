import ImageIO
import CoreImage
import Foundation

enum PhotoExporter {
    enum Format: String, CaseIterable, Sendable {
        case originals = "全部原件"
        case raw = "RAW"
        case png = "PNG"
        case rawPNG = "RAW + PNG"
        case jpeg = "JPEG"
        case rawJPEG = "RAW + JPEG"

        var requiresRaw: Bool { self == .raw || self == .rawPNG || self == .rawJPEG }
        var description: String {
            switch self {
            case .originals: "按原格式复制，配对照片会导出两份原件。"
            case .raw: "仅复制 RAW 原件，跳过没有 RAW 的照片。"
            case .png, .rawPNG: "从全尺寸 JPEG 生成 PNG，只有 RAW 时由系统显影。"
            case .jpeg, .rawJPEG: "已有 JPEG 时直接复制，只有 RAW 时生成全尺寸 JPEG。"
            }
        }
    }

    struct Report: Sendable {
        var completed = 0
        var files = 0
        var missingRaw = 0
        var failures: [String] = []
        var cancelled = false
    }

    private enum Output {
        case copy(URL)
        case render(URL, png: Bool)
        var ext: String {
            switch self {
            case .copy(let file): file.pathExtension
            case .render(_, let png): png ? "png" : "jpg"
            }
        }
    }

    private static func outputs(for photo: Photo, format: Format) -> [Output] {
        if format == .originals { return photo.files.map(Output.copy) }
        var parts: [Output] = []
        if format.requiresRaw, let raw = photo.rawSource { parts.append(.copy(raw)) }
        switch format {
        case .png, .rawPNG: parts.append(.render(photo.preview, png: true))
        case .jpeg, .rawJPEG:
            parts.append(photo.hasJPEG ? .copy(photo.preview) : .render(photo.preview, png: false))
        case .raw, .originals: break
        }
        return parts
    }

    @concurrent
    static func run(_ photos: [Photo], format: Format, destination: URL,
                    progress: @MainActor @Sendable (Int) -> Void = { _ in }) async -> Report {
        var report = Report()
        let context = CIContext(options: [.cacheIntermediates: false])
        for (i, photo) in photos.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            let outputs = outputs(for: photo, format: format)
            if format.requiresRaw && photo.rawSource == nil { report.missingRaw += 1 }
            if !outputs.isEmpty {
                do {
                    try autoreleasepool {
                        try write(outputs, stem: photo.preview.deletingPathExtension().lastPathComponent,
                                  to: destination, context: context)
                    }
                    report.completed += 1
                    report.files += outputs.count
                } catch is CancellationError {
                    report.cancelled = true
                    break
                } catch {
                    report.failures.append("\(photo.name) · \(error.localizedDescription)")
                }
            }
            await progress(i + 1)
        }
        return report
    }

    private static func write(_ outputs: [Output], stem: String, to folder: URL, context: CIContext) throws {
        let fm = FileManager.default
        let staging = folder.appending(path: ".SwiftCull-export-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        var suffix = 1
        var targets: [URL]
        repeat {
            let name = suffix == 1 ? stem : "\(stem) (\(suffix))"
            targets = outputs.map { folder.appending(path: name + "." + $0.ext, directoryHint: .notDirectory) }
            suffix += 1
        } while targets.contains(where: { fm.fileExists(atPath: $0.path) })

        var staged: [URL] = []
        for output in outputs {
            try Task.checkCancellation()
            let file = staging.appending(path: "\(staged.count).\(output.ext)")
            switch output {
            case .copy(let source):
                try FileIssue.checkFile(source)
                try fm.copyItem(at: source, to: file)
            case .render(let source, let png):
                try render(source, png: png, to: file, context: context)
            }
            staged.append(file)
        }
        try Task.checkCancellation()
        var committed: [URL] = []
        do {
            for (temp, target) in zip(staged, targets) {
                // Use exclusive creation even if another program wrote the destination after preflight.
                try fm.moveItem(at: temp, to: target)
                committed.append(target)
            }
        } catch {
            for (file, temp) in zip(committed, staged) { try? fm.moveItem(at: file, to: temp) }
            throw error
        }
    }

    private static func render(_ source: URL, png: Bool, to target: URL, context: CIContext) throws {
        try FileIssue.checkFile(source)
        let raw = Photo.rawTypes.contains(source.pathExtension.lowercased())
        let image: CIImage?
        if raw {
            image = CIRAWFilter(imageURL: source)?.outputImage
        } else {
            image = CIImage(contentsOf: source, options: [.applyOrientationProperty: true])
        }
        guard let image, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw FileIssue("系统无法解码此照片，可选择导出原件。")
        }
        // Pixel orientation has already been applied. Avoid a second rotation in other viewers.
        let oriented = image.settingProperties([:])
        if png {
            try context.writePNGRepresentation(of: oriented, to: target,
                                               format: raw ? .RGBA16 : .RGBA8, colorSpace: space)
        } else {
            try context.writeJPEGRepresentation(of: oriented, to: target, colorSpace: space,
                                                options: [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String): 0.97])
        }
    }
}
