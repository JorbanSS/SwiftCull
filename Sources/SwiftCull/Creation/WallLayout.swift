import CoreGraphics
import CoreText
import Foundation

/// All geometry uses a bottom-left origin and a 1200-unit long edge, independent of output size.
struct WallLayout {
    struct Tile {
        var index: Int
        var rect: CGRect
        var order: Double
    }
    let canvas: CGRect
    let area: CGRect
    let title: CGPath
    var tiles: [Tile] = []
    var inner: [Tile] = []
    var usesOverlay = false

    init(_ p: CreationProject, assets: [StudioAsset]) {
        let bounds = CGRect(origin: .zero, size: p.dimensions(longEdge: 1200))
        canvas = bounds
        let short = min(bounds.width, bounds.height)
        let border = short * p.margin / 100
        let bar = p.kind == .postcard ? short * 0.19 : p.footer ? short * 0.108 : 0
        var body = bounds.insetBy(dx: border, dy: border)
        body.origin.y += bar
        body.size.height -= bar
        area = body
        let count = p.kind == .postcard ? min(assets.count, 1) : p.repeatPhotos ? max(72, assets.count) : assets.count
        let gap = p.gap * short / 800
        let digits = Self.digits(p, in: body)
        title = digits.path
        guard !assets.isEmpty else { return }
        let list = (0..<count).map { $0 % assets.count }
        func arrange(_ ids: [Int], in regions: [CGRect], grid: CreationProject.Grid) -> [Tile] {
            guard !ids.isEmpty, !regions.isEmpty else { return [] }
            var counts = Array(repeating: 1, count: regions.count)
            if ids.count > regions.count {
                for _ in regions.count..<ids.count {
                    let best = regions.indices.max { a, b in
                        regions[a].width * regions[a].height / Double(counts[a]) < regions[b].width * regions[b].height / Double(counts[b])
                    } ?? 0
                    counts[best] += 1
                }
            }
            var result: [Tile] = []
            var index = 0
            for (region, n) in zip(regions, counts) {
                let indices = (0..<n).map { ids[(index + $0) % ids.count] }
                let rects = Self.frames(indices.map { assets[$0].ratio }, in: region, grid: grid)
                for (id, rect) in zip(indices, rects) {
                    let inset = min(gap, min(rect.width, rect.height) * 0.32) / 2
                    result.append(Tile(index: id, rect: rect.insetBy(dx: inset, dy: inset), order: Double(index) / Double(max(1, ids.count - 1))))
                    index += 1
                }
            }
            return result
        }
        if p.kind != .year || p.layout == .overlay {
            tiles = arrange(list, in: [body], grid: p.grid)
        } else if p.layout == .outside {
            usesOverlay = count < digits.outside.count || p.grid == .feature
            tiles = arrange(list, in: usesOverlay ? [body] : digits.outside, grid: p.grid)
        } else if p.layout == .inside {
            inner = arrange(list, in: [title.boundingBox], grid: p.grid)
        } else if p.layout == .dual {
            func zone(_ id: Int) -> WallPhoto.Zone { p.photos.indices.contains(id) ? p.photos[id].zone : .auto }
            let automatic = list.filter { zone($0) == .auto }
            let inside = list.filter { zone($0) == .inside }
            let outside = list.filter { zone($0) == .outside }
            var split = min(automatic.count, max(0, count * 2 / 3 - outside.count))
            if inside.isEmpty, !automatic.isEmpty { split = min(split, automatic.count - 1) }
            if outside.isEmpty, !automatic.isEmpty { split = max(split, 1) }
            let front = inside + automatic.dropFirst(split)
            tiles = arrange(outside + automatic.prefix(split), in: [body], grid: p.grid)
            inner = arrange(count == 1 && automatic.count == 1 ? list : Array(front), in: [title.boundingBox], grid: p.grid)
        } else {
            tiles = arrange(list, in: [body], grid: p.grid)
            inner = tiles
        }
    }

    func hit(_ point: CGPoint) -> Tile? {
        if !inner.isEmpty, title.contains(point) {
            return inner.first { $0.rect.contains(point) }
        }
        return tiles.first { $0.rect.contains(point) }
    }

