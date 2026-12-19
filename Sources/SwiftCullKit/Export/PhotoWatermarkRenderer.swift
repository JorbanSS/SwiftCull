import CoreGraphics
import CoreImage
import CoreText

enum PhotoWatermarkRenderer {
    private struct Line {
        let text: String
        let color: WatermarkColor
        let scale: CGFloat
    }

    private enum Alignment { case left, center, right }

    static func render(_ mark: Watermark, source: CIImage, context: CIContext,
                       metadata: WatermarkContext?, redact: Bool) throws -> CIImage {
        let photo = mark.photo
        let info = metadata ?? WatermarkContext()
        let extent = source.extent.integral
        guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite,
              let sourceImage = context.createCGImage(source, from: extent) else {
            throw FileIssue("无法读取照片以绘制摄影水印。")
        }
        let width = CGFloat(sourceImage.width)
        let height = CGFloat(sourceImage.height)
        let unit = min(width, height)
        let fontSize = max(12, unit * 0.038 * CGFloat(photo.fontScale))
        let primary = photo.textColor.opacity(photo.textOpacity)
        let secondary = photo.secondaryColor.opacity(photo.textOpacity)
        let left = leftLines(photo, info, primary: primary, secondary: secondary, redact: redact)
        let right = rightLines(photo, info, primary: primary, secondary: secondary, redact: redact)
        let margin = max(0, CGFloat(photo.margin))

        let layout = layout(photo: photo, width: width, height: height, fontSize: fontSize,
                            left: left, right: right, margin: margin)

        guard let bitmap = CGContext(data: nil, width: max(1, Int(layout.size.width.rounded())),
                                     height: max(1, Int(layout.size.height.rounded())),
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw FileIssue("无法创建摄影水印画布。")
        }
        bitmap.interpolationQuality = .high
        bitmap.setFillColor(photo.backgroundColor.cgColor)
        bitmap.fill(CGRect(origin: .zero, size: layout.size))

        switch photo.style {
        case .banner, .brand:
            draw(photo, image: sourceImage, in: layout.photoRect, canvas: layout.size, context: bitmap)
            drawHorizontalInfo(photo, info: info, left: left, right: right, rect: layout.textRect,
                               fontSize: fontSize, canvas: layout.size, fontName: mark.font, redact: redact, context: bitmap)
        case .matte:
            draw(photo, image: sourceImage, in: layout.photoRect, canvas: layout.size, context: bitmap)
            drawHorizontalInfo(photo, info: info, left: left, right: right, rect: layout.textRect,
                               fontSize: fontSize, canvas: layout.size, fontName: mark.font, redact: redact, context: bitmap)
        case .blur:
            drawBlurredBackground(sourceImage, in: layout.size, amount: photo.blurAmount,
                                  canvas: layout.size, context: context, into: bitmap)
            draw(photo, image: sourceImage, in: layout.photoRect, canvas: layout.size, context: bitmap)
            drawHorizontalInfo(photo, info: info, left: left, right: right, rect: layout.textRect,
                               fontSize: fontSize, canvas: layout.size, fontName: mark.font, redact: redact, context: bitmap)
        case .corner:
            draw(photo, image: sourceImage, in: layout.photoRect, canvas: layout.size, context: bitmap)
            var lines: [Line] = []
            for line in left + right {
                for part in line.text.split(separator: "\n", omittingEmptySubsequences: false) {
                    let text = String(part).trimmingCharacters(in: .whitespaces)
                    if !text.isEmpty { lines.append(Line(text: text, color: line.color, scale: line.scale * 0.88)) }
                }
            }
            let rect = CGRect(x: layout.size.width * 0.48, y: layout.size.height * max(0.04, margin * 0.8),
                              width: layout.size.width * 0.48, height: layout.size.height * 0.55)
            drawLines(lines, in: rect, alignment: .right, fontName: mark.font, fontSize: fontSize,
                      shadow: photo.shadow, context: bitmap)
        case .caption:
            let values = (left + right).map(\.text).map { $0.replacingOccurrences(of: "\n", with: " ") }
                .filter { !$0.isEmpty }
            let text = WatermarkContext.cleaned(values.joined(separator: " · "))
            let rect = CGRect(x: layout.size.width * margin, y: layout.size.height * margin * 0.45,
                              width: layout.size.width * (1 - margin * 2), height: fontSize * 2)
            drawLines([Line(text: text, color: primary, scale: 0.82)], in: rect, alignment: .left,
                      fontName: mark.font, fontSize: fontSize, shadow: photo.shadow, context: bitmap)
        case .signature:
            var lines: [Line] = []
            let custom = info.resolved(photo.fields.custom, redact: redact)
            let model = info.resolved(photo.fields.model, redact: redact)
            let main = custom.isEmpty ? model : custom
            if !main.isEmpty { lines.append(Line(text: main, color: primary, scale: 1.05)) }
            let lens = info.resolved(photo.fields.lens, redact: redact)
            if !lens.isEmpty { lines.append(Line(text: lens, color: secondary, scale: 0.78)) }
            let params = info.resolved(photo.fields.params, redact: redact)
            if !params.isEmpty { lines.append(Line(text: params, color: secondary, scale: 0.78)) }
            let textHeight = lineHeight(lines, fontSize: fontSize)
            let logo = resolvedLogo(photo, info: info)
            let logoHeight = logo == nil ? 0 : fontSize * 1.35
            let bottom = layout.size.height * max(0.04, margin * 0.9)
            let rect = CGRect(x: layout.size.width * margin, y: bottom + logoHeight,
                              width: layout.size.width * (1 - margin * 2), height: textHeight)
            if let logo {
                let logoWidth = min(layout.size.width * CGFloat(photo.logoWidth), fontSize * 5)
                let logoRect = CGRect(x: layout.size.width / 2 - logoWidth / 2, y: bottom + fontSize * 0.25,
                                      width: logoWidth, height: fontSize * 1.05)
                drawLogo(logo, in: logoRect, canvas: layout.size, context: bitmap)
            }
            drawLines(lines, in: rect, alignment: .center, fontName: mark.font, fontSize: fontSize,
                      shadow: photo.shadow, context: bitmap)
        }

        guard let output = bitmap.makeImage() else { throw FileIssue("无法生成摄影水印。") }
        return CIImage(cgImage: output)
    }

