import AppKit

func color(_ rgb: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
            blue: CGFloat(rgb & 255) / 255, alpha: 1)
}

func drawIcon(in context: CGContext) {
    let tile = NSBezierPath(roundedRect: NSRect(x: 96, y: 96, width: 832, height: 832),
                            xRadius: 192, yRadius: 192)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -14), blur: 24, color: NSColor.black.withAlphaComponent(0.32).cgColor)
    NSColor.white.setFill()
    tile.fill()
    context.restoreGState()
    tile.addClip()
    NSGradient(colors: [color(0x113c79), color(0x2399d9), color(0x85eff0)])?.draw(in: tile, angle: 80)
    context.translateBy(x: 512, y: 512)
    for angle in [0.22, -0.10] {
        context.saveGState()
        context.rotate(by: angle)
        let card = NSBezierPath(roundedRect: NSRect(x: -302, y: -234, width: 604, height: 468),
                                xRadius: 76, yRadius: 76)
        context.setShadow(offset: CGSize(width: 0, height: -14), blur: 32, color: color(0x082e65).withAlphaComponent(0.42).cgColor)
        NSColor.white.withAlphaComponent(angle > 0 ? 0.68 : 1).setFill()
        card.fill()
        if angle < 0 {
            let frame = NSBezierPath(roundedRect: NSRect(x: -268, y: -200, width: 536, height: 400),
                                     xRadius: 48, yRadius: 48)
            frame.addClip()
            context.setShadow(offset: .zero, blur: 0, color: nil)
            NSGradient(colors: [color(0xffdc95), color(0xff986a), color(0xc55891)])?.draw(in: frame, angle: 106)
            color(0xfff7cc).setFill()
            NSBezierPath(ovalIn: NSRect(x: 54, y: 0, width: 132, height: 132)).fill()
            for (offset, tint) in [(0, 0x5753a7), (1, 0x163672)] {
                let path = NSBezierPath()
                path.move(to: CGPoint(x: -300, y: -230))
                let points = offset == 0 ? [(-300, -102), (-95, 88), (180, -158)] :
                    [(-300, -62), (-80, -134), (122, -14), (300, -80)]
                for (x, y) in points { path.line(to: CGPoint(x: x, y: y)) }
                path.line(to: CGPoint(x: 300, y: -230))
                path.close()
                color(tint).setFill()
                path.fill()
            }
        }
        context.restoreGState()
    }
}

for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let n = size * scale
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { fatalError() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: CGFloat(n)/1024, y: CGFloat(n)/1024)
        drawIcon(in: context.cgContext)
        NSGraphicsContext.restoreGraphicsState()
        let name = "icon_\(size)x\(size)" + (scale == 2 ? "@2x" : "") + ".png"
        try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: ".build/SwiftCull.iconset/\(name)"))
    }
}
