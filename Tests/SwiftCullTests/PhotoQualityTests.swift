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
        #expect(ranked == [.blur, .motion, .closedEyes, .eyeFocus, .exposure])
        #expect(Set(ranked) == Set(QualityCheck.allCases))
        #expect(QualityCheck.ranked([.eyeFocus, .closedEyes, .exposure]) == [.closedEyes, .eyeFocus, .exposure])
        #expect(QualityCheck.ranked([.blur]) == [.blur])
        #expect(QualityCheck.ranked([]).isEmpty)
    }

    @Test func independentChecks() {
        #expect(QualityCheck.selected(0).isEmpty)
        #expect(QualityCheck.selected(QualityCheck.all) == Set(QualityCheck.allCases))
        #expect(QualityCheck.selected(255) == Set(QualityCheck.allCases))
        #expect(QualityCheck.all == 79)
        #expect(PhotoQualityAnalyzer.Report.version == 2)
        for check in QualityCheck.allCases {
            #expect(QualityCheck.selected(check.rawValue) == [check])
        }
    }

    @Test func exposureRequiresWidespreadClipping() throws {
        let notQuiteDark = try image { x, _ in x < 142 ? 8 : 128 }
        let mostlyDark = try image { x, _ in x < 144 ? 8 : 128 }
        let notQuiteBright = try image { x, _ in x >= 78 ? 250 : 128 }
        let mostlyBright = try image { x, _ in x >= 76 ? 250 : 128 }
        #expect(PhotoQualityAnalyzer.analyze(notQuiteDark, checks: [.exposure]).isEmpty)
        #expect(PhotoQualityAnalyzer.analyze(mostlyDark, checks: [.exposure]) == [.exposure])
        #expect(PhotoQualityAnalyzer.analyze(notQuiteBright, checks: [.exposure]).isEmpty)
        #expect(PhotoQualityAnalyzer.analyze(mostlyBright, checks: [.exposure]) == [.exposure])
    }

    @Test(arguments: [UInt8(0), 128, 255])
    func uniformAreasAreNotBlur(_ value: UInt8) throws {
        let frame = try image { _, _ in value }
        #expect(PhotoQualityAnalyzer.analyze(frame, checks: [.blur, .motion]).isEmpty)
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
        let checks: Set<QualityCheck> = [.blur, .motion]
        #expect(PhotoQualityAnalyzer.analyze(sharp, checks: checks).isEmpty)
        #expect(PhotoQualityAnalyzer.analyze(soft, checks: checks) == [.blur])
        #expect(PhotoQualityAnalyzer.analyze(smeared, checks: checks) == [.motion])
        #expect(PhotoQualityAnalyzer.analyze(softerSmear, checks: checks) == [.motion])
        #expect(PhotoQualityAnalyzer.analyze(smeared, checks: [.blur]).isEmpty)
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
        let findings: [URL: Set<QualityCheck>] = [a.id: [.blur, .eyeFocus], b.id: [.eyeFocus]]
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
        let blurred = photos.appending(path: "blurred.jpg")
        let sharp = photos.appending(path: "sharp.jpg")
        for (url, frame) in [(blurred, try target(horizontal: 6, vertical: 6)),
                              (sharp, try target(horizontal: 0, vertical: 0))] {
            let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
            CGImageDestinationAddImage(writer, frame, nil)
            try #require(CGImageDestinationFinalize(writer))
        }
        let cacheRoot = root.appending(path: "cache")
        let library = Library(sessionFile: root.appending(path: "Edits.sqlite"), disk: DiskCache(root: cacheRoot),
                              indexStore: SearchIndexStore(root: root.appending(path: "index")),
                              semantic: SemanticSearchManager(modelsDir: root.appending(path: "models")),
                              cardHistoryURL: root.appending(path: "history.json"))
        defer { library.finish() }
        library.configureQualityScan(mask: QualityCheck.blur.rawValue)
        library.open(photos, recursive: false)
        let deadline = ContinuousClock.now + .seconds(20)
        while library.importing || library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        library.browseSmartFolder(.quality(.blur))
        #expect(library.smartFolderCounts[.qualityIssues] == 1)
        #expect(library.photos.map(\.id) == [blurred])
        #expect(PhotoQualityAnalyzer.cachedFindings(blurred, transform: .init(), root: PhotoQualityAnalyzer.cacheRoot(cacheRoot)) == [.blur])
        let cached = await PhotoQualityAnalyzer(root: PhotoQualityAnalyzer.cacheRoot(cacheRoot))
            .inspectFile(blurred, transform: .init(), checks: [.blur])
        #expect(cached == [.blur])
        library.configureQualityScan(mask: 0)
        while library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.photos.isEmpty)
        #expect(library.smartFolderCounts[.qualityIssues] == 0)
        library.configureQualityScan(mask: QualityCheck.blur.rawValue)
        library.pauseQualityScan()
        #expect(library.qualityPaused)
        #expect(library.activity.progress(for: .quality) == nil)
        library.resumeQualityScan()
        while library.activity.progress(for: .quality) != nil || library.smartFolderRefreshing {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(library.photos.map(\.id) == [blurred])
        while library.busy || library.readingRatings {
            try #require(.now < deadline)
            try await Task.sleep(for: .milliseconds(30))
        }
        let issue = try #require(library.photos.first)
        #expect(issue.id == blurred)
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
        #expect(library.photos.map(\.id) == [blurred])
    }

    @Test func cacheRespectsSelectionReplacementAndCancellation() async throws {
        let analyzer = PhotoQualityAnalyzer()
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: file) }
        let black = try image { _, _ in 0 }
        let soft = try target(horizontal: 6, vertical: 6)
        let sharp = try target(horizontal: 0, vertical: 0)
        let writer = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(writer, soft, nil)
        try #require(CGImageDestinationFinalize(writer))
        // A local grid cell should use the larger file sample, not the placeholder.
        let first = await analyzer.inspect(file, image: black, thumbnail: true, transform: .init(), checks: [.blur])
        #expect(first == [.blur])
        let filtered = await analyzer.inspect(file, image: black, thumbnail: false, transform: .init(), checks: [.motion])
        #expect(filtered.isEmpty)
        let replacement = try #require(CGImageDestinationCreateWithURL(file as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(replacement, sharp, nil)
        try #require(CGImageDestinationFinalize(replacement))
        let replaced = await analyzer.inspect(file, image: sharp, thumbnail: false, transform: .init(), checks: [.blur])
        #expect(replaced.isEmpty)
        let canceled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await analyzer.inspect(file, image: black, thumbnail: false, transform: .init(), checks: [.blur, .motion])
        }.value
        #expect(canceled.isEmpty)
    }
}
