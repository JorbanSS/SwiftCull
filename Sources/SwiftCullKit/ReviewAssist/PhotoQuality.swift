import CoreImage
import ImageIO
import Vision

enum QualityCheck: Int, CaseIterable, Codable, Sendable {
    case blur = 1, eyeFocus = 2, closedEyes = 4, exposure = 8
    case horizon = 16, crop = 32, motion = 64, spot = 128

    static let enabledKey = "photoQuality.enabled"
    static let selectionKey = "photoQuality.checks"
    static let all = allCases.reduce(0) { $0 | $1.rawValue }

    // Fixed across photos. Prioritize damage that is difficult to repair in post.
    static let severityOrder: [Self] = [
        .blur, .motion, .closedEyes, .eyeFocus, .crop, .exposure, .spot, .horizon
    ]

    static func ranked(_ findings: Set<Self>) -> [Self] {
        severityOrder.filter(findings.contains)
    }

    var title: String {
        switch self {
        case .blur: "模糊检测"
        case .eyeFocus: "眼睛清晰度"
        case .closedEyes: "闭眼检测"
        case .exposure: "曝光异常"
        case .horizon: "地平线倾斜"
        case .crop: "主体裁切"
        case .motion: "运动模糊"
        case .spot: "镜头污点"
        }
    }

    var finding: String {
        switch self {
        case .blur: "画面模糊"
        case .eyeFocus: "眼睛不清晰"
        case .closedEyes: "闭眼"
        case .crop: "主体被裁切"
        default: title
        }
    }

    var symbol: String {
        switch self {
        case .blur: "camera.filters"
        case .eyeFocus: "eye"
        case .closedEyes: "eye.slash"
        case .exposure: "sun.max"
        case .horizon: "level"
        case .crop: "crop"
        case .motion: "wind"
        case .spot: "circle.dotted"
        }
    }

    static func mask(defaults: UserDefaults = .standard) -> Int {
        let enabled = defaults.object(forKey: enabledKey) as? Bool ?? true
        return enabled ? (defaults.object(forKey: selectionKey) as? Int ?? all) & all : 0
    }

    static func selected(_ mask: Int) -> Set<Self> {
        Set(allCases.filter { mask & $0.rawValue != 0 })
    }
}

