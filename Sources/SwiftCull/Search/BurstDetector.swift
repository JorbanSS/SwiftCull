import Foundation

struct BurstGroup: Equatable, Sendable {
    let id: URL
    let members: [Photo]

    var cover: Photo { members[0] }
    var count: Int { members.count }
}

enum BurstDetector {
    static let minimumFrames = 3
    static let maximumGap: TimeInterval = 2
    static let minimumSimilarity: Float = 0.78

    static func timestamp(_ capture: PhotoFilter.Capture) -> Double? {
        timestamp(capture.taken)
    }

    static func timestamp(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"^(\d{4})[:\-/](\d{1,2})[:\-/](\d{1,2})[ T](\d{1,2}):(\d{1,2}):(\d{1,2})(?:\.(\d+))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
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
        return date.timeIntervalSince1970 + subsecond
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

    /// Walks the library in display order, joining consecutive frames from the same camera
    /// captured within a short interval. When feature prints are available they guard the join.
    static func groups(photos: [Photo],
                       captures: [URL: PhotoFilter.Capture],
                       vector: (URL) -> [Float]? = { _ in nil },
                       minimumFrames: Int = minimumFrames,
                       maximumGap: TimeInterval = maximumGap,
                       minimumSimilarity: Float = minimumSimilarity) -> [BurstGroup] {
        var groups: [BurstGroup] = []
        var current: [Photo] = []
        var previousTime: Double?
        var previousCamera: String?

        func flush() {
            if current.count >= minimumFrames {
                groups.append(BurstGroup(id: current[0].id, members: current))
            }
            current = []
        }

        for photo in photos {
            guard let capture = captures[photo.id], !capture.camera.isEmpty,
                  let time = timestamp(capture) else {
                flush()
                previousTime = nil
                previousCamera = nil
                continue
            }

            var joins = false
            if let previousTime, previousCamera == capture.camera, let last = current.last {
                let gap = time - previousTime
                if gap >= 0, gap <= maximumGap {
                    if let a = vector(last.id), let b = vector(photo.id) {
                        joins = cosine(a, b) >= minimumSimilarity
                    } else {
                        joins = true
                    }
                }
            }

            if joins {
                current.append(photo)
            } else {
                flush()
                current = [photo]
            }
            previousTime = time
            previousCamera = capture.camera
        }
        flush()
        return groups
    }
}
