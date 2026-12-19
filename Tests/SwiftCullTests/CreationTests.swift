import AVFoundation
import ImageIO
import Testing
@testable import SwiftCullKit

@Test func creationGeometryPreservesCoverage() throws {
    for count in [1, 2, 3, 8, 17, 65, 100, 240] {
        for mode in CreationProject.Grid.allCases {
            let box = CGRect(x: 3, y: 5, width: 600, height: 900)
            let rects = WallLayout.frames((0..<count).map { $0.isMultiple(of: 3) ? 1.5 : 0.6 }, in: box, grid: mode)
            #expect(rects.count == count)
            #expect(rects.allSatisfy { box.insetBy(dx: -0.001, dy: -0.001).contains($0) && !$0.isEmpty })
            #expect(abs(rects.reduce(0.0) { $0 + $1.width * $1.height } - box.width * box.height) < 0.001)
        }
    }
}

@Test func creationYearCompositions() throws {
    let assets = StudioSamples.images
    #expect(assets.count == 18)
    #expect(WallPalette.original.stops == [0xfb7099, 0xffaa7e, 0xfedc46])
    var project = CreationProject(.year)
    for layout in CreationProject.Layout.allCases {
        project.layout = layout
        for lines in CreationProject.Lines.allCases {
            project.lines = lines
            for format in CreationProject.Format.allCases {
                project.format = format
                let renderer = WallRenderer(project, assets: assets)
                let plan = renderer.layout
                #expect(plan.area.insetBy(dx: -0.01, dy: -0.01).contains(plan.title.boundingBox))
                let tiles = plan.tiles + plan.inner
                #expect(Set(tiles.map(\.index)) == Set(assets.indices))
                #expect(tiles.allSatisfy { plan.area.insetBy(dx: -0.01, dy: -0.01).contains($0.rect) })
                let image = try renderer.image(longEdge: 256)
                #expect(max(image.width, image.height) == 256)
            }
        }
    }
    project.layout = .outside
    project.repeatPhotos = true
    let plan = WallLayout(project, assets: assets)
    #expect(!plan.usesOverlay)
    #expect(plan.tiles.count == 72)
    #expect(plan.tiles.allSatisfy { !plan.title.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) })
}

@Test func creationRegionsMaterialsAndVariants() throws {
    var project = CreationProject(.year)
    let images = Array(StudioSamples.images.prefix(6))
    project.photos = images.indices.map { WallPhoto(url: URL(filePath: "/tmp/\($0).jpg")) }
    project.photos[0].zone = .inside
    project.photos[2].locked = true
    project.photos[5].zone = .outside
    project.layout = .dual
    let plan = WallLayout(project, assets: images)
    #expect(plan.inner.contains { $0.index == 0 })
    #expect(plan.tiles.contains { $0.index == 5 })
    #expect(Set(plan.tiles.map(\.index)).isDisjoint(with: Set(plan.inner.map(\.index))))
    // A click through the opening of a digit must reach the underlying photo.
    let overlap = try #require(plan.inner.first?.rect)
    var frontHit = false, backHit = false
    for y in stride(from: overlap.minY, to: overlap.maxY, by: 5) {
        for x in stride(from: overlap.minX, to: overlap.maxX, by: 5) {
            let point = CGPoint(x: x, y: y)
            guard let tile = plan.hit(point) else { continue }
            if plan.title.contains(point) { frontHit = frontHit || tile.index == plan.inner.first?.index }
            else { backHit = backHit || plan.tiles.contains { $0.index == tile.index } }
        }
    }
    #expect(frontHit && backHit)
    let variants = project.variants()
    #expect(Set(variants.map(\.grid)).count == 3)
    #expect(variants.allSatisfy { $0.photos[2] == project.photos[2] })
    project.layout = .overlay
    project.material = .liquid
    let liquid = WallRenderer(project, assets: images)
    let first = try liquid.image(longEdge: 384, progress: 0.3)
    let second = try liquid.image(longEdge: 384, progress: 0.8)
    #expect(first.dataProvider?.data != second.dataProvider?.data)
    #expect(try liquid.image(longEdge: 384, progress: 1).dataProvider?.data == WallRenderer(project, assets: images).image(longEdge: 384).dataProvider?.data)
    var renders = Set<Data>()
    for style in CreationProject.Material.allCases {
        project.material = style
        let image = try WallRenderer(project, assets: images).image(longEdge: 384)
        if let bytes = image.dataProvider?.data { renders.insert(bytes as Data) }
    }
    #expect(renders.count == CreationProject.Material.allCases.count)
}

@Test func creationAllAnimationsSettleOnPoster() throws {
    var project = CreationProject(.year)
    let assets = Array(StudioSamples.images.prefix(4))
    let poster = try WallRenderer(project, assets: assets).image(longEdge: 320)
    for effect in CreationProject.Motion.allCases {
        project.motion = effect
        let renderer = WallRenderer(project, assets: assets)
        let frame = try renderer.image(longEdge: 320, progress: 0.4)
        let end = try renderer.image(longEdge: 320, progress: 1)
        #expect(end.dataProvider?.data == poster.dataProvider?.data, "\(effect.rawValue)")
        #expect(frame.dataProvider?.data != poster.dataProvider?.data)
    }
}

