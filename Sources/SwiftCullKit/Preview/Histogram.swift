import CoreGraphics
import Foundation

struct Histogram: Codable, Sendable {
    let channels: [[Int]]
    let peak: Int

    init(image: CGImage) {
        let w = 256, h = 192
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        pixels.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            context?.interpolationQuality = .medium
            context?.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
        var red = [Int](repeating: 0, count: 256), green = red, blue = red
        for i in stride(from: 0, to: pixels.count, by: 4) {
            red[Int(pixels[i])] += 1
            green[Int(pixels[i + 1])] += 1
            blue[Int(pixels[i + 2])] += 1
        }
        channels = [red, green, blue]
        peak = channels.compactMap { $0.max() }.max() ?? 1
    }
}