    private struct Layout {
        let size: CGSize
        let photoRect: CGRect
        let textRect: CGRect
    }

    private static func layout(photo: PhotoWatermark, width: CGFloat, height: CGFloat, fontSize: CGFloat,
                               left: [Line], right: [Line], margin: CGFloat) -> Layout {
        let lineH = max(lineHeight(left, fontSize: fontSize), lineHeight(right, fontSize: fontSize))
        let logo = photo.showBrandMark || photo.customLogo != nil
        let logoH = logo && (photo.style == .banner || photo.style == .brand) ? fontSize * 1.15 : 0
        let pad = max(fontSize * 0.75, width * 0.03)

        switch photo.style {
        case .banner, .brand:
            let band = pad * 2 + logoH + lineH
            let base = CGSize(width: width, height: height + band)
            let size = expanded(base, ratio: photo.aspect.ratio)
            let origin = CGPoint(x: (size.width - base.width) / 2, y: (size.height - base.height) / 2)
            return Layout(size: size,
                          photoRect: CGRect(x: origin.x, y: origin.y + band, width: width, height: height),
                          textRect: CGRect(x: origin.x + pad, y: origin.y + pad,
                                           width: max(1, width - pad * 2), height: max(1, band - pad * 1.5)))
        case .matte:
            let side = width * margin
            let caption = lineH > 0 ? lineH + pad * 1.1 : 0
            let base = CGSize(width: width + side * 2, height: height + side * 2 + caption)
            let size = expanded(base, ratio: photo.aspect.ratio)
            let origin = CGPoint(x: (size.width - base.width) / 2, y: (size.height - base.height) / 2)
            return Layout(size: size,
                          photoRect: CGRect(x: origin.x + side, y: origin.y + side + caption, width: width, height: height),
                          textRect: CGRect(x: origin.x + side, y: origin.y + side * 0.55,
                                           width: max(1, width),
                                           height: max(1, lineH > 0 ? caption - side * 0.55 : 0)))
        case .blur:
            let size = expanded(CGSize(width: width, height: height), ratio: photo.aspect.ratio)
            let padX = size.width * max(0.04, margin * 0.85)
            let bottom = lineH > 0 ? lineH + pad * 1.8 : size.height * max(0.03, margin * 0.7)
            let top = size.height * max(0.025, margin * 0.5)
            let available = CGRect(x: padX, y: min(size.height * 0.45, bottom),
                                   width: max(1, size.width - padX * 2),
                                   height: max(1, size.height - bottom - top))
            let fitted = aspectFit(CGSize(width: width, height: height), into: available)
            return Layout(size: size, photoRect: fitted,
                          textRect: CGRect(x: padX, y: pad * 0.55, width: available.width, height: max(1, lineH)))
        case .corner, .caption, .signature:
            let size = expanded(CGSize(width: width, height: height), ratio: photo.aspect.ratio)
            let source = aspectFit(CGSize(width: width, height: height), into: CGRect(origin: .zero, size: size))
            return Layout(size: size, photoRect: source, textRect: .zero)
        }
    }

