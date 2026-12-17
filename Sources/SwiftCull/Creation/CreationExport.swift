import AVFoundation
import ImageIO
import UniformTypeIdentifiers

enum CreationExport {
    enum Format: String, CaseIterable, Sendable {
        case png = "PNG", jpeg = "JPEG", movie = "MP4", live = "实况照片"
        var type: UTType {
            switch self {
            case .png: .png
            case .jpeg: .jpeg
            case .movie: .mpeg4Movie
            case .live: .livePhoto
            }
        }
        var animated: Bool { self == .movie || self == .live }
    }

    @concurrent
    static func writeVariants(_ project: CreationProject, format: Format, to folder: URL,
                              progress: @MainActor @Sendable (Double) -> Void) async throws {
        let fm = FileManager.default
        let temporary = folder.deletingLastPathComponent().appending(path: ".swiftcull-\(UUID())", directoryHint: .isDirectory)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temporary) }
        for (index, candidate) in project.variants().enumerated() {
            try Task.checkCancellation()
            let name = "\(index + 1)-\(candidate.grid.rawValue).\(format.type.preferredFilenameExtension ?? "png")"
            try await write(candidate, format: format, to: temporary.appending(path: name)) { fraction in
                progress((Double(index) + fraction) / 3)
            }
        }
        try Task.checkCancellation()
        try fm.moveItem(at: temporary, to: folder)
    }

    @concurrent
    static func write(_ p: CreationProject, format: Format, to destination: URL,
                      progress: @MainActor @Sendable (Double) -> Void) async throws {
        try p.validate()
        guard !p.photos.isEmpty else { throw FileIssue("请先添加照片。") }
        let path = destination.resolvingSymlinksInPath().standardizedFileURL
        guard !p.photos.contains(where: { $0.url.resolvingSymlinksInPath().standardizedFileURL == path }),
              p.music?.resolvingSymlinksInPath().standardizedFileURL != path else { throw FileIssue("请选择其他文件名，以保留原始素材。") }
        let inputs = p.kind == .postcard ? p.photos.prefix(1) : p.photos.prefix(p.photos.count)
        var assets: [StudioAsset] = []
        for (i, item) in inputs.enumerated() {
            try Task.checkCancellation()
            let featured = i == 0 && p.grid == .feature
            let scale = featured ? 1 : min(1, 2.1 * item.zoom / sqrt(Double(inputs.count)))
            let edge = Int(Double(p.resolution) * scale)
            assets.append(try autoreleasepool { try StudioAsset.read(item, edge: edge) })
            await progress(Double(i + 1) / Double(inputs.count) * (format.animated ? 0.12 : 0.8))
        }
        let renderer = WallRenderer(p, assets: assets)
        try Task.checkCancellation()
        if !format.animated {
            let image = try renderer.image(longEdge: p.resolution)
            let data = NSMutableData()
            guard let writer = CGImageDestinationCreateWithData(data, format.type.identifier as CFString, 1, nil) else { throw FileIssue("无法创建图片文件。") }
            CGImageDestinationAddImage(writer, image, [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary)
            guard CGImageDestinationFinalize(writer) else { throw FileIssue("图片编码失败。") }
            try Task.checkCancellation()
            try (data as Data).write(to: destination, options: .atomic)
        } else {
            let fm = FileManager.default
            let folder = destination.deletingLastPathComponent().appending(path: ".swiftcull-\(UUID())", directoryHint: .isDirectory)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            defer { try? fm.removeItem(at: folder) }
            let id = format == .live ? UUID().uuidString : nil
            let pair = LivePhotoExport(folder: folder, name: p.kind.rawValue)
            let silent = folder.appending(path: id == nil ? "silent.mp4" : "silent.mov")
            let mixed = folder.appending(path: id == nil ? "mixed.mp4" : "mixed.mov")
            try await movie(renderer, to: silent, id: id, progress: progress)
            if let music = p.music { try await mix(silent, music: music, to: mixed, id: id) }
            try Task.checkCancellation()
            let file = p.music == nil ? silent : mixed
            if let id {
                try pair.writeStill(renderer.image(longEdge: p.resolution), id: id)
                try fm.moveItem(at: file, to: pair.motion)
                if p.music != nil { try fm.removeItem(at: silent) }
                try await pair.validate()
                try Task.checkCancellation()
                try fm.moveItem(at: folder, to: destination)
            } else if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: file) }
            else { try fm.moveItem(at: file, to: destination) }
        }
        await progress(1)
    }

    private static func movie(_ renderer: WallRenderer, to url: URL, id: String?,
                              progress: @MainActor @Sendable (Double) -> Void) async throws {
        let p = renderer.project, size = p.dimensions(longEdge: p.resolution)
        let writer = try AVAssetWriter(outputURL: url, fileType: id == nil ? .mp4 : .mov)
        let frames = p.seconds * 24
        let marker = LivePhotoExport.marker(frames: frames)
        var metadata: AVAssetWriterInput.MetadataReceiver?
        if let id {
            writer.metadata = [LivePhotoExport.movieIdentifier(id)]
            let track = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: marker.copyFormatDescription())
            guard writer.canAdd(track) else { throw FileIssue("无法创建实况时间标记。") }
            metadata = writer.inputMetadataReceiver(for: track)
        }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: Int(size.width), AVVideoHeightKey: Int(size.height),
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Int(size.width * size.height * 5)]
        ])
        guard writer.canAdd(input) else { throw FileIssue("此设备不支持所选视频尺寸，请降低分辨率。") }
        let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
        try writer.start()
        writer.startSession(atSourceTime: .zero)
        do {
            if let metadata {
                try await metadata.append(marker)
                metadata.finish()
            }
            for i in 0..<frames {
                try Task.checkCancellation()
                let buffer = try autoreleasepool { try frame(renderer, size: size, t: min(1, Double(i) / Double(frames - (id == nil ? 1 : 2)))) }
                try await receiver.append(buffer, with: CMTime(value: Int64(i), timescale: 24))
                if i.isMultiple(of: 3) { await progress(0.12 + 0.82 * Double(i + 1) / Double(frames)) }
            }
            writer.endSession(atSourceTime: CMTime(value: Int64(frames), timescale: 24))
            receiver.finish()
            await writer.finishWriting()
        } catch {
            if writer.status == .writing { writer.cancelWriting() }
            throw error
        }
        guard writer.status == .completed else { throw writer.error ?? FileIssue("视频编码失败。") }
    }

    private static func frame(_ renderer: WallRenderer, size: CGSize, t: Double) throws -> CVReadOnlyPixelBuffer {
        let w = Int(size.width), h = Int(size.height)
        var buffer = try CVMutablePixelBuffer(.init(pixelFormatType: .init(rawValue: kCVPixelFormatType_32BGRA),
                                                    size: .init(width: w, height: h)))
        try buffer.accessUnsafeMutableRawPlaneBytes { planes in
            guard let plane = planes.first,
                  let c = CGContext(data: plane.bytes.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                    bytesPerRow: plane.properties.bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
            else { throw FileIssue("无法绘制视频帧。") }
            renderer.draw(in: c, size: size, progress: t)
        }
        return CVReadOnlyPixelBuffer(buffer)
    }

    private static func mix(_ url: URL, music: URL, to destination: URL, id: String?) async throws {
        let movie = AVURLAsset(url: url), song = AVURLAsset(url: music)
        let composition = AVMutableComposition()
        guard let video = try await movie.loadTracks(withMediaType: .video).first,
              let audio = try await song.loadTracks(withMediaType: .audio).first,
              let picture = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let sound = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw FileIssue("无法读取音轨，请更换音乐。") }
        let length = try await movie.load(.duration), range = try await audio.load(.timeRange)
        guard range.duration.seconds.isFinite, range.duration.seconds > 0 else { throw FileIssue("音乐时长无效。") }
        try picture.insertTimeRange(.init(start: .zero, duration: length), of: video, at: .zero)
        if id != nil {
            guard let marker = try await movie.loadTracks(withMediaType: .metadata).first,
                  let track = composition.addMutableTrack(withMediaType: .metadata, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw FileIssue("无法保留实况时间标记。") }
            try track.insertTimeRange(.init(start: .zero, duration: length), of: marker, at: .zero)
        }
        var cursor = CMTime.zero
        while cursor < length {
            try Task.checkCancellation()
            let part = min(range.duration, length - cursor)
            try sound.insertTimeRange(.init(start: range.start, duration: part), of: audio, at: cursor)
            cursor = cursor + part
        }
        let mix = AVMutableAudioMix()
        let params = AVMutableAudioMixInputParameters(track: sound)
        let fade = CMTime(value: 1, timescale: 2)
        params.setVolumeRamp(fromStartVolume: 1, toEndVolume: 0, timeRange: .init(start: length - fade, duration: fade))
        mix.inputParameters = [params]
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else { throw FileIssue("无法合成音轨。") }
        session.audioMix = mix
        if let id { session.metadata = [LivePhotoExport.movieIdentifier(id)] }
        try await session.export(to: destination, as: id == nil ? .mp4 : .mov)
    }
}