@Test @MainActor func creationEditingAndHistory() throws {
    let studio = CreationStudio()
    let urls = (1...5).map { URL(filePath: "/tmp/test-\($0).jpg") }
    studio.project.photos = urls.map { WallPhoto(url: $0) }
    studio.project.photos[1].locked = true
    studio.exchange(urls[0], urls[1])
    #expect(studio.project.photos.map(\.url) == urls)
    studio.exchange(urls[0], urls[2])
    #expect(studio.project.photos.first?.url == urls[2])
    studio.undo()
    #expect(studio.project.photos.map(\.url) == urls)
    studio.redo()
    #expect(studio.project.photos.first?.url == urls[2])
    let data = try JSONEncoder().encode(studio.project)
    var restored = try JSONDecoder().decode(CreationProject.self, from: data)
    try restored.validate()
    #expect(restored == studio.project)
    restored.photos.append(WallPhoto(url: urls[0]))
    #expect(throws: FileIssue.self) { try restored.validate() }
}

@Test func creationExportsImagesAndLoopedMusic() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "SwiftCull-Studio-\(UUID())", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    var project = CreationProject(.year)
    project.resolution = 1280
    project.seconds = 3
    for (i, asset) in StudioSamples.images.prefix(5).enumerated() {
        let url = root.appending(path: "\(i).jpg")
        let file = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(file, asset.image, nil)
        #expect(CGImageDestinationFinalize(file))
        project.photos.append(WallPhoto(url: url))
    }
    let original = project.photos[0].url
    let bytes = try Data(contentsOf: original)
    await #expect(throws: FileIssue.self) { try await CreationExport.write(project, format: .jpeg, to: original) { _ in } }
    #expect(try Data(contentsOf: original) == bytes)
    for format in [CreationExport.Format.png, .jpeg] {
        let destination = root.appending(path: "wall.\(format.rawValue)")
        try await CreationExport.write(project, format: format, to: destination) { _ in }
        let image = try StudioAsset.read(WallPhoto(url: destination), edge: 1280).image
        #expect(image.width == 1280 && image.height == 720)
    }
    let variants = root.appending(path: "variants", directoryHint: .isDirectory)
    try await CreationExport.writeVariants(project, format: .png, to: variants) { _ in }
    let files = try FileManager.default.contentsOfDirectory(at: variants, includingPropertiesForKeys: nil)
    #expect(files.count == 3)
    #expect(try Set(files.map { try Data(contentsOf: $0) }).count == 3)
    #expect(CreationProject(.year).seconds == 4)
    try await checkLivePair(project, at: root.appending(path: "silent", directoryHint: .isDirectory))
    let audioURL = root.appending(path: "music.wav")
    try makeStudioAudio(at: audioURL)
    project.music = audioURL
    try await checkLivePair(project, at: root.appending(path: "withMusic", directoryHint: .isDirectory))
    let output = root.appending(path: "test.mp4")
    try await CreationExport.write(project, format: .movie, to: output) { _ in }
    let asset = AVURLAsset(url: output)
    let duration = try await asset.load(.duration)
    let video = try await asset.loadTracks(withMediaType: .video)
    let audio = try await asset.loadTracks(withMediaType: .audio)
    #expect(abs(duration.seconds - 3) < 0.05)
    #expect(video.count == 1 && audio.count == 1)
    let track = try #require(video.first)
    #expect(try await track.load(.naturalSize) == CGSize(width: 1280, height: 720))
    #expect(try await track.load(.nominalFrameRate) == 24)
    let music = try #require(audio.first)
    #expect(try await music.load(.timeRange).duration.seconds > 2.95)
}

private func checkLivePair(_ project: CreationProject, at url: URL) async throws {
    try await CreationExport.write(project, format: .live, to: url) { _ in }
    let pair = LivePhotoExport(folder: url, name: project.kind.rawValue)
    let source = try #require(CGImageSourceCreateWithURL(pair.still as CFURL, nil))
    let props = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any])
    let maker = try #require(props[kCGImagePropertyMakerAppleDictionary as String] as? [String: Any])
    let id = try #require(maker["17"] as? String)
    let movie = AVURLAsset(url: pair.motion)
    let metadata = try await movie.load(.metadata)
    let key = try #require(metadata.first { $0.identifier == .quickTimeMetadataContentIdentifier })
    let movieID = try await key.load(.stringValue)
    #expect(movieID == id)
    let tracks = try await movie.loadTracks(withMediaType: .metadata)
    let track = try #require(tracks.first)
    let reader = try AVAssetReader(asset: movie)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    let provider = reader.outputMetadataProvider(for: output)
    try reader.start()
    let group = try await provider.next()
    #expect(group?.items.first?.key as? String == "com.apple.quicktime.still-image-time")
    #expect(group?.timeRange.start == CMTime(value: Int64(project.seconds * 24 - 2), timescale: 24))
    let audio = try await movie.loadTracks(withMediaType: .audio)
    #expect(audio.isEmpty == (project.music == nil))
}

private func makeStudioAudio(at url: URL) throws {
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 22050))
    buffer.frameLength = buffer.frameCapacity
    for i in 0..<Int(buffer.frameLength) { buffer.floatChannelData?[0][i] = Float(sin(Double(i) * 0.1)) * 0.15 }
    try file.write(from: buffer)
}
