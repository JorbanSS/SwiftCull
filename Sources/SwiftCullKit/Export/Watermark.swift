import CoreImage
import CoreText
import ImageIO
import UniformTypeIdentifiers

struct Watermark: Codable, Equatable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case off = "关闭", text = "文字", png = "图片", photo = "摄影信息" }
    enum Ink: String, Codable, CaseIterable, Sendable { case auto = "自动", black = "黑色", white = "白色" }
    var kind = Kind.off
    var text = ""
    var font = "HelveticaNeue"
    var ink = Ink.auto
    var shadow = false
    var png: Data?
    var position = 8
    var width = 20.0
    var photo = PhotoWatermark()

    static let minWidth = 1.0
    static let maxWidth = 50.0

    static func sliderPosition(for width: Double) -> Double {
        let value = min(maxWidth, max(minWidth, width))
        return log(value / minWidth) / log(maxWidth / minWidth)
    }

    static func width(forSliderPosition position: Double) -> Double {
        let value = min(1, max(0, position))
        return minWidth * pow(maxWidth / minWidth, value)
    }

    var valid: Bool {
        switch kind {
        case .off: true
        case .text: !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .png: png != nil
        case .photo: true
        }
    }

    static func decode(_ data: Data?) throws -> CGImage {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) == UTType.png.identifier as CFString,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw FileIssue("请选择有效的 PNG 图片。") }
        return image
    }

    func frame(in bounds: CGRect, aspect: CGFloat) -> CGRect {
        let margin = min(bounds.width, bounds.height) * 0.03
        let area = bounds.insetBy(dx: margin, dy: margin)
        let percent = min(Self.maxWidth, max(Self.minWidth, width))
        let w = min(bounds.width * percent / 100, area.height * aspect)
        let h = w / aspect
        return CGRect(x: area.minX + (area.width - w) * CGFloat(position % 3) / 2,
                      y: area.maxY - h - (area.height - h) * CGFloat(position / 3) / 2,
                      width: w, height: h)
    }

    func applying(to image: CIImage, context: CIContext, metadata: WatermarkContext? = nil,
                  redact: Bool = false) throws -> CIImage {
        guard kind != .off, valid else { return image }
        if kind == .photo {
            return try PhotoWatermarkRenderer.render(self, source: image, context: context,
                                                     metadata: metadata, redact: redact)
        }
        let layer: CIImage
        if kind == .png {
            let logo = CIImage(cgImage: try Self.decode(png))
            let rect = frame(in: image.extent, aspect: logo.extent.width / logo.extent.height)
            let scale = rect.width / logo.extent.width
            layer = logo.transformed(by: CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: scale, y: scale))
        } else {
            layer = try lettering(on: image, context: context)
        }
        return layer.composited(over: image).cropped(to: image.extent)
    }

    private func lettering(on image: CIImage, context: CIContext) throws -> CIImage {
        let typeface = CTFontCreateWithName(font as CFString, 100, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): typeface,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        guard bounds.width > 0, bounds.height > 0 else { throw FileIssue("无法绘制水印文字。") }
        let rect = frame(in: image.extent, aspect: bounds.width / bounds.height)
        let white = ink == .white || (ink == .auto && Self.isDark(image, in: rect, context: context))
        let padding = shadow ? max(2, min(rect.height * 0.16, min(image.extent.width, image.extent.height) * 0.025)) : 1
        guard let cg = CGContext(data: nil, width: Int(ceil(rect.width + padding * 2)),
                                 height: Int(ceil(rect.height + padding * 2)), bitsPerComponent: 8, bytesPerRow: 0,
                                 space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw FileIssue("无法创建文字水印。") }
        if shadow {
            cg.setShadow(offset: CGSize(width: 0, height: -padding / 4), blur: padding / 2,
                         color: CGColor(gray: white ? 0 : 1, alpha: 0.85))
        }
        cg.setFillColor(gray: white ? 1 : 0, alpha: 1)
        cg.translateBy(x: padding, y: padding)
        let scale = rect.width / bounds.width
        cg.scaleBy(x: scale, y: scale)
        cg.textPosition = CGPoint(x: -bounds.minX, y: -bounds.minY)
        CTLineDraw(line, cg)
        guard let glyphs = cg.makeImage() else { throw FileIssue("无法生成文字水印。") }
        return CIImage(cgImage: glyphs).transformed(by: CGAffineTransform(translationX: rect.minX - padding, y: rect.minY - padding))
    }

    private static func isDark(_ image: CIImage, in rect: CGRect, context: CIContext) -> Bool {
        let average = image.applyingFilter("CIAreaAverage", parameters: [kCIInputExtentKey: CIVector(cgRect: rect)])
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(average, toBitmap: &rgba, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let brightness = 0.2126 * Double(rgba[0]) + 0.7152 * Double(rgba[1]) + 0.0722 * Double(rgba[2])
        return brightness + Double(255 - rgba[3]) < 128
    }
}
