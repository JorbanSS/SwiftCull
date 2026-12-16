import ImageIO
import CoreImage
import Foundation

enum PhotoExporter {
    enum Format: String, CaseIterable, Sendable {
        case originals = "全部原件"
        case raw = "RAW"
        case heic = "HEIC"
        case tiff = "TIFF"
        case png = "PNG"
        case rawPNG = "RAW + PNG"
        case jpeg = "JPEG"
        case rawJPEG = "RAW + JPEG"

        var supportsRedaction: Bool { converts && !requiresRaw }
        var lossy: Bool { self == .jpeg || self == .rawJPEG || self == .heic }
        var converts: Bool { self != .raw && self != .originals }
        var requiresRaw: Bool { self == .raw || self == .rawPNG || self == .rawJPEG }
    }

    struct Report: Sendable {
        var completed = 0
        var files = 0
        var bytes: Int64 = 0
        /// Total size of the source files (JPEG + RAW) for photos that completed.
        var sourceBytes: Int64 = 0
        var missingRaw = 0
        var failures: [String] = []
        var created: [URL] = []
        var completedPhotos: [Photo] = []
        var completedIDs: [URL] = []
        var cancelled = false
    }

    private enum Output {
        case copy(URL)
        case render(URL, Format, PhotoTransform)
        var ext: String {
            switch self {
            case .copy(let file): file.pathExtension
            case .render(_, let format, _):
                switch format {
                case .heic: "heic"
                case .tiff: "tiff"
                case .png, .rawPNG: "png"
                default: "jpg"
                }
            }
        }
    }

    private static func outputs(for photo: Photo, format: Format, transform: PhotoTransform, recompress: Bool) -> [Output] {
        if format == .originals { return photo.files.map(Output.copy) }
        var parts: [Output] = []
        if format.requiresRaw, let raw = photo.rawSource { parts.append(.copy(raw)) }
        if format.converts {
            if !recompress && (format == .jpeg || format == .rawJPEG) && photo.hasJPEG && transform == PhotoTransform() {
                parts.append(.copy(photo.preview))
            } else {
                parts.append(.render(photo.preview, format, transform))
            }
        }
        return parts
    }

    @concurrent
    static func run(_ photos: [Photo], format: Format, destination: URL,
                    transforms: [String: PhotoTransform] = [:],
                    options: ImageEncoder.Options? = nil,
                    naming: FileNaming = FileNaming(),
                    captures: [URL: PhotoFilter.Capture] = [:],
                    progress: @MainActor @Sendable (Int) -> Void = { _ in },
                    cardProgress: (@MainActor @Sendable (Int, Int64) -> Void)? = nil) async -> Report {
        var report = Report()
        if options?.redact == true && !format.supportsRedaction {
            report.failures = photos.map { "\($0.name) · 脱敏导出不包含原件，请选择转换格式。" }
            return report
        }
        for (i, photo) in photos.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            let outputs = outputs(for: photo, format: format, transform: transforms[photo.id.path] ?? PhotoTransform(), recompress: options != nil)
            if format.requiresRaw && photo.rawSource == nil { report.missingRaw += 1 }
            if !outputs.isEmpty {
                do {
                    let originalStem = photo.preview.deletingPathExtension().lastPathComponent
                    let stem: String
                    if naming.enabled {
                        let fallbackDate = try? photo.preview.resourceValues(forKeys: [.contentModificationDateKey])
                            .contentModificationDate
                        let metadata = FileNaming.Metadata(capture: captures[photo.id] ?? captures[photo.preview],
                                                           fallbackDate: fallbackDate)
                        stem = naming.stem(original: originalStem, metadata: metadata, sequence: i + 1)
                    } else {
                        stem = originalStem
                    }
                    let written: (bytes: Int64, files: [URL]) = try autoreleasepool {
                        try write(outputs, stem: stem, to: destination,
                                  options: options ?? .init(quality: 92), cardCopy: cardProgress != nil)
                    }
                    report.bytes += written.bytes
                    report.created.append(contentsOf: written.files)
                    report.completedIDs.append(photo.id)
                    report.completed += 1
                    report.files += outputs.count
                    if report.completedPhotos.count < 4096 { report.completedPhotos.append(photo) }
                    report.sourceBytes += photo.files.reduce(Int64(0)) { total, file in
                        total + Int64((try? URL(filePath: file.path, directoryHint: .notDirectory)
                            .resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    }
                } catch is CancellationError {
                    report.cancelled = true
                    break
                } catch {
                    report.failures.append("\(photo.name) · \(error.localizedDescription)")
                }
            }
            await cardProgress?(i + 1, report.bytes)
            await progress(i + 1)
            if Task.isCancelled { report.cancelled = true; break }
        }
        return report
    }

    private static func write(_ outputs: [Output], stem: String, to folder: URL, options: ImageEncoder.Options, cardCopy: Bool) throws -> (bytes: Int64, files: [URL]) {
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
                if cardCopy {
                    let task = Process()
                    task.executableURL = URL(filePath: "/bin/cp")
                    task.arguments = ["-p", source.path, file.path]
                    task.qualityOfService = .utility
                    try task.run()
                    task.waitUntilExit()
                    guard task.terminationStatus == 0,
                          try source.resourceValues(forKeys: [.fileSizeKey]).fileSize == file.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                        throw FileIssue("拷贝失败，请检查设备和剩余空间。")
                    }
                } else { try fm.copyItem(at: source, to: file) }
            case .render(let source, let format, let transform):
                let image = try ImageEncoder.load(source, transform: transform)
                let raw = Photo.rawTypes.contains(source.pathExtension.lowercased())
                let result = try ImageEncoder.encode(image, format: format, raw: raw, options: options, original: source)
                try result.data.write(to: file)
            }
            staged.append(file)
        }
        try Task.checkCancellation()
        let bytes = try staged.reduce(Int64.zero) { total, url in
            total + Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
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
        return (bytes, committed)
    }
}
