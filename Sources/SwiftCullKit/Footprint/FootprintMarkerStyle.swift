import AppKit
import CoreImage
import SwiftUI

/// Shared marker geometry for the footprint map, its dashboard preview and map export.
@MainActor
enum FootprintMarkerStyle {
    nonisolated static let imageSide: CGFloat = 82
    nonisolated static let border: CGFloat = 2.8
    /// Gaussian blur applied to the map seen through the frosted border and tail.
    nonisolated static let backdropBlurRadius: CGFloat = 10
    nonisolated static let cornerRatio: CGFloat = 0.16
    nonisolated static let tailWidth: CGFloat = imageSide * 0.21
    /// Isosceles right triangle with a 90° tip pointing at the photo location.
    nonisolated static let tailHeight: CGFloat = tailWidth / 2
    nonisolated static let outerSide: CGFloat = imageSide + border * 2
    nonisolated static let margin: CGFloat = border
    nonisolated static let rootSize = CGSize(width: outerSide, height: outerSide + tailHeight)

    private static let ciContext = CIContext()
    private static var maskCache: [Int: NSImage] = [:]

    /// Single closed continuous-corner card with the downward pointer merged into it.
    /// Coordinates are top-left based (SwiftUI), with the pointer at the bottom.
    nonisolated static func markerPath(imageSide: CGFloat) -> Path {
        let ratio = imageSide / Self.imageSide
        let border = Self.border * ratio
        let outerSide = imageSide + border * 2
        let tailWidth = Self.tailWidth * ratio
        let tailHeight = Self.tailHeight * ratio
        let outerCorner = imageSide * cornerRatio + border

        let card = RoundedRectangle(cornerRadius: outerCorner, style: .continuous)
            .path(in: CGRect(x: 0, y: 0, width: outerSide, height: outerSide))

        // Extend the triangle base slightly into the card, keeping the visible
        // base width at the bottom edge equal to tailWidth, then union so the
        // silhouette is one closed contour with no overlapping seam.
        let overlap = max(0.5, border * 0.5)
        let baseHalfWidth = (tailWidth / 2) * (tailHeight + overlap) / max(0.01, tailHeight)
        let baseY = outerSide - overlap
        var tail = Path()
        tail.move(to: CGPoint(x: outerSide / 2, y: outerSide + tailHeight))
        tail.addLine(to: CGPoint(x: outerSide / 2 - baseHalfWidth, y: baseY))
        tail.addLine(to: CGPoint(x: outerSide / 2 + baseHalfWidth, y: baseY))
        tail.closeSubpath()
        return card.union(tail, eoFill: false)
    }

    /// The same closed silhouette in AppKit coordinates (origin bottom-left, pointer at y = 0).
    nonisolated static func silhouettePath() -> CGPath {
        let path = markerPath(imageSide: imageSide).cgPath
        var transform = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: rootSize.height)
        return path.copy(using: &transform) ?? path
    }

    nonisolated static func roundedRectPath(in rect: CGRect, cornerRadius: CGFloat) -> CGPath {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .path(in: rect).cgPath
    }

    static func maskImage(scale: CGFloat) -> NSImage? {
        let key = Int((max(1, scale) * 100).rounded())
        if let cached = maskCache[key] { return cached }
        let pixelWidth = max(1, Int(ceil(rootSize.width * scale)))
        let pixelHeight = max(1, Int(ceil(rootSize.height * scale)))
        guard let context = CGContext(
            data: nil, width: pixelWidth, height: pixelHeight,
            bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        context.addPath(silhouettePath())
        context.setFillColor(NSColor.white.cgColor)
        context.fillPath()
        guard let raw = context.makeImage() else { return nil }
        let image = NSImage(cgImage: raw, size: rootSize)
        maskCache[key] = image
        return image
    }

    static func blurred(_ image: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: image)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return image }
        filter.setValue(input, forKey: kCIInputImageKey)
        filter.setValue(max(0.01, radius), forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage else { return image }
        let extent = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        return ciContext.createCGImage(output.cropped(to: extent), from: extent)
    }
}
