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
        var skipped = 0
        var skippedFiles = 0
        var verified = 0
        var failures: [String] = []
        var failedPhotos: [Photo] = []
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

    private struct Written {
        var bytes: Int64 = 0
        var files: [URL] = []
        var skippedFiles = 0
        var verified = 0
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
                    verifyHash: Bool = false,
                    skipExisting: Bool = false,
                    sequences: [URL: Int] = [:],
                    photoLibrary: any PhotoLibraryProviding = SystemPhotoLibraryProvider.shared,
                    progress: @MainActor @Sendable (Int) -> Void = { _ in },
                    cardProgress: (@MainActor @Sendable (Int, Int64) -> Void)? = nil) async -> Report {
        var report = Report()
        if options?.redact == true && !format.supportsRedaction {
            report.failures = photos.map { "\($0.name) · 脱敏导出不包含原件，请选择转换格式。" }
            report.failedPhotos = photos
            return report
        }
        for (i, photo) in photos.enumerated() {
            if Task.isCancelled { report.cancelled = true; break }
            if photo.isPhotoLibraryAsset {
                do {
                    _ = try await photoLibrary.materialize(photo)
                } catch is CancellationError {
                    report.cancelled = true
                    break
                } catch {
                    report.failures.append("\(photo.name) · \(error.localizedDescription)")
                    report.failedPhotos.append(photo)
                    await progress(i + 1)
                    continue
                }
            }
            let outputs = outputs(for: photo, format: format, transform: transforms[photo.id.path] ?? PhotoTransform(), recompress: options != nil)
            if format.requiresRaw && photo.rawSource == nil { report.missingRaw += 1 }
            if !outputs.isEmpty {
                do {
                    let originalStem = photo.preview.deletingPathExtension().lastPathComponent
                    let sequence = sequences[photo.id] ?? (i + 1)
                    let stem: String
                    if naming.enabled {
                        let fallbackDate = try? photo.preview.resourceValues(forKeys: [.contentModificationDateKey])
                            .contentModificationDate
                        let metadata = FileNaming.Metadata(capture: captures[photo.id] ?? captures[photo.preview],
                                                           fallbackDate: fallbackDate)
                        stem = naming.stem(original: originalStem, metadata: metadata, sequence: sequence)
                    } else {
                        stem = originalStem
                    }
                    let capture = captures[photo.id] ?? captures[photo.preview]
                    let metadata = capture.map { WatermarkContext(capture: $0, filename: photo.name) }
                    let written: Written = try autoreleasepool {
                        try write(outputs, stem: stem, to: destination,
                                  options: options ?? .init(quality: 92), cardCopy: cardProgress != nil,
                                  verifyHash: verifyHash, skipExisting: skipExisting, metadata: metadata)
                    }
                    report.bytes += written.bytes
                    report.created.append(contentsOf: written.files)
                    report.files += written.files.count
                    report.skippedFiles += written.skippedFiles
                    report.verified += written.verified
                    if written.files.isEmpty && written.skippedFiles > 0 {
                        report.skipped += 1
                    } else {
                        report.completedIDs.append(photo.id)
                        report.completed += 1
                        if report.completedPhotos.count < 4096 { report.completedPhotos.append(photo) }
                        report.sourceBytes += photo.files.reduce(Int64(0)) { total, file in
                            total + Int64((try? URL(filePath: file.path, directoryHint: .notDirectory)
                                .resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                        }
                    }
                } catch is CancellationError {
                    report.cancelled = true
                    break
                } catch {
                    report.failures.append("\(photo.name) · \(error.localizedDescription)")
                    report.failedPhotos.append(photo)
                }
            }
            await cardProgress?(i + 1, report.bytes)
            await progress(i + 1)
            if Task.isCancelled { report.cancelled = true; break }
        }
        return report
    }

    private static func candidateTargets(_ outputs: [Output], stem: String, to folder: URL,
                                         suffix: Int) -> [URL] {
        let name = suffix == 1 ? stem : "\(stem) (\(suffix))"
        return outputs.map { folder.appending(path: name + "." + $0.ext, directoryHint: .notDirectory) }
    }

    private static func write(_ outputs: [Output], stem: String, to folder: URL, options: ImageEncoder.Options,
                              cardCopy: Bool, verifyHash: Bool, skipExisting: Bool,
                              metadata: WatermarkContext? = nil) throws -> Written {
        let fm = FileManager.default
        let base = candidateTargets(outputs, stem: stem, to: folder, suffix: 1)
        var skipIndices = Set<Int>()
        var baseConflict = false
        var verifiedSkips = 0
        if skipExisting {
            for (i, output) in outputs.enumerated() {
                let target = base[i]
                guard fm.fileExists(atPath: target.path) else { continue }
                guard case .copy(let source) = output else { baseConflict = true; break }
                let sourceSize = try? source.resourceValues(forKeys: [.fileSizeKey]).fileSize
                let targetSize = try? target.resourceValues(forKeys: [.fileSizeKey]).fileSize
                guard let sourceSize, let targetSize, Int64(sourceSize) == Int64(targetSize) else {
                    baseConflict = true
                    break
                }
                if verifyHash {
                    do {
                        let sourceHash = try FileHash.sha256(source)
                        let targetHash = try FileHash.sha256(target)
                        guard sourceHash == targetHash else { baseConflict = true; break }
                        verifiedSkips += 1
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        baseConflict = true
                        break
                    }
                }
                skipIndices.insert(i)
            }
        } else if outputs.indices.contains(where: { fm.fileExists(atPath: base[$0].path) }) {
            baseConflict = true
        }

        var targets = base
        if baseConflict {
            skipIndices.removeAll()
            verifiedSkips = 0
            var suffix = 2
            while candidateTargets(outputs, stem: stem, to: folder, suffix: suffix)
                .contains(where: { fm.fileExists(atPath: $0.path) }) {
                suffix += 1
            }
            targets = candidateTargets(outputs, stem: stem, to: folder, suffix: suffix)
        }

        var written = Written()
        written.skippedFiles = skipIndices.count
        written.verified = verifiedSkips
        let remaining = outputs.indices.filter { !skipIndices.contains($0) }
        if remaining.isEmpty { return written }

        let staging = folder.appending(path: ".SwiftCull-export-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }

        var staged: [(temp: URL, target: URL)] = []
        var verifiedNew = 0
        for (slot, i) in remaining.enumerated() {
            try Task.checkCancellation()
            let output = outputs[i]
            let file = staging.appending(path: "\(slot).\(output.ext)")
            switch output {
            case .copy(let source):
                var lastError: Error?
                for attempt in 1...2 {
                    do {
                        try Task.checkCancellation()
                        if fm.fileExists(atPath: file.path) { try? fm.removeItem(at: file) }
                        try copyOne(source, to: file, cardCopy: cardCopy)
                        let sourceSize = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        let destSize = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize
                        guard sourceSize != nil, sourceSize == destSize else {
                            throw FileIssue("拷贝失败，请检查设备和剩余空间。")
                        }
                        if verifyHash {
                            let sourceHash = try FileHash.sha256(source)
                            let destHash = try FileHash.sha256(file)
                            guard sourceHash == destHash else {
                                throw FileIssue("哈希校验失败：\(source.lastPathComponent)")
                            }
                            verifiedNew += 1
                        }
                        lastError = nil
                        break
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        lastError = error
                        if attempt == 2 { throw error }
                    }
                }
                if let lastError { throw lastError }
            case .render(let source, let format, let transform):
                let image = try ImageEncoder.load(source, transform: transform)
                let raw = Photo.rawTypes.contains(source.pathExtension.lowercased())
                let result = try ImageEncoder.encode(image, format: format, raw: raw, options: options,
                                                 original: source, metadata: metadata)
                try result.data.write(to: file)
            }
            staged.append((file, targets[i]))
        }
        try Task.checkCancellation()
        let bytes = try staged.reduce(Int64.zero) { total, item in
            total + Int64(try item.temp.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
        }
        var committed: [URL] = []
        do {
            for item in staged {
                try Task.checkCancellation()
                // Use exclusive creation even if another program wrote the destination after preflight.
                try fm.moveItem(at: item.temp, to: item.target)
                committed.append(item.target)
            }
        } catch {
            for (file, item) in zip(committed, staged) { try? fm.moveItem(at: file, to: item.temp) }
            throw error
        }
        written.bytes = bytes
        written.files = committed
        written.verified += verifiedNew
        return written
    }

    private static func copyOne(_ source: URL, to file: URL, cardCopy: Bool) throws {
        try FileIssue.checkFile(source)
        if cardCopy {
            let task = Process()
            task.executableURL = URL(filePath: "/bin/cp")
            task.arguments = ["-p", source.path, file.path]
            task.qualityOfService = .utility
            task.standardOutput = FileHandle.nullDevice
            task.standardError = FileHandle.nullDevice
            try task.run()
            task.waitUntilExit()
            guard task.terminationStatus == 0 else {
                throw FileIssue("拷贝失败，请检查设备和剩余空间。")
            }
        } else {
            try FileManager.default.copyItem(at: source, to: file)
        }
    }
}
