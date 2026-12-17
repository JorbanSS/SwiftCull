import Accelerate
import Foundation

struct BurstGroup: Equatable, Sendable {
    let id: URL
    let members: [Photo]

    var cover: Photo { members[0] }
    var count: Int { members.count }
}

enum BurstDetector {
    /// Two frames are enough to form a burst group (for example a two-shot sequence).
    static let minimumFrames = 2
    /// Neighbouring frames must be captured within this interval.
    static let maximumGap: TimeInterval = 1.5
    /// An anchor-bounded group may not span longer than this, preventing chain drift.
    static let maximumWindowSpan: TimeInterval = 15
    /// Vision `VNGenerateImageFeaturePrintRequest` Euclidean distance limits.
    static let maximumPreviousDistance: Float = 0.45
    static let maximumAnchorDistance: Float = 0.60
    /// Metadata-only fallback when a visual feature print is unavailable.
    static let fallbackMaximumGap: TimeInterval = 0.4
    /// Adjacent focal lengths may differ by at most this many millimetres.
    static let focalLengthTolerance: Double = 2.0

    struct ParsedTimestamp: Equatable, Sendable {
        let value: Double
        let hasFraction: Bool
    }

    static func timestamp(_ capture: PhotoFilter.Capture) -> Double? {
        timestamp(capture.taken)
    }

    static func timestamp(_ text: String) -> Double? {
        parseTimestamp(text)?.value
    }

    private static let timestampPattern = try? NSRegularExpression(
        pattern: #"^(\d{4})[:\-/](\d{1,2})[:\-/](\d{1,2})[ T](\d{1,2}):(\d{1,2}):(\d{1,2})(?:\.(\d+))?"#)

    static func parseTimestamp(_ text: String) -> ParsedTimestamp? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let regex = timestampPattern,
              let match = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: (trimmed as NSString).length)) else {
            return nil
        }
        let source = trimmed as NSString
        func value(_ index: Int) -> String {
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
        guard let year = Int(value(1)), let month = Int(value(2)), let day = Int(value(3)),
              let hour = Int(value(4)), let minute = Int(value(5)), let second = Int(value(6)),
              (1...12).contains(month), (1...31).contains(day), (0...23).contains(hour),
              (0...59).contains(minute), (0...60).contains(second) else { return nil }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        guard let date = calendar.date(from: components) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        guard check.year == year, check.month == month, check.day == day,
              check.hour == hour, check.minute == minute, check.second == second else { return nil }
        let fraction = value(7)
        let subsecond = fraction.isEmpty ? 0 : (Double("0." + fraction) ?? 0)
        return ParsedTimestamp(value: date.timeIntervalSince1970 + subsecond, hasFraction: !fraction.isEmpty)
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var dot: Float = 0
        var na: Float = 0
        var nb: Float = 0
        for index in 0..<count {
            dot += a[index] * b[index]
            na += a[index] * a[index]
            nb += b[index] * b[index]
        }
        guard na > 0, nb > 0 else { return 0 }
        return dot / (na.squareRoot() * nb.squareRoot())
    }

    /// Euclidean distance between two Vision feature print vectors.
    static func distance(_ a: [Float], _ b: [Float]) -> Float? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        return a.withUnsafeBufferPointer { left in
            b.withUnsafeBufferPointer { right in
                guard let leftBase = left.baseAddress, let rightBase = right.baseAddress else { return nil }
                var squared: Float = 0
                vDSP_distancesq(leftBase, 1, rightBase, 1, &squared, vDSP_Length(a.count))
                return squared.squareRoot()
            }
        }
    }

    private struct Candidate {
        let photo: Photo
        let capture: PhotoFilter.Capture
        let time: Double
        let vector: [Float]?
    }

    /// Sorts logical photos (RAW + JPEG already paired) by precise capture time,
    /// then runs an O(N) anchor-bounded linear scan over metadata and feature distances.
    static func groups(photos: [Photo],
                       captures: [URL: PhotoFilter.Capture],
                       vector: (URL) -> [Float]? = { _ in nil },
                       minimumFrames: Int = BurstDetector.minimumFrames,
                       maximumGap: TimeInterval = BurstDetector.maximumGap,
                       maximumWindowSpan: TimeInterval = BurstDetector.maximumWindowSpan,
                       maximumPreviousDistance: Float = BurstDetector.maximumPreviousDistance,
                       maximumAnchorDistance: Float = BurstDetector.maximumAnchorDistance) -> [BurstGroup] {
        var candidates: [Candidate] = []
        candidates.reserveCapacity(photos.count)
        for photo in photos {
            guard let capture = captures[photo.id], !capture.camera.isEmpty,
                  let parsed = parseTimestamp(capture.taken) else { continue }
            candidates.append(Candidate(photo: photo, capture: capture, time: parsed.value,
                                         vector: vector(photo.id)))
        }
        candidates.sort { a, b in
            if a.time != b.time { return a.time < b.time }
            // Same-second frames without SubSecTimeOriginal fall back to natural filename order.
            let order = a.photo.name.localizedStandardCompare(b.photo.name)
            if order != .orderedSame { return order == .orderedAscending }
            return a.photo.id.path < b.photo.id.path
        }
        guard !candidates.isEmpty else { return [] }

        var groups: [BurstGroup] = []
        var current: [Candidate] = []
        current.reserveCapacity(8)

        func flush() {
            if current.count >= minimumFrames {
                groups.append(BurstGroup(id: current[0].photo.id, members: current.map(\.photo)))
            }
            current = []
        }

        for candidate in candidates {
            guard let anchor = current.first, let previous = current.last else {
                current = [candidate]
                continue
            }
            let gapPrevious = candidate.time - previous.time
            let gapAnchor = candidate.time - anchor.time
            guard gapPrevious >= 0, gapPrevious <= maximumGap,
                  gapAnchor >= 0, gapAnchor <= maximumWindowSpan,
                  sameGear(candidate.capture, previous.capture),
                  focalCompatible(candidate.capture.focalLength, previous.capture.focalLength) else {
                flush()
                current = [candidate]
                continue
            }

            let joins: Bool
            if let currentVector = candidate.vector,
               let previousVector = previous.vector,
               let anchorVector = anchor.vector,
               let previousDistance = distance(currentVector, previousVector),
               let anchorDistance = distance(currentVector, anchorVector) {
                joins = previousDistance <= maximumPreviousDistance
                    && anchorDistance <= maximumAnchorDistance
            } else {
                joins = gapPrevious <= fallbackMaximumGap
            }

            if joins {
                current.append(candidate)
            } else {
                flush()
                current = [candidate]
            }
        }
        flush()
        return groups
    }

    private static func sameGear(_ a: PhotoFilter.Capture, _ b: PhotoFilter.Capture) -> Bool {
        a.make == b.make && a.camera == b.camera && a.lens == b.lens
    }

    private static func focalCompatible(_ a: Double?, _ b: Double?) -> Bool {
        guard let a, let b else { return true }
        return abs(a - b) <= focalLengthTolerance
    }
}
