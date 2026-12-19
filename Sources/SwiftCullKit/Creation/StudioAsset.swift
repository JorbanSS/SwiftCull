import CoreImage
import ImageIO
import Foundation

struct StudioAsset: Sendable {
    static let limit = 240
    private static let context = CIContext(options: [.cacheIntermediates: false])
    let image: CGImage
    var date: Date?
    var camera = ""
    var lens = ""
    var focal = ""
    var settings = ""
    var place = ""
    var colors: [Int] = []
    private(set) var ratio: Double
    var color: Int { colors[colors.count / 2] }
    var brightness: Int { ((color >> 16) * 3 + ((color >> 8) & 255) * 6 + (color & 255)) / 10 }
    var warmth: Int { (color >> 16) - (color & 255) }

    init(_ image: CGImage) {
        self.image = image
        ratio = Double(image.width) / Double(image.height)
        var pixels = [UInt8](repeating: 0, count: 20)
        pixels.withUnsafeMutableBytes { bytes in
            let c = CGContext(data: bytes.baseAddress, width: 5, height: 1, bitsPerComponent: 8, bytesPerRow: 20,
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            c?.interpolationQuality = .high
            c?.draw(image, in: CGRect(x: 0, y: 0, width: 5, height: 1))
        }
        colors = stride(from: 0, to: 20, by: 4).map { Int(pixels[$0]) << 16 | Int(pixels[$0+1]) << 8 | Int(pixels[$0+2]) }
    }

    static func read(_ photo: WallPhoto, edge: Int) throws -> Self {
        let url = photo.url
        guard url.isFileURL, let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: edge
              ] as CFDictionary) else { throw FileIssue("无法读取 \(url.lastPathComponent)，请检查原图是否仍在原位置。") }
        let oriented = CIImage(cgImage: thumbnail).oriented(photo.transform.orientation)
        let rendered = photo.transform.orientation == .up ? thumbnail : context.createCGImage(oriented, from: oriented.extent)
        var asset = StudioAsset(rendered ?? thumbnail)
        let info = PhotoInfo(source: source)
        asset.camera = info.camera
        asset.focal = info.focal == "—" ? "" : info.focal
        asset.lens = info.lens
        asset.place = info.embeddedAddress?.formatted ?? ""
        asset.settings = info.overlayParameters
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any]
        // Keep row breaks identical when a thumbnail is rounded to a different pixel size.
        if let w = props?["PixelWidth"] as? Int, let h = props?["PixelHeight"] as? Int, min(w, h) > 0 {
            let rotated = (props?["Orientation"] as? Int ?? 1) >= 5
            let swapped = rotated != (photo.transform.orientation.rawValue >= 5)
            asset.ratio = swapped ? Double(h) / Double(w) : Double(w) / Double(h)
        }
        let exif = props?["{Exif}"] as? [String: Any]
        let tiff = props?["{TIFF}"] as? [String: Any]
        if let text = exif?["DateTimeOriginal"] as? String ?? tiff?["DateTime"] as? String {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
            asset.date = formatter.date(from: text)
        }
        if asset.date == nil { asset.date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        return asset
    }

    func tinted(_ tone: CreationProject.Tone, amount: Double) -> Self {
        guard tone != .natural, amount > 0 else { return self }
        let input = CIImage(cgImage: image)
        let output: CIImage
        switch tone {
        case .mono, .faded:
            output = input.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - amount * (tone == .mono ? 1 : 0.65)])
        case .amber:
            output = input.applyingFilter("CISepiaTone", parameters: [kCIInputIntensityKey: amount])
        default:
            let warm = tone == .film
            output = input.applyingFilter("CIColorControls", parameters: [kCIInputContrastKey: 1 - amount * 0.09,
                kCIInputSaturationKey: 1 - amount * 0.2]).applyingFilter("CITemperatureAndTint", parameters: [
                    "inputNeutral": CIVector(x: 6500 + (warm ? 2100 : -1800) * amount, y: 0),
                    "inputTargetNeutral": CIVector(x: 6500, y: 0)])
        }
        guard let result = Self.context.createCGImage(output, from: output.extent) else { return self }
        return StudioAsset(result)
    }
}

/// Locally drawn sample prints for a new, empty studio. They never enter a project.
enum StudioSamples {
    static let images: [StudioAsset] = (0..<18).compactMap { i in
        let palettes = [[0x263c59,0xe4b69b,0x24394c], [0x54718a,0xffead0,0x123f4b], [0xb37d69,0xffdcab,0x713c33],
                        [0x284b61,0xb3d8d2,0x10343b], [0x79718c,0xf4c8bd,0x423955], [0x94a8a8,0xf8eddd,0x394444]]
        let p = palettes[(i * 5 + i / 5) % palettes.count]
        let w = 640, h = 440
        guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
              let gradient = CGGradient(colorsSpace: nil, colors: [CGColor.studio(p[0]), .studio(p[1])] as CFArray, locations: nil)
        else { return nil }
        c.drawLinearGradient(gradient, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 120), options: .drawsAfterEndLocation)
        let x = 180 + (i * 163) % 330
        c.setFillColor(.studio(0xfff4de, alpha: 0.94))
        if i.isMultiple(of: 3) { c.fillEllipse(in: CGRect(x: x, y: 228 + i * 31 % 104, width: 48, height: 48)) }
        var seed = UInt64(i + 1)
        func noise() -> Double {
            seed = seed &* 6364136223846793005 &+ 1
            return Double(seed >> 32) / Double(UInt32.max) - 0.5
        }
        for j in 0..<7 {
            let phase = Double(j * 13 + i * 7)
            var rough = 0.0
            c.move(to: .zero)
            for n in 0...w {
                rough = 0.96 * rough + noise() * (i % 3 == 1 ? 0.25 : 3.8)
                let x = Double(n)
                let y = Double(218 - j * 28) + 45 * sin(x / 142 + phase) + 17 * cos(x / 48 + phase) + rough
                c.addLine(to: CGPoint(x: x, y: y))
            }
            c.addLine(to: CGPoint(x: w, y: 0))
            c.setFillColor(.studio(p[2], alpha: Double(j + 1) / 8))
            c.fillPath()
        }
        if let bytes = c.data?.assumingMemoryBound(to: UInt8.self) {
            for pixel in 0..<(w * h) {
                let grain = Int(noise() * 12)
                for k in 0..<3 { bytes[pixel * 4 + k] = UInt8(clamping: Int(bytes[pixel * 4 + k]) + grain) }
            }
        }
        return c.makeImage().map(StudioAsset.init)
    }
}
