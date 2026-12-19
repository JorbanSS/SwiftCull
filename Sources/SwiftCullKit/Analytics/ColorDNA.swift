import CoreGraphics
import Foundation
import ImageIO

enum ColorDNAAnalyzer {
    private struct Category {
        let name: String
        let hex: String
        let red: Double
        let green: Double
        let blue: Double
    }

    private static let categories: [Category] = [
        Category(name: "琥珀暖", hex: "#D97706", red: 217, green: 119, blue: 6),
        Category(name: "鼠尾草绿", hex: "#8A9A86", red: 138, green: 154, blue: 134),
        Category(name: "板岩蓝", hex: "#5A6B7C", red: 90, green: 107, blue: 124),
        Category(name: "陶土红", hex: "#C06C54", red: 192, green: 108, blue: 84),
        Category(name: "中性灰", hex: "#9A9A9E", red: 154, green: 154, blue: 158)
    ]

    static func analyze(photos: [Photo]) -> [AnalyticsSnapshot.ColorDNAItem] {
        guard !photos.isEmpty else { return [] }
        let maxSamples = 64
        let step = max(1, photos.count / maxSamples)
        var urls: [URL] = []
        for index in stride(from: 0, to: photos.count, by: step) {
            if urls.count >= maxSamples { break }
            urls.append(photos[index].preview)
        }
        var counts = Array(repeating: 0, count: categories.count)
        var sampled = 0
        for url in urls {
            autoreleasepool {
                guard let image = thumbnail(url),
                      let color = averageColor(image) else { return }
                counts[classify(color)] += 1
                sampled += 1
            }
        }
        guard sampled > 0 else { return [] }
        return categories.enumerated().compactMap { index, category in
            guard counts[index] > 0 else { return nil }
            return AnalyticsSnapshot.ColorDNAItem(name: category.name, hex: category.hex,
                                                  red: category.red, green: category.green,
                                                  blue: category.blue,
                                                  count: counts[index],
                                                  share: Double(counts[index]) / Double(sampled))
        }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
    }

    private static func thumbnail(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 48
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private static func averageColor(_ image: CGImage) -> (Double, Double, Double)? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return nil
        }
        context.interpolationQuality = .low
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        var red = 0.0, green = 0.0, blue = 0.0, count = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Int(pixels[index + 3])
            guard alpha > 16 else { continue }
            let scale = 255.0 / Double(alpha)
            red += min(255, Double(pixels[index]) * scale)
            green += min(255, Double(pixels[index + 1]) * scale)
            blue += min(255, Double(pixels[index + 2]) * scale)
            count += 1
        }
        guard count > 0 else { return nil }
        return (red / count / 255, green / count / 255, blue / count / 255)
    }

    private static func classify(_ rgb: (Double, Double, Double)) -> Int {
        let r = rgb.0, g = rgb.1, b = rgb.2
        let maximum = max(r, g, b), minimum = min(r, g, b)
        let delta = maximum - minimum
        let saturation = maximum > 0 ? delta / maximum : 0
        guard saturation >= 0.12, delta > 0 else { return 4 }
        var hue = 0.0
        if maximum == r {
            hue = 60 * (((g - b) / delta).truncatingRemainder(dividingBy: 6))
        } else if maximum == g {
            hue = 60 * (((b - r) / delta) + 2)
        } else {
            hue = 60 * (((r - g) / delta) + 4)
        }
        if hue < 0 { hue += 360 }
        switch hue {
        case 15..<60: return 0
        case 60..<170: return 1
        case 170..<260: return 2
        default: return 3
        }
    }
}