/// Serialize decoding and Vision work across the visible cells. Keep only small
/// reports, never the image or the face landmarks, between visits.
actor PhotoQualityAnalyzer {
    struct Report: Codable, Sendable {
        static let version = 1
        var version = Self.version
        let fingerprint: FileFingerprint
        let orientation: UInt32
        let checks: Set<QualityCheck>
        let findings: Set<QualityCheck>
    }

    private var reports: [URL: Report] = [:]
    private let root: URL?

    init(root: URL? = nil) { self.root = root }
    private lazy var context = CIContext(options: [.cacheIntermediates: false])
    private static let limit = 960

    func inspect(_ url: URL, image: CGImage, thumbnail: Bool, transform: PhotoTransform,
                 checks: Set<QualityCheck>) -> Set<QualityCheck> {
        inspectSample(url, image: image, thumbnail: thumbnail, transform: transform, checks: checks) ?? []
    }

    func inspectFile(_ url: URL, transform: PhotoTransform, checks: Set<QualityCheck>) -> Set<QualityCheck> {
        inspectSample(url, image: nil, thumbnail: true, transform: transform, checks: checks) ?? []
    }

    private func inspectSample(_ url: URL, image: CGImage?, thumbnail: Bool, transform: PhotoTransform,
                               checks: Set<QualityCheck>) -> Set<QualityCheck>? {
        guard !Task.isCancelled, !checks.isEmpty else { return nil }
        let orientation = transform.orientation
        let virtual = PhotoLibraryPath.isVirtual(url)
        let fingerprint = virtual ? nil : FileFingerprint.read(url)
        let cached = reports[url] ?? root.flatMap { Self.readReport(url, root: $0) }
        let report = cached.flatMap { record in
            record.fingerprint == fingerprint && record.orientation == orientation.rawValue ? record : nil
        }
        let missing = checks.subtracting(report?.checks ?? [])
        if let report, missing.isEmpty { return report.findings.intersection(checks) }
        let result: Set<QualityCheck>? = autoreleasepool {
            // Never request another PhotoKit asset just for a quality hint.
            let source = thumbnail && !virtual ? Self.sample(url) ?? image : image
            guard !Task.isCancelled, let source, let frame = prepare(source, orientation: orientation) else { return nil }
            return Self.analyze(frame, checks: missing)
        }
        guard !Task.isCancelled, let result else { return nil }
        let findings = result.union(report?.findings ?? [])
        if let fingerprint {
            guard FileFingerprint.read(url) == fingerprint else { return nil }
            let updated = Report(fingerprint: fingerprint, orientation: orientation.rawValue,
                                 checks: missing.union(report?.checks ?? []), findings: findings)
            if reports.count >= 2048 { reports.removeAll(keepingCapacity: true) }
            reports[url] = updated
            if let root {
                try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
                if let data = try? PropertyListEncoder().encode(updated) {
                    try? data.write(to: Self.reportURL(url, root: root), options: .atomic)
                }
            }
        }
        return findings.intersection(checks)
    }

    static func cacheRoot(_ cacheRoot: URL) -> URL {
        cacheRoot.appending(path: "Quality", directoryHint: .isDirectory)
    }

    private static func reportURL(_ url: URL, root: URL) -> URL {
        root.appending(path: FileHash.digest(PhotoPath.canonical(url)) + ".quality", directoryHint: .notDirectory)
    }

    private static func readReport(_ url: URL, root: URL) -> Report? {
        guard !PhotoLibraryPath.isVirtual(url), let data = try? Data(contentsOf: reportURL(url, root: root)),
              let record = try? PropertyListDecoder().decode(Report.self, from: data),
              record.version == Report.version else { return nil }
        return record
    }

    static func cachedFindings(_ url: URL, transform: PhotoTransform, root: URL) -> Set<QualityCheck>? {
        guard let record = readReport(url, root: root), record.fingerprint == FileFingerprint.read(url),
              record.orientation == transform.orientation.rawValue else { return nil }
        return record.findings
    }

    private static func sample(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let jpeg = Photo.jpegTypes.contains(url.pathExtension.lowercased())
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceThumbnailMaxPixelSize: limit,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceCreateThumbnailFromImageAlways: jpeg,
            kCGImageSourceCreateThumbnailFromImageIfAbsent: !jpeg
        ] as CFDictionary)
    }

    private func prepare(_ source: CGImage, orientation: CGImagePropertyOrientation) -> CGImage? {
        let edge = max(source.width, source.height)
        if edge <= Self.limit, orientation == .up { return source }
        var input = CIImage(cgImage: source).oriented(orientation)
        if edge > Self.limit {
            let scale = CGFloat(Self.limit) / CGFloat(edge)
            input = input.transformed(by: .init(scaleX: scale, y: scale), highQualityDownsample: true)
        }
        return context.createCGImage(input, from: input.extent, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB), deferred: false)
    }

    static func analyze(_ image: CGImage, checks: Set<QualityCheck>) -> Set<QualityCheck> {
        guard !checks.isEmpty, !Task.isCancelled, let pixels = QualityPixels(image) else { return [] }
        var findings = pixels.findings(checks)
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        // Keep capabilities independent if one of the Vision models is unavailable.
        let inspectEyes = !checks.isDisjoint(with: [.eyeFocus, .closedEyes])
        if !Task.isCancelled, inspectEyes || checks.contains(.crop) {
            let request = VNDetectFaceLandmarksRequest()
            try? handler.perform([request])
            for face in request.results ?? [] where face.confidence >= 0.65 {
                if checks.contains(.crop), isCropped(face.boundingBox) { findings.insert(.crop) }
                guard inspectEyes, let left = face.landmarks?.leftEye, let right = face.landmarks?.rightEye else { continue }
                let size = CGSize(width: image.width, height: image.height)
                let eyes = pixels.eyeFindings(left.pointsInImage(imageSize: size), right.pointsInImage(imageSize: size))
                findings.formUnion(eyes.intersection(checks))
            }
        }
        if !Task.isCancelled, checks.contains(.horizon) {
            let request = VNDetectHorizonRequest()
            try? handler.perform([request])
            if let horizon = request.results?.first, isTilted(angle: horizon.angle, confidence: horizon.confidence) {
                findings.insert(.horizon)
            }
        }
        if !Task.isCancelled, checks.contains(.crop), !findings.contains(.crop) {
            let request = VNGenerateObjectnessBasedSaliencyImageRequest()
            try? handler.perform([request])
            if let subject = request.results?.first?.salientObjects?.first,
               subject.confidence >= 0.6, isCropped(subject.boundingBox) {
                findings.insert(.crop)
            }
        }
        return findings
    }

    static func isTilted(angle: CGFloat, confidence: Float) -> Bool {
        confidence >= 0.6 && (3...25).contains(abs(angle) * 180 / .pi)
    }

    static func isCropped(_ box: CGRect) -> Bool {
        // Ignore tiny background objects and saliency maps covering the whole frame.
        let area = box.width * box.height
        return (0.04...0.85).contains(area) && min(box.minX, box.minY, 1 - box.maxX, 1 - box.maxY) <= 0.008
    }
}