    /// Justify each row independently. Compare row counts using the squared log crop factor.
    static func frames(_ ratios: [Double], in box: CGRect, grid: CreationProject.Grid) -> [CGRect] {
        let n = ratios.count
        guard n > 1 else { return n == 1 ? [box] : [] }
        if grid == .feature {
            let axis: CGRectEdge = box.width >= box.height ? .minXEdge : .maxYEdge
            let fraction = max(0.28, 0.59 - Double(n) * 0.016)
            let (hero, rest) = box.divided(atDistance: max(box.width, box.height) * fraction, from: axis)
            return [hero] + frames(Array(ratios.dropFirst()), in: rest, grid: .balanced)
        }
        let values = ratios.map { grid == .regular ? 1 : min(3, max(0.33, $0)) }
        let ideal = sqrt(values.reduce(0, +) * box.height / box.width)
        var best: [CGRect] = []
        var score = Double.infinity
        let center = min(n, max(1, Int(ideal.rounded())))
        for rows in max(1, center - 4)...min(n, center + 4) {
            var trial: [CGRect] = []
            var cost = 0.0
            let h = box.height / Double(rows)
            for row in 0..<rows {
                let start = (n * row + rows - 1) / rows
                let end = (n * (row + 1) + rows - 1) / rows
                let factor = box.width / values[start..<end].reduce(0, +)
                var x = box.minX
                for i in start..<end {
                    let w = values[i] * factor
                    trial.append(CGRect(x: x, y: box.maxY - Double(row + 1) * h, width: w, height: h))
                    cost += pow(log(w / h / values[i]), 2)
                    x += w
                }
            }
            if cost < score { score = cost; best = trial }
        }
        return best
    }

    private static func digits(_ p: CreationProject, in area: CGRect) -> (path: CGPath, outside: [CGRect]) {
        let columns = p.lines.columns, rows = 4 / columns
        let digital = p.layout == .outside || p.typeStyle == .digital
        let width = min(area.width, area.height * Double(columns) / Double(rows) * 0.77) * p.size / 100
        let cell = width / Double(columns), height = cell / 0.77 * Double(rows)
        let left = area.minX + (area.width - width) * (1 + p.dx) / 2
        let top = area.maxY - (area.height - height) * (1 + p.dy) / 2
        let path = CGMutablePath()
        let font = CTFontCreateWithName((p.typeStyle == .serif ? "BodoniSvtyTwoITCTT-Bold" : "HelveticaNeue-Bold") as CFString, 100, nil)
        var outside: [CGRect] = []
        func add(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
            if w > 0.01 && h > 0.01 { outside.append(CGRect(x: x, y: y, width: w, height: h)) }
        }
        add(area.minX, top, area.width, area.maxY - top)
        add(area.minX, area.minY, area.width, top - height - area.minY)
        let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]
        for (i, digit) in String(min(9999, max(1000, p.year))).utf16.enumerated() {
            let col = i % columns, row = i / columns
            let h = height / Double(rows)
            let box = CGRect(x: left + Double(col) * cell, y: top - Double(row + 1) * h, width: cell, height: h)
                .insetBy(dx: cell * 0.07, dy: h * 0.048)
            if digital {
                if col == 0 { add(area.minX, box.minY, box.minX - area.minX, box.height) }
                add(box.maxX, box.minY, col == columns - 1 ? area.maxX - box.maxX : cell - box.width, box.height)
                if col == 0 {
                    add(area.minX, box.maxY, area.width, row == 0 ? h * 0.048 : h * 0.096)
                    if row == rows - 1 { add(area.minX, top - height, area.width, h * 0.048) }
                }
                let mask = masks[Int(digit) - 48]
                let t = box.width * 0.265
                let x = [box.minX, box.minX + t, box.maxX - t, box.maxX]
                let y = [box.maxY, box.maxY - t, box.midY + t/2, box.midY - t/2, box.minY + t, box.minY]
                let bits = [[33,1,3], [32,0,2], [112,64,70], [16,0,4], [24,8,12]]
                for j in 0..<5 {
                    var k = 0
                    while k < 3 {
                        let start = k, on = bits[j][k] & mask != 0
                        repeat { k += 1 } while k < 3 && (bits[j][k] & mask != 0) == on
                        let rect = CGRect(x: x[start], y: y[j+1], width: x[k] - x[start], height: y[j] - y[j+1])
                        if on { path.addRect(rect) }
                        else if let last = outside.last, last.minX == rect.minX, last.width == rect.width, abs(last.minY - rect.maxY) < 0.001 {
                            outside[outside.count-1] = last.union(rect)
                        } else { outside.append(rect) }
                    }
                }
            } else {
                var char = digit, glyph: CGGlyph = 0
                guard CTFontGetGlyphsForCharacters(font, &char, &glyph, 1), let shape = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                let b = shape.boundingBoxOfPath
                let sx = box.width / b.width * (digit == 49 ? 0.68 : 1)
                let sy = box.height / b.height
                path.addPath(shape, transform: CGAffineTransform(a: sx, b: 0, c: 0, d: sy, tx: box.midX - b.midX * sx, ty: box.midY - b.midY * sy))
            }
        }
        return (path, outside)
    }
}
