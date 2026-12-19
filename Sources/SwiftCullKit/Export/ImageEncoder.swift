import CoreImage
import ImageIO

enum ImageEncoder {
    struct Options: Equatable, Sendable {
        var quality = 92
        var limitKB: Int?
        var watermark = Watermark()
        var redact = false
    }

    struct Comparison: Sendable {
        let before: CGImage
        let after: CGImage
        let bytes: Int
        let quality: Int?
    }

    private static let context = CIContext(options: [.cacheIntermediates: false])
    private static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func load(_ source: URL, transform: PhotoTransform) throws -> CIImage {
        try FileIssue.checkFile(source)
        let image = Photo.rawTypes.contains(source.pathExtension.lowercased())
            ? CIRAWFilter(imageURL: source)?.outputImage
            : CIImage(contentsOf: source, options: [.applyOrientationProperty: true])
        guard let image else { throw FileIssue("系统无法解码照片，可选择导出原件。") }
        return image.oriented(transform.orientation).settingProperties([:])
    }

    static func safeProperties(_ url: URL) -> [String: Any] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any],
              let exif = properties[kCGImagePropertyExifDictionary as String] as? [String: Any] else { return [:] }
        let allowed: Set<String> = ["LensModel", "LensMake", "LensSpecification", "FocalLength", "FocalLenIn35mmFilm",
                                    "ExposureTime", "FNumber", "ISOSpeedRatings", "ExposureBiasValue", "ExposureProgram",
                                    "ExposureMode", "ShutterSpeedValue", "ApertureValue", "MaxApertureValue", "MeteringMode"]
        return [kCGImagePropertyExifDictionary as String: exif.filter { allowed.contains($0.key) }]
    }

    static func encode(_ source: CIImage, format: PhotoExporter.Format, raw: Bool,
                       options: Options, original: URL? = nil,
                       metadata: WatermarkContext? = nil) throws -> (data: Data, quality: Int?) {
        try Task.checkCancellation()
        let rendered = try options.watermark.applying(to: source, context: context, metadata: metadata, redact: options.redact)
        let image = options.redact ? rendered.settingProperties(original.map(safeProperties) ?? [:]) : rendered
        func pass(_ quality: Int) throws -> Data {
            try Task.checkCancellation()
            let settings = [CIImageRepresentationOption(rawValue: kCGImageDestinationLossyCompressionQuality as String):
                            Double(quality) / 100]
            let data: Data? = autoreleasepool {
                switch format {
                case .png, .rawPNG:
                    return context.pngRepresentation(of: image, format: raw ? .RGBA16 : .RGBA8, colorSpace: space)
                case .tiff:
                    return context.tiffRepresentation(of: image, format: .RGBA16, colorSpace: space)
                case .heic:
                    return context.heifRepresentation(of: image, format: .RGBA8, colorSpace: space, options: settings)
                case .jpeg, .rawJPEG:
                    let opaque = image.composited(over: CIImage(color: .white).cropped(to: image.extent))
                    return context.jpegRepresentation(of: opaque, colorSpace: space, options: settings)
                default: return nil
                }
            }
            guard let data else { throw FileIssue("无法编码为\(format.rawValue)，请更换格式。") }
            return data
        }
        guard format.lossy else { return (try pass(100), nil) }
        guard let kb = options.limitKB else { return (try pass(options.quality), options.quality) }
        let limit = max(1, min(kb, 1_000_000)) * 1000
        var low = 1, high = 100
        var best: (Data, Int)?
        while low <= high {
            let q = (low + high) / 2
            let data = try pass(q)
            if data.count <= limit {
                best = (data, q)
                low = q + 1
            } else {
                high = q - 1
            }
        }
        guard let best else { throw FileIssue("保持分辨率时无法压到 \(kb) KB，请提高大小上限。") }
        return best
    }

    @concurrent
    static func compare(_ photo: Photo, transform: PhotoTransform, format: PhotoExporter.Format,
                        options: Options, metadata: WatermarkContext? = nil) async throws -> Comparison {
        try autoreleasepool {
            let image = try load(photo.preview, transform: transform)
            let result = try encode(image, format: format, raw: !photo.hasJPEG && photo.rawSource != nil, options: options, original: photo.preview, metadata: metadata)
            try Task.checkCancellation()
            guard let source = CGImageSourceCreateWithData(result.data as CFData, nil),
                  let after = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
                  let before = context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space)
            else { throw FileIssue("无法生成对比预览。") }
            return Comparison(before: before, after: after, bytes: result.data.count, quality: result.quality)
        }
    }
}