    private static func expanded(_ size: CGSize, ratio: CGFloat?) -> CGSize {
        guard let ratio else { return size }
        let current = size.width / max(1, size.height)
        if abs(current - ratio) < 0.001 { return size }
        if current < ratio {
            return CGSize(width: size.height * ratio, height: size.height)
        }
        return CGSize(width: size.width, height: size.width / ratio)
    }

    private static func aspectFit(_ size: CGSize, into rect: CGRect) -> CGRect {
        let scale = min(rect.width / max(1, size.width), rect.height / max(1, size.height))
        let w = size.width * scale, h = size.height * scale
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private static func leftLines(_ photo: PhotoWatermark, _ info: WatermarkContext,
                                  primary: WatermarkColor, secondary: WatermarkColor, redact: Bool) -> [Line] {
        let model = info.resolved(photo.fields.model, redact: redact)
        let lens = info.resolved(photo.fields.lens, redact: redact)
        var lines: [Line] = []
        if !model.isEmpty {
            lines.append(Line(text: model, color: primary, scale: photo.style == .brand ? 1.25 : 1.1))
        }
        if !lens.isEmpty { lines.append(Line(text: lens, color: secondary, scale: 0.86)) }
        return lines
    }

    private static func rightLines(_ photo: PhotoWatermark, _ info: WatermarkContext,
                                   primary: WatermarkColor, secondary: WatermarkColor, redact: Bool) -> [Line] {
        let params = info.resolved(photo.fields.params, redact: redact)
        let custom = info.resolved(photo.fields.custom, redact: redact)
        var lines: [Line] = []
        if !params.isEmpty { lines.append(Line(text: params, color: primary.opacity(0.92), scale: 0.88)) }
        if !custom.isEmpty { lines.append(Line(text: custom, color: secondary, scale: 0.82)) }
        return lines
    }

    private static func split(_ lines: [Line]) -> [Line] {
        lines.flatMap { line in
            line.text.split(separator: "\n", omittingEmptySubsequences: false).compactMap { part in
                let text = String(part).trimmingCharacters(in: .whitespaces)
                return text.isEmpty ? nil : Line(text: text, color: line.color, scale: line.scale)
            }
        }
    }

    private static func lineHeight(_ lines: [Line], fontSize: CGFloat) -> CGFloat {
        split(lines).reduce(0) { $0 + fontSize * $1.scale * 1.3 }
    }

    private static func draw(_ photo: PhotoWatermark, image: CGImage, in rect: CGRect,
                             canvas: CGSize, context: CGContext) {
        let radius = min(rect.width, rect.height) * max(0, CGFloat(photo.cornerRadius))
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        if photo.shadow, radius > 0 {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -radius * 0.45), blur: radius * 1.6,
                              color: CGColor(gray: 0, alpha: 0.32))
            context.setFillColor(photo.backgroundColor.cgColor)
            context.addPath(path)
            context.fillPath()
            context.restoreGState()
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        context.draw(image, in: rect)
        context.restoreGState()
    }

    private static func drawHorizontalInfo(_ photo: PhotoWatermark, info: WatermarkContext,
                                           left: [Line], right: [Line], rect: CGRect,
                                           fontSize: CGFloat, canvas: CGSize, fontName: String, redact: Bool,
                                           context: CGContext) {
        let logo = resolvedLogo(photo, info: info)
        var top = rect.maxY
        if let logo {
            let height = min(fontSize * 0.95, rect.height * 0.3)
            let width = min(rect.width * CGFloat(photo.logoWidth), height * max(2, CGFloat(logo.width) / max(1, CGFloat(logo.height))))
            let logoRect = CGRect(x: rect.minX, y: top - height, width: width, height: height)
            drawLogo(logo, in: logoRect, canvas: canvas, context: context)
            top -= fontSize * 1.15
        }
        let dividerWidth: CGFloat = photo.showDivider && !left.isEmpty && !right.isEmpty ? 1.5 : 0
        let gap = max(10, fontSize * 0.25)
        let half = (rect.width - dividerWidth - gap * 2) / 2
        let leftRect = CGRect(x: rect.minX, y: rect.minY, width: max(1, half), height: max(1, top - rect.minY))
        let rightRect = CGRect(x: rect.maxX - half, y: rect.minY, width: max(1, half), height: max(1, top - rect.minY))
        if photo.showDivider && !left.isEmpty && !right.isEmpty {
            context.saveGState()
            context.setStrokeColor(photo.secondaryColor.opacity(photo.textOpacity * 0.55).cgColor)
            context.setLineWidth(dividerWidth)
            context.move(to: CGPoint(x: rect.midX, y: leftRect.minY + (leftRect.height - lineHeight(left, fontSize: fontSize)) / 2))
            context.addLine(to: CGPoint(x: rect.midX, y: leftRect.minY + (leftRect.height + lineHeight(left, fontSize: fontSize)) / 2))
            context.strokePath()
            context.restoreGState()
        }
        drawLines(left, in: leftRect, alignment: .left, fontName: fontName, fontSize: fontSize,
                  shadow: photo.shadow, context: context)
        drawLines(right, in: rightRect, alignment: .right, fontName: fontName, fontSize: fontSize,
                  shadow: photo.shadow, context: context)
    }

