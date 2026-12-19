import CoreGraphics
import Foundation

/// Luminance in top-left image coordinates. Thresholds are for an 8-bit preview.
struct QualityPixels {
    let width: Int
    let height: Int
    private let values: [UInt8]

    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height)
        let rendered = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                          bitsPerComponent: 8, bytesPerRow: image.width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return true
        }
        guard rendered else { return nil }
        values = bytes
    }

    func findings(_ checks: Set<QualityCheck>) -> Set<QualityCheck> {
        guard !Task.isCancelled else { return [] }
        var result: Set<QualityCheck> = []
        if checks.contains(.exposure) {
            let clippedShadows = values.lazy.filter { $0 <= 8 }.count
            let clippedHighlights = values.lazy.filter { $0 >= 250 }.count
            if clippedShadows * 4 >= values.count * 3 || clippedHighlights * 5 >= values.count * 3 {
                result.insert(.exposure)
            }
        }
        guard min(width, height) >= 64 else { return result }
        guard !checks.isDisjoint(with: [.blur, .motion]) else { return result }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let scores = sharpness(frame, step: 2)
        guard let high = scores.max(), let low = scores.min() else { return result }
        if checks.contains(.blur), high < 0.20 { result.insert(.blur) }
        // Motion blur loses detail mainly along one direction; defocus softens edges
        // similarly in every direction. Require both diffuse detail and anisotropy.
        if checks.contains(.motion), scores.count >= 3, low < 0.16, high > 0.21, high > low * 1.65 {
            result.insert(.motion)
        }
        return result
    }

    /// Compare short- and long-baseline gradient energy. A soft edge spreads its
    /// contrast over many pixels. Requiring evidence along each axis avoids
    /// treating a blank sky or a single direction of texture as motion blur.
    private func sharpness(_ rect: CGRect, step: Int) -> [Double] {
        let x0 = max(3, Int(rect.minX)), x1 = min(width - 3, Int(rect.maxX))
        let y0 = max(3, Int(rect.minY)), y1 = min(height - 3, Int(rect.maxY))
        guard x1 > x0, y1 > y0 else { return [] }
        let samples = (x1 - x0) * (y1 - y0) / (step * step)
        var scores: [Double] = []
        for offset in [1, width, width - 1, width + 1] {
            guard !Task.isCancelled else { return [] }
            var narrow = 0, wide = 0, edges = 0
            for y in stride(from: y0, to: y1, by: step) {
                for x in stride(from: y * width + x0, to: y * width + x1, by: step) {
                    let far = Int(values[x + 3 * offset]) - Int(values[x - 3 * offset])
                    let near = Int(values[x + offset]) - Int(values[x - offset])
                    guard abs(far) >= 12 || abs(near) >= 12 else { continue }
                    narrow += near * near
                    wide += far * far
                    edges += 1
                }
            }
            if edges >= max(12, samples / 100), wide > 0 { scores.append(Double(narrow) / Double(wide)) }
        }
        return scores
    }

    func eyeFindings(_ left: [CGPoint], _ right: [CGPoint]) -> Set<QualityCheck> {
        guard let a = eye(left), let b = eye(right) else { return [] }
        if max(a.aperture, b.aperture) < 0.16 { return [.closedEyes] }
        if a.soft && b.soft { return [.eyeFocus] }
        return []
    }

    private func eye(_ points: [CGPoint]) -> (aperture: CGFloat, soft: Bool)? {
        guard points.count >= 5 else { return nil }
        // Project onto the normal of the longest chord so head roll doesn't
        // make a closed eyelid look open. Vision's origin is at bottom left.
        var axis = CGPoint.zero, span: CGFloat = 0
        for p in points {
            for q in points {
                let d = hypot(p.x - q.x, p.y - q.y)
                if d > span { span = d; axis = CGPoint(x: p.x - q.x, y: p.y - q.y) }
            }
        }
        guard span >= 16 else { return nil }
        let normal = points.map { ($0.y * axis.x - $0.x * axis.y) / span }
        guard let high = normal.max(), let low = normal.min() else { return nil }
        let centerX = points.map(\.x).reduce(0, +) / CGFloat(points.count)
        let centerY = CGFloat(height) - points.map(\.y).reduce(0, +) / CGFloat(points.count)
        let area = CGRect(x: centerX - span * 0.6, y: centerY - span * 0.4, width: span * 1.2, height: span * 0.8)
        let focus = sharpness(area, step: 1).max()
        return ((high - low) / span, span >= 24 && (focus ?? 1) < 0.22)
    }

}
