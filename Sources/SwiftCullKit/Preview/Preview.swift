import Foundation
import ImageIO
import CoreImage

final class Preview: Sendable {
    let image: CGImage?
    let info: PhotoInfo?
    let histogram: Histogram?

    // Core Animation waits for non-native ICC conversions when a new card first
    // reaches the screen. Prepare just the nearby cards, never the disk cache.
    private static let context = CIContext(options: [.cacheIntermediates: false])
    private let preparedCard: CGImage?
    var cardImage: CGImage? { preparedCard ?? image }

    private init(source: Preview, card: CGImage) {
        image = source.image
        info = source.info
        histogram = source.histogram
        preparedCard = card
    }

    /// Used for PhotoKit thumbnails and for lightweight placeholders.
    init(image: CGImage? = nil, info: PhotoInfo? = nil, histogram: Histogram? = nil) {
        preparedCard = nil
        self.image = image
        self.info = info
        self.histogram = histogram
    }

    func preparingCard(pixelLimit: Int? = nil) -> Preview {
        guard !Task.isCancelled, preparedCard == nil, let image, image.bitsPerComponent == 8,
              let space = image.colorSpace, space.model == .rgb,
              let display = CGColorSpace(name: CGColorSpace.displayP3) else { return self }
        let edge = max(image.width, image.height)
        let target = min(edge, max(1, pixelLimit ?? edge))
        guard target < edge || (space.name != CGColorSpace.sRGB && space.name != CGColorSpace.displayP3) else { return self }
        var input = CIImage(cgImage: image)
        if target < edge {
            let scale = CGFloat(target) / CGFloat(edge)
            input = input.transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
        }
        guard let card = Self.context.createCGImage(input, from: input.extent, format: .BGRA8,
                                                    colorSpace: space.name == CGColorSpace.sRGB ? space : display, deferred: false) else { return self }
        return Preview(source: self, card: card)
    }

    // Keep original EXIF and histogram values alongside the compressed preview.
    private struct Record: Codable {
        let jpeg: Data
        let info: PhotoInfo?
        let histogram: Histogram?
    }

    func encoded(small: Bool) -> Data? {
        guard let image else { return nil }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [
            kCGImageDestinationLossyCompressionQuality: small ? 0.85 : 0.95
        ] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try? encoder.encode(Record(jpeg: bytes as Data, info: info, histogram: histogram))
    }

    init?(record: Data) {
        preparedCard = nil
        guard let entry = try? PropertyListDecoder().decode(Record.self, from: record),
              let source = CGImageSourceCreateWithData(entry.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        self.image = image
        self.info = entry.info
        self.histogram = entry.histogram
    }

    init?(data: Data, small: Bool) {
        preparedCard = nil
        guard let source = CGImageSourceCreateWithData(data as CFData,
            [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let jpeg = CGImageSourceGetType(source) as String? == "public.jpeg"
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: small ? 220 : 2880,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: jpeg,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: !jpeg
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        self.image = image
        info = small ? nil : PhotoInfo(source: source)
        histogram = small ? nil : Histogram(image: image)
    }

    init(url: URL, small: Bool) {
        preparedCard = nil
        guard let source = CGImageSourceCreateWithURL(url as CFURL,
            [kCGImageSourceShouldCache: false] as CFDictionary) else {
            image = nil
            info = nil
            histogram = nil
            return
        }
        let jpeg = Photo.jpegTypes.contains(url.pathExtension.lowercased())
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: small ? 220 : 2880,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailFromImageAlways: jpeg,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: !jpeg
        ]
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        info = small ? nil : PhotoInfo(source: source)
        histogram = small ? nil : image.map(Histogram.init)
    }
}
