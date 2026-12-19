import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import SwiftCullKit

struct PhotoQualityTests {
    private func image(_ pixel: (Int, Int) -> UInt8) throws -> CGImage {
        let side = 192
        let pixels = (0..<(side * side)).map { pixel($0 % side, $0 / side) }
        let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
        return try #require(CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 8,
                                    bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                    bitmapInfo: [], provider: provider, decode: nil,
                                    shouldInterpolate: false, intent: .defaultIntent))
    }

    @Test func fixedSeverityOrder() {
        let ranked = QualityCheck.ranked(Set(QualityCheck.allCases))
        #expect(ranked == [.blur, .motion, .closedEyes, .eyeFocus, .crop, .exposure, .spot, .horizon])
        #expect(Set(ranked) == Set(QualityCheck.allCases))
        #expect(QualityCheck.ranked([.horizon, .closedEyes, .exposure]) == [.closedEyes, .exposure, .horizon])
        #expect(QualityCheck.ranked([.exposure]) == [.exposure])
        #expect(QualityCheck.ranked([]).isEmpty)
    }

    @Test func independentChecks() {
        #expect(QualityCheck.selected(0).isEmpty)
        #expect(QualityCheck.selected(QualityCheck.all) == Set(QualityCheck.allCases))
        for check in QualityCheck.allCases {
            #expect(QualityCheck.selected(check.rawValue) == [check])
        }
    }

    @Test(arguments: [UInt8(0), 128, 255])
    func uniformAreasAreNotBlur(_ value: UInt8) throws {
        let frame = try image { _, _ in value }
        let findings = PhotoQualityAnalyzer.analyze(frame, checks: [.exposure, .blur, .motion, .spot])
        #expect(findings == (value == 128 ? [] : [.exposure]))
    }

    // A tiled target with a controllable box blur in either axis.
    private func target(horizontal: Int, vertical: Int) throws -> CGImage {
        func band(_ value: Int, radius: Int) -> Int {
            var total = 0
            for i in -radius...radius { total += (value + 24 + i) / 24 % 2 == 0 ? 0 : 96 }
            return total / (radius * 2 + 1)
        }
        return try image { x, y in UInt8(32 + band(x, radius: horizontal) + band(y, radius: vertical)) }
    }

    @Test func separatesSoftFocusAndDirectionalSmear() throws {
        let sharp = try target(horizontal: 0, vertical: 0)
        let soft = try target(horizontal: 6, vertical: 6)
        let smeared = try target(horizontal: 8, vertical: 0)
        let softerSmear = try target(horizontal: 1, vertical: 8)
        let checks: Set<QualityCheck> = [.blur, .motion, .spot]
        #expect(PhotoQualityAnalyzer.analyze(sharp, checks: checks).isEmpty)
        #expect(PhotoQualityAnalyzer.analyze(soft, checks: checks) == [.blur])
        #expect(PhotoQualityAnalyzer.analyze(smeared, checks: checks) == [.motion])
        #expect(PhotoQualityAnalyzer.analyze(softerSmear, checks: checks) == [.motion])
        #expect(PhotoQualityAnalyzer.analyze(smeared, checks: [.blur]).isEmpty)
    }

    @Test func spotRequiresSoftTransition() throws {
        let diffuse = try image { x, y in
            let distance = hypot(Double(x - 96), Double(y - 96))
            return UInt8(180 - 40 * exp(-distance * distance / 60))
        }
        let hard = try image { x, y in hypot(Double(x - 96), Double(y - 96)) < 6 ? 140 : 180 }
        #expect(PhotoQualityAnalyzer.analyze(diffuse, checks: [.spot]) == [.spot])
        #expect(PhotoQualityAnalyzer.analyze(hard, checks: [.spot]).isEmpty)
    }

    @Test func eyeLandmarksAndLocalSharpness() throws {
        func eye(_ x: CGFloat, height: CGFloat) -> [CGPoint] {
            [CGPoint(x: x - 16, y: 96), CGPoint(x: x - 8, y: 96 + height), CGPoint(x: x + 8, y: 96 + height),
             CGPoint(x: x + 16, y: 96), CGPoint(x: x + 8, y: 96 - height), CGPoint(x: x - 8, y: 96 - height)]
        }
        let soft = try #require(QualityPixels(target(horizontal: 6, vertical: 6)))
        let sharp = try #require(QualityPixels(target(horizontal: 0, vertical: 0)))
        #expect(soft.eyeFindings(eye(48, height: 1), eye(144, height: 1)) == [.closedEyes])
        #expect(soft.eyeFindings(eye(48, height: 5), eye(144, height: 5)) == [.eyeFocus])
        #expect(sharp.eyeFindings(eye(48, height: 5), eye(144, height: 5)).isEmpty)
        #expect(sharp.eyeFindings([], eye(144, height: 1)).isEmpty)
    }

    @Test func qualityFoldersOverlapAndRespectEnabledChecks() {
        let a = Photo(preview: URL(filePath: "/tmp/a.jpg"))
        let b = Photo(preview: URL(filePath: "/tmp/b.jpg"))
        let removed = Photo(preview: URL(filePath: "/tmp/removed.jpg"))
        let findings: [URL: Set<QualityCheck>] = [a.id: [.blur, .eyeFocus], b.id: [.eyeFocus], removed.id: [.blur]]
        let all = SmartFolderContext(qualityFindings: findings, qualityChecks: [.blur, .eyeFocus])
        let sets = SmartFolderEngine.evaluateAll([a, b, a], context: all)
        #expect(sets[.qualityIssues] == [a, b])
        #expect(sets[.quality(.blur)] == [a])
        #expect(sets[.quality(.eyeFocus)] == [a, b])
        let filtered = SmartFolderContext(qualityFindings: findings, qualityChecks: [.blur])
        #expect(SmartFolderEngine.evaluateAll([a, b], context: filtered)[.qualityIssues] == [a])
        #expect(!SmartFolderEngine.matches(.quality(.eyeFocus), photo: a, context: filtered))
    }

    @Test @MainActor func qualityScanPopulatesAndUpdatesSmartFolders() async throws {
        let root = URL(filePath: "/private/tmp", directoryHint: .isDirectory)
            .appending(path: "SwiftCull-quality-\(UUID())", directoryHint: .isDirectory)
        let photos = root.appending(path: "photos", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: photos, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bright = photos.appending(path: "bright.jpg")
        let normal = photos.appending(path: "normal.jpg")
        for (url, value) in [(bright, UInt8(255)), (normal, UInt8(128))] {
            let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(writer, try image { _, _ in value }, nil)
            try #require(CGImageDestinationFinalize(writer))
        }
        let cacheRoot = root.appending(path: "cache")
        let library = Library(sessionFile: root.appending(path: "Edits.sqlite"), disk: DiskCache(root: cacheRoot),
                              indexStore: SearchIndexStore(root: root.appending(path: "index")),
                              semantic: SemanticSearchManager(modelsDir: root.appending(path: "models")),
                              cardHistoryURL: root.appending(path: "history.json"))
        defer { library.finish() }
        library.configureQualityScan(mask: QualityCheck.exposure.rawValue)
        library.open(photos, recursive: false)
        let deadline = ContinuousClock.now + .seconds(20)
        while library.importing || library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        library.browseSmartFolder(.quality(.exposure))
        #expect(library.smartFolderCounts[.qualityIssues] == 1)
        #expect(library.photos.map(\.id) == [bright])
        #expect(PhotoQualityAnalyzer.cachedFindings(bright, transform: .init(), root: PhotoQualityAnalyzer.cacheRoot(cacheRoot)) == [.exposure])
        let cached = await PhotoQualityAnalyzer(root: PhotoQualityAnalyzer.cacheRoot(cacheRoot))
            .inspectFile(bright, transform: .init(), checks: [.exposure])
        #expect(cached == [.exposure])
        library.configureQualityScan(mask: 0)
        while library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.photos.isEmpty)
        #expect(library.smartFolderCounts[.qualityIssues] == 0)
        library.configureQualityScan(mask: QualityCheck.exposure.rawValue)
        library.pauseQualityScan()
        #expect(library.qualityPaused)
        #expect(library.activity.progress(for: .quality) == nil)
        library.resumeQualityScan()
        while library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.photos.map(\.id) == [bright])
        while library.busy || library.readingRatings {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        let issue = try #require(library.photos.first)
        library.discard(photo: issue)
        while library.drainingTrash || library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.photos.isEmpty)
        #expect(library.smartFolderCounts[.qualityIssues] == 0)
        library.restore(issue)
        while library.busy || library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.smartFolderCounts[.qualityIssues] == 1)
        #expect(library.photos.map(\.id) == [bright])
    }

    @Test func horizonAndSubjectBounds() {
        #expect(PhotoQualityAnalyzer.isTilted(angle: -0.12, confidence: 0.9))
        #expect(!PhotoQualityAnalyzer.isTilted(angle: 0.01, confidence: 1))
        #expect(!PhotoQualityAnalyzer.isTilted(angle: 0.12, confidence: 0.2))
        #expect(PhotoQualityAnalyzer.isCropped(CGRect(x: 0.5, y: 0.2, width: 0.5, height: 0.3)))
        #expect(!PhotoQualityAnalyzer.isCropped(CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.3)))
        #expect(!PhotoQualityAnalyzer.isCropped(CGRect(x: 0, y: 0, width: 1, height: 1)))
    }

    @Test func cacheRespectsSelectionReplacementAndCancellation() async throws {
        let analyzer = PhotoQualityAnalyzer()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let black = try image { _, _ in 0 }
        let gray = try image { _, _ in 128 }
        let writer = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, black, nil)
        try #require(CGImageDestinationFinalize(writer))
        // A local grid cell should use the larger file sample, not the placeholder.
        let first = await analyzer.inspect(file, image: gray, thumbnail: true, transform: .init(), checks: [.exposure, .blur])
        #expect(first == [.exposure])
        let filtered = await analyzer.inspect(file, image: black, thumbnail: false, transform: .init(), checks: [.blur])
        #expect(filtered.isEmpty)
        let replacement = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(replacement, gray, nil)
        try #require(CGImageDestinationFinalize(replacement))
        let replaced = await analyzer.inspect(file, image: gray, thumbnail: false, transform: .init(), checks: [.exposure])
        #expect(replaced.isEmpty)
        let canceled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await analyzer.inspect(file, image: black, thumbnail: false, transform: .init(), checks: [.exposure, .blur])
        }.value
        #expect(canceled.isEmpty)
    }
}