    private static func drawBlurredBackground(_ image: CGImage, in size: CGSize, amount: Double,
                                              canvas: CGSize, context: CIContext, into bitmap: CGContext) {
        let scale = max(size.width / CGFloat(image.width), size.height / CGFloat(image.height))
        let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
        let ci = CIImage(cgImage: image)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: (size.width - w) / 2, y: (size.height - h) / 2))
        let rect = CGRect(origin: .zero, size: size)
        let sigma = max(6, min(size.width, size.height) * max(0.01, amount))
        let blurred = ci.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: rect)
        if let backdrop = context.createCGImage(blurred, from: rect) {
            bitmap.draw(backdrop, in: rect)
        }
    }

    private static func resolvedLogo(_ photo: PhotoWatermark, info: WatermarkContext) -> CGImage? {
        if let data = photo.customLogo, let image = try? Watermark.decode(data) { return image }
        guard photo.showBrandMark else { return nil }
        let name = photo.brand == "none" ? "" : (photo.brand.isEmpty ? info.brandName : photo.brand)
        guard !name.isEmpty else { return nil }
        let width = 520, height = 120
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 76, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): photo.textColor.opacity(photo.textOpacity).cgColor
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: name.uppercased(), attributes: attributes))
        let bounds = CTLineGetBoundsWithOptions(line, [.useGlyphPathBounds])
        guard bounds.width > 0 else { return nil }
        let scale = min(1, CGFloat(width - 8) / bounds.width)
        bitmap.textPosition = CGPoint(x: 4 - bounds.minX * scale, y: (CGFloat(height) - bounds.height) / 2 - bounds.minY * scale)
        bitmap.scaleBy(x: scale, y: scale)
        CTLineDraw(line, bitmap)
        return bitmap.makeImage()
    }

    private static func drawLogo(_ logo: CGImage, in rect: CGRect, canvas: CGSize, context: CGContext) {
        let fitted = aspectFit(CGSize(width: logo.width, height: logo.height), into: rect)
        context.draw(logo, in: fitted)
    }

    private static func drawLines(_ input: [Line], in rect: CGRect, alignment: Alignment,
                                  fontName: String, fontSize: CGFloat, shadow: Bool,
                                  context: CGContext) {
        let lines = split(input)
        guard !lines.isEmpty, rect.width > 1, rect.height > 1 else { return }
        let total = lineHeight(lines, fontSize: fontSize)
        let startY = rect.midY + min(total, rect.height) / 2
        var cursor = startY
        if shadow {
            context.saveGState()
            context.setShadow(offset: CGSize(width: 0, height: -max(1, fontSize * 0.04)),
                              blur: max(2, fontSize * 0.13), color: CGColor(gray: 0, alpha: 0.62))
        }
        for line in lines {
            let requested = fontSize * line.scale
            var size = requested
            var ctLine = makeLine(line.text, fontName: fontName, size: size, color: line.color)
            var width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            if width > rect.width {
                size = max(requested * 0.62, requested * rect.width / max(1, width))
                ctLine = makeLine(line.text, fontName: fontName, size: size, color: line.color)
                width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
            }
            if width > rect.width {
                let ellipsis = makeLine("…", fontName: fontName, size: size, color: line.color)
                if let truncated = CTLineCreateTruncatedLine(ctLine, Double(rect.width), .end, ellipsis) {
                    ctLine = truncated
                    width = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                }
            }
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
            let slot = max(size * 1.3, ascent + descent + leading)
            let baseline = cursor - slot + (slot - ascent - descent) / 2 + descent
            let x: CGFloat
            switch alignment {
            case .left: x = rect.minX
            case .center: x = rect.midX - width / 2
            case .right: x = rect.maxX - width
            }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: baseline)
            CTLineDraw(ctLine, context)
            cursor -= slot
        }
        if shadow { context.restoreGState() }
    }

    private static func makeLine(_ text: String, fontName: String, size: CGFloat,
                                 color: WatermarkColor) -> CTLine {
        let name = fontName.isEmpty ? "HelveticaNeue" : fontName
        let font = CTFontCreateWithName(name as CFString, max(1, size), nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color.cgColor
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
