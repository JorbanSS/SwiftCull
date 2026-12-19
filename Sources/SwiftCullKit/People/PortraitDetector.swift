import Accelerate
import CoreML
import Vision

struct Portrait: Codable, Sendable {
    enum Kind: String, Codable, Sendable {
        case person = "人物", cat = "猫", dog = "狗"
        var symbol: String { self == .person ? "person.fill" : "pawprint.fill" }
    }

    let kind: Kind
    /// Normalized rectangle in the upright image, with origin at top left.
    let rect: CGRect
    let vector: [Float]

    static func normalized(_ values: [Float]) -> [Float] {
        guard !values.isEmpty else { return [] }
        let length = sqrt(vDSP.sumOfSquares(values))
        guard length.isFinite, length > 0 else { return [] }
        return vDSP.divide(values, length)
    }

    static func crop(_ rect: CGRect, in image: CGImage) -> CGImage? {
        image.cropping(to: rect.applying(.init(scaleX: CGFloat(image.width), y: CGFloat(image.height))).integral)
    }
}

/// Used serially by the background indexer. Vision coordinates have their origin at bottom left.
final class PortraitDetector {
    private let encoder: MLModel

    init(model: FaceModel) throws {
        encoder = try MLModel(contentsOf: model.compiled)
    }

    static func previewFaces(_ image: CGImage) throws -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).map { cropRect($0.boundingBox, image, padding: 1.5) }
            .sorted { $0.midX < $1.midX }
    }

    func detect(_ image: CGImage) throws -> [Portrait] {
        let faces = VNDetectFaceLandmarksRequest()
        let animals = VNRecognizeAnimalsRequest()
        // Revision 2 misses even some prominent, front-facing dogs on macOS 27.
        animals.revision = VNRecognizeAnimalsRequestRevision1
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([faces, animals])
        var portraits = [Portrait]()
        for face in faces.results ?? [] {
            try Task.checkCancellation()
            let rect = Self.cropRect(face.boundingBox, image, padding: 1.5)
            let aligned = Self.align(face, in: image)
            let vector = try aligned.map { try embedding($0) } ?? []
            portraits.append(Portrait(kind: .person, rect: rect, vector: vector))
        }
        for animal in animals.results ?? [] {
            try Task.checkCancellation()
            guard let label = animal.labels.first, label.confidence >= 0.65,
                  let kind = Self.petKind(label.identifier) else { continue }
            let rect = Self.cropRect(animal.boundingBox, image, padding: 1)
            guard let body = Portrait.crop(rect, in: image) else { continue }
            let head = Self.petHead(body)
            let crop = head.flatMap { Portrait.crop($0, in: body) } ?? body
            let frame = head.map { $0.applying(.init(scaleX: rect.width, y: rect.height))
                .offsetBy(dx: rect.minX, dy: rect.minY) } ?? rect
            let vector = SearchAnnotationBuilder.featureVector(from: crop) ?? []
            portraits.append(Portrait(kind: kind, rect: frame, vector: Portrait.normalized(vector)))
        }
        return portraits.sorted { $0.rect.midX < $1.rect.midX }
    }

    private static func petKind(_ label: String) -> Portrait.Kind? {
        switch label.lowercased() {
        case "cat": .cat
        case "dog": .dog
        default: nil
        }
    }

    private static func petHead(_ image: CGImage) -> CGRect? {
        let request = VNDetectAnimalBodyPoseRequest()
        try? VNImageRequestHandler(cgImage: image).perform([request])
        guard let pose = request.results?.first,
              let left = try? pose.recognizedPoint(.leftEye), left.confidence >= 0.4,
              let right = try? pose.recognizedPoint(.rightEye), right.confidence >= 0.4 else { return nil }
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let side = 4.3 * hypot((left.x - right.x) * width, (left.y - right.y) * height)
        guard side > 40 else { return nil }
        let center = CGPoint(x: (left.x + right.x) / 2, y: (left.y + right.y) / 2)
        let box = CGRect(x: center.x - side / width / 2, y: center.y - side / height / 2,
                         width: side / width, height: side / height)
        return cropRect(box, image, padding: 1)
    }

    private static func cropRect(_ box: CGRect, _ image: CGImage, padding: CGFloat) -> CGRect {
        let width = CGFloat(image.width), height = CGFloat(image.height)
        let side = min(width, height, max(box.width * width, box.height * height) * padding)
        let w = side / width, h = side / height
        return CGRect(x: max(0, min(1 - w, box.midX - w / 2)), y: max(0, min(1 - h, 1 - box.midY - h / 2)),
                      width: w, height: h)
    }

    // Least-squares similarity transform from the five facial landmarks to SFace's 112 px template.
    private static func align(_ face: VNFaceObservation, in image: CGImage) -> CGImage? {
        let size = CGSize(width: image.width, height: image.height)
        let landmarks = face.landmarks
        func center(_ region: VNFaceLandmarkRegion2D?) -> CGPoint? {
            guard let points = region?.pointsInImage(imageSize: size), !points.isEmpty else { return nil }
            return CGPoint(x: points.reduce(0) { $0 + $1.x } / CGFloat(points.count),
                           y: points.reduce(0) { $0 + $1.y } / CGFloat(points.count))
        }
        guard let first = center(landmarks?.leftEye), let second = center(landmarks?.rightEye),
              let nose = landmarks?.noseCrest?.pointsInImage(imageSize: size).last ?? center(landmarks?.nose),
              let mouth = landmarks?.outerLips?.pointsInImage(imageSize: size),
              let left = mouth.min(by: { $0.x < $1.x }), let right = mouth.max(by: { $0.x < $1.x }),
              hypot(first.x - second.x, first.y - second.y) >= 10 else { return nil }
        let source = [first, second].sorted { $0.x < $1.x } + [nose, left, right]
        let target = [CGPoint(x: 38.2946, y: 112 - 51.6963), CGPoint(x: 73.5318, y: 112 - 51.5014),
                      CGPoint(x: 56.0252, y: 112 - 71.7366), CGPoint(x: 41.5493, y: 112 - 92.3655),
                      CGPoint(x: 70.7299, y: 112 - 92.2041)]
        func mean(_ points: [CGPoint]) -> CGPoint {
            CGPoint(x: points.reduce(0) { $0 + $1.x } / 5, y: points.reduce(0) { $0 + $1.y } / 5)
        }
        let p = mean(source), q = mean(target)
        var a: CGFloat = 0, b: CGFloat = 0, norm: CGFloat = 0
        for (s, t) in zip(source, target) {
            let x = s.x - p.x, y = s.y - p.y, u = t.x - q.x, v = t.y - q.y
            norm += x * x + y * y
            a += x * u + y * v
            b += x * v - y * u
        }
        guard norm > 0, let context = CGContext(data: nil, width: 112, height: 112, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        a /= norm
        b /= norm
        context.interpolationQuality = .high
        context.concatenate(.init(a: a, b: b, c: -b, d: a, tx: q.x - a * p.x + b * p.y, ty: q.y - b * p.x - a * p.y))
        context.draw(image, in: CGRect(origin: .zero, size: size))
        return context.makeImage()
    }

    private func embedding(_ image: CGImage) throws -> [Float] {
        let value = try MLFeatureValue(cgImage: image, pixelsWide: 112, pixelsHigh: 112,
                                       pixelFormatType: kCVPixelFormatType_32BGRA, options: [:])
        let input = try MLDictionaryFeatureProvider(dictionary: ["image": value])
        guard let output = try encoder.prediction(from: input).featureValue(for: "embedding")?.multiArrayValue,
              output.count == 128 else { throw FileIssue("无法读取 SFace 人脸特征。") }
        return Portrait.normalized((0..<output.count).map { output[$0].floatValue })
    }
}
