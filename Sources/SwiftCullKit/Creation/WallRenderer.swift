import Foundation
import CoreGraphics
import CoreText

/// One renderer for editor stills, scrubbing, full-resolution images and video frames.
struct WallRenderer {
    let project: CreationProject
    let layout: WallLayout
    let photos: [CGImage]
    let monochrome: [CGImage]
    let swatches: [Int]
    let footerText: String
    let timeRanks: [Double]
    private let ramp: CGGradient?

    init(_ p: CreationProject, assets: [StudioAsset]) {
        project = p
        layout = WallLayout(p, assets: assets)
        photos = assets.map { $0.tinted(p.tone, amount: p.intensity / 100).image }
        monochrome = p.kind == .year && p.layout == .spotlight ? assets.map { $0.tinted(.mono, amount: 1).image } : []
        let stops = p.material == .foil && p.layout != .inside
            ? [p.colors[2], 0xffffff, p.colors[1], p.colors[2], p.colors[0], 0xffffff, p.colors[1]] : p.colors
        ramp = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: stops.map { CGColor.studio($0) } as CFArray, locations: nil)
        let ordered = assets.indices.sorted { (assets[$0].date ?? .distantPast) < (assets[$1].date ?? .distantPast) }
        var ranks = Array(repeating: 0.0, count: assets.count)
        for (rank, id) in ordered.enumerated() { ranks[id] = Double(rank) / Double(max(1, assets.count - 1)) }
        timeRanks = ranks
        if p.kind == .postcard, let a = assets.first {
            swatches = a.colors
            footerText = [a.camera, a.settings.isEmpty ? a.focal : a.settings].filter { !$0.isEmpty }.joined(separator: "   ·   ")
        } else {
            let colors = assets.sorted { $0.brightness < $1.brightness }.map(\.color)
            swatches = colors.isEmpty ? [] : (0..<5).map { colors[(colors.count - 1) * $0 / 4] }
            let days = Set(assets.compactMap { $0.date.map { Calendar.current.startOfDay(for: $0) } })
            let places = Set(assets.map(\.place).filter { !$0.isEmpty })
            footerText = ["\(assets.count) 张照片", days.isEmpty ? "" : "\(days.count) 天", places.isEmpty ? "" : "\(places.count) 处地点"].filter { !$0.isEmpty }.joined(separator: "    ·    ")
        }
    }

    func image(longEdge: Int, progress: Double = 1) throws -> CGImage {
        let size = project.dimensions(longEdge: longEdge)
        guard let c = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw FileIssue("无法创建画布，请降低输出尺寸。") }
        draw(in: c, size: size, progress: progress)
        guard let image = c.makeImage() else { throw FileIssue("无法生成图片。") }
        return image
    }

    func draw(in c: CGContext, size: CGSize, progress: Double) {
        let p = project, canvas = layout.canvas
        let t = min(1, max(0, progress))
        c.saveGState()
        defer { c.restoreGState() }
        c.scaleBy(x: size.width / canvas.width, y: size.height / canvas.height)
        c.interpolationQuality = .high
        c.setFillColor(.studio(p.paper))
        c.fill(canvas)
        if p.kind == .year && p.layout == .inside {
            if p.backdrop == .gradient, let ramp {
                c.drawLinearGradient(ramp, start: CGPoint(x: 0, y: canvas.height),
                                     end: CGPoint(x: p.horizontal ? canvas.width : 0, y: p.horizontal ? canvas.height : 0), options: [])
            } else if p.backdrop == .photo, let image = photos.first {
                let scale = max(canvas.width / Double(image.width), canvas.height / Double(image.height))
                let w = Double(image.width) * scale, h = Double(image.height) * scale
                c.draw(image, in: CGRect(x: canvas.midX - w/2, y: canvas.midY - h/2, width: w, height: h))
                c.setFillColor(.studio(0x080c12, alpha: 0.63)); c.fill(canvas)
            }
        }
        if t < 1 && p.motion == .pull { scale(c, around: canvas, by: 1 + 0.28 * pow(1 - t, 2)) }
        c.saveGState()
        c.clip(to: layout.area)
        if t < 1 && p.motion == .curtain { c.clip(to: layout.area.insetBy(dx: layout.area.width * 0.5 * (1 - ease(t / 0.85)), dy: 0)) }
        for tile in layout.tiles { draw(tile, in: c, time: t, images: monochrome.isEmpty ? photos : monochrome) }
        if p.kind == .year {
            let path = layout.title, rect = path.boundingBox
            c.saveGState()
            let opacity = p.motion == .reveal ? ease((t - 0.18) / 0.64) : ease((t - 0.47) / 0.43)
            let filled = p.layout == .outside || p.layout == .overlay
            if !filled {
                c.addPath(path)
                c.clip()
                if p.layout == .dual { c.setFillColor(.studio(p.paper)); c.fill(rect) }
                for tile in layout.inner { draw(tile, in: c, time: t, images: photos) }
            } else if let ramp {
                if p.layout == .overlay || layout.usesOverlay {
                    c.setFillColor(.studio(0x070c14, alpha: 0.21 * opacity))
                    c.fill(layout.area)
                }
                c.setAlpha(opacity * (p.material == .glass ? 0.44 : 1))
                c.addPath(path)
                c.clip()
                if t < 1 && p.motion == .reveal { c.clip(to: CGRect(x: rect.minX, y: rect.minY, width: rect.width * opacity, height: rect.height)) }
                let start = CGPoint(x: rect.minX, y: rect.maxY)
                let end = p.horizontal ? CGPoint(x: rect.maxX, y: rect.maxY) : CGPoint(x: rect.minX, y: rect.minY)
                if p.material == .liquid {
                    liquidGlass(in: c, rect: rect, tint: ramp, start: start, end: end, time: t, opacity: opacity)
                } else if p.material == .solid {
                    c.setFillColor(.studio(p.colors[0])); c.fill(rect)
                } else if p.material != .outline {
                    c.drawLinearGradient(ramp, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                }
            }
            c.restoreGState()
            let stroke = filled && p.material == .outline ? max(2, p.stroke) : filled && p.material == .glass ? max(1, p.stroke) : p.stroke
            if stroke > 0 {
                c.setLineJoin(.round)
                c.setLineWidth(stroke * canvas.width / 1000)
                c.setStrokeColor(.studio(p.colors[0], alpha: opacity))
                c.addPath(path)
                c.strokePath()
            }
        }
        c.restoreGState()
        if p.footer || p.kind == .postcard { drawFooter(in: c) }
    }

    /// Refract the mosaic through the clipped glyphs, then light the curved rim from opposite sides.
    private func liquidGlass(in c: CGContext, rect: CGRect, tint: CGGradient, start: CGPoint, end: CGPoint,
                             time: Double, opacity: Double) {
        guard opacity > 0 else { return }
        let rim = min(rect.width, rect.height) * 0.028
        c.saveGState()
        scale(c, around: rect, by: 1.065)
        c.translateBy(x: rim * 0.6, y: -rim * 0.8)
        for tile in layout.tiles where tile.rect.intersects(rect.insetBy(dx: -rim * 3, dy: -rim * 3)) {
            draw(tile, in: c, time: time, images: photos, opacity: opacity)
        }
        c.restoreGState()
        c.setAlpha(0.25 * opacity)
        c.drawLinearGradient(tint, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        c.setAlpha(opacity)
        c.setLineJoin(.round)
        for (width, offset, color) in [(2.2, 0.0, CGColor.studio(0x162336, alpha: 0.2)),
                                        (1.12, 0.34, .studio(0xffffff, alpha: 0.42)),
                                        (0.72, -0.24, .studio(0x172c46, alpha: 0.4)),
                                        (0.36, 0.0, .studio(0xffffff, alpha: 0.93))] {
            c.saveGState()
            c.translateBy(x: -rim * offset, y: rim * offset)
            c.setStrokeColor(color)
            c.setLineWidth(rim * width)
            c.addPath(layout.title)
            c.strokePath()
            c.restoreGState()
        }
        let sheen = [0.36, 0.04, 0.0, 0.26, 0.02, 0.0, 0.24].map { CGColor.studio(0xffffff, alpha: $0) }
        if let light = CGGradient(colorsSpace: nil, colors: sheen as CFArray, locations: nil) {
            let shift = (1 - time) * rect.width * 0.48
            c.drawLinearGradient(light, start: CGPoint(x: rect.minX - shift, y: rect.maxY),
                                 end: CGPoint(x: rect.maxX - shift, y: rect.minY), options: [.drawsAfterEndLocation])
        }
    }

    private func ease(_ x: Double) -> Double {
        let u = max(0, min(1, x))
        return u * u * (3 - 2 * u)
    }

    private func scale(_ c: CGContext, around rect: CGRect, by factor: Double) {
        c.translateBy(x: rect.midX, y: rect.midY)
        c.scaleBy(x: factor, y: factor)
        c.translateBy(x: -rect.midX, y: -rect.midY)
    }

    private func draw(_ tile: WallLayout.Tile, in c: CGContext, time: Double, images: [CGImage], opacity: Double = 1) {
        let rect = tile.rect, image = images[tile.index], p = project
        c.saveGState()
        defer { c.restoreGState() }
        if time < 1 {
            let x = rect.midX / layout.canvas.width, y = rect.midY / layout.canvas.height
            let distance = hypot(x - 0.5, y - 0.5) * 1.4
            let delay: Double = switch p.motion {
            case .wave, .scale: distance
            case .cascade, .flip: (x + 1 - y) / 2
            case .sweep: x
            case .time: timeRanks[tile.index]
            case .pull, .curtain, .reveal, .fade: 0
            default: tile.order
            }
            let u = ease((time - delay * 0.58) / (p.motion == .fade ? 0.86 : 0.36))
            guard u > 0 else { return }
            c.setAlpha(u * opacity)
            let v = 1 - u
            switch p.motion {
            case .gather:
                c.translateBy(x: (layout.canvas.midX - rect.midX) * v, y: (layout.canvas.midY - rect.midY) * v)
                scale(c, around: rect, by: 0.5 + u * 0.5)
            case .flip:
                c.translateBy(x: rect.midX, y: 0); c.scaleBy(x: sin(u * .pi / 2), y: 1); c.translateBy(x: -rect.midX, y: 0)
            case .spin:
                c.translateBy(x: rect.midX, y: rect.midY); c.rotate(by: v * 0.48); c.translateBy(x: -rect.midX, y: -rect.midY)
                scale(c, around: rect, by: 1 - v * 0.4)
            case .float, .cascade: c.translateBy(x: 0, y: -rect.height * v * (p.motion == .float ? 0.42 : 0.09))
            case .wave: c.translateBy(x: 0, y: sin(u * .pi) * rect.height * 0.2)
            case .scale: scale(c, around: rect, by: 0.4 + 0.6 * u)
            case .sweep: c.translateBy(x: -rect.width * v, y: 0)
            case .drift: c.translateBy(x: 0, y: (tile.index.isMultiple(of: 2) ? 1 : -1) * rect.height * v)
            default: break
            }
        }
        let radius = min(p.roundness, min(rect.width, rect.height) / 2)
        if radius > 0 { c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.clip() }
        else { c.clip(to: rect) }
        let edit = p.photos.indices.contains(tile.index) ? p.photos[tile.index] : nil
        let a = rect.width / Double(image.width), b = rect.height / Double(image.height)
        let factor = (p.fit ? min(a,b) : max(a,b)) * (edit?.zoom ?? 1)
        let w = Double(image.width) * factor, h = Double(image.height) * factor
        let dx = (edit?.x ?? 0) * abs(w - rect.width) / 2, dy = (edit?.y ?? 0) * abs(h - rect.height) / 2
        c.draw(image, in: CGRect(x: rect.midX - w / 2 + dx, y: rect.midY - h / 2 - dy, width: w, height: h))
    }

    private func drawFooter(in c: CGContext) {
        let p = project, area = layout.area
        let unit = min(layout.canvas.width, layout.canvas.height)
        let paper = p.paper
        let bright = (paper >> 16 & 255) * 3 + (paper >> 8 & 255) * 6 + (paper & 255) > 1420
        let ink = bright ? 0x202124 : 0xf5f5f5
        let card = p.kind == .postcard
        let mid = area.minY - unit * (card ? 0.11 : 0.056)
        func line(_ value: String, _ size: Double, y: Double, bold: Bool) {
            let attributes: [CFString: Any] = [kCTFontAttributeName: CTFontCreateWithName((bold ? "HelveticaNeue-Medium" : "HelveticaNeue") as CFString, size, nil),
                                              kCTForegroundColorAttributeName: CGColor.studio(ink, alpha: bold ? 1 : 0.76)]
            guard let string = CFAttributedStringCreate(nil, value as CFString, attributes as CFDictionary) else { return }
            let line = CTLineCreateWithAttributedString(string)
            let width = CTLineGetTypographicBounds(line, nil, nil, nil)
            let scale = min(1, area.width * 0.74 / max(1,width))
            c.saveGState()
            c.textMatrix = .identity
            c.translateBy(x: area.minX + unit * 0.01, y: y - size * 0.35 * scale)
            c.scaleBy(x: scale, y: scale)
            c.textPosition = .zero
            CTLineDraw(line, c)
            c.restoreGState()
        }
        let title = p.caption.isEmpty ? (p.kind == .year ? String(p.year) : p.kind.rawValue) : p.caption
        if card {
            line(title, unit * 0.05, y: mid + (footerText.isEmpty ? 0 : unit * 0.025), bold: true)
            line(footerText, unit * 0.022, y: mid - unit * 0.035, bold: false)
        } else { line(title + "      /      " + footerText, unit * 0.028, y: mid, bold: true) }
        let step = unit * 0.036
        for (i, color) in swatches.enumerated() {
            c.setFillColor(.studio(color))
            c.fillEllipse(in: CGRect(x: area.maxX - Double(5 - i) * step, y: mid - step * 0.4, width: step * 0.8, height: step * 0.8))
        }
    }
}
