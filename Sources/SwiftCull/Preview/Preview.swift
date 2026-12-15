import Foundation
import ImageIO

final class Preview: Sendable {
    let image: CGImage?
    let info: PhotoInfo?
    let histogram: Histogram?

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
        guard let entry = try? PropertyListDecoder().decode(Record.self, from: record),
              let source = CGImageSourceCreateWithData(entry.jpeg as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0,
                  [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete else { return nil }
        self.image = image
        self.info = entry.info
        self.histogram = entry.histogram
    }

    init(url: URL, small: Bool) {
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
            kCGImageSourceCreateThumbnailFromImageAlways: jpeg && !small,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: !jpeg || small
        ]
        image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        info = small ? nil : PhotoInfo(source: source)
        histogram = small ? nil : image.map(Histogram.init)
    }
}
