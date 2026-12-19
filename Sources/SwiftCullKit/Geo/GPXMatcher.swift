import Foundation

/// Wall-clock timestamp read from EXIF (`YYYY:MM:DD HH:MM:SS`), with optional sub-seconds
/// and the camera's recorded UTC offset (`OffsetTimeOriginal`).
struct GPXWallTime: Equatable, Sendable {
    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int
    var subsecond: Double
    var explicitOffsetSeconds: Int?

    init?(dateString: String, subsecond: String? = nil, offset: String? = nil) {
        let parts = dateString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0 == ":" || $0 == " " || $0 == "-" || $0 == "T" })
            .compactMap { Int($0) }
        guard parts.count >= 5,
              parts[0] > 1900, (1...12).contains(parts[1]), (1...31).contains(parts[2]),
              (0...23).contains(parts[3]), (0...59).contains(parts[4]) else { return nil }
        year = parts[0]
        month = parts[1]
        day = parts[2]
        hour = parts[3]
        minute = parts[4]
        second = parts.count > 5 ? parts[5] : 0
        guard (0...59).contains(second) else { return nil }

        let fractionDigits = (subsecond ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ".", with: "")
            .prefix(6)
        if !fractionDigits.isEmpty, fractionDigits.allSatisfy(\.isNumber),
           let value = Double("0." + fractionDigits) {
            self.subsecond = value
        } else {
            self.subsecond = 0
        }
        if let offset {
            self.explicitOffsetSeconds = GPXWallTime.parseOffset(offset)
        } else {
            self.explicitOffsetSeconds = nil
        }
    }

    /// EXIF offsets use `+08:00`, `-05:30` or `Z`; invalid/empty values fall back to the chosen time zone.
    static func parseOffset(_ raw: String) -> Int? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return nil }
        if value.uppercased() == "Z" { return 0 }
        let sign: Int
        var body = value
        if value.hasPrefix("+") { sign = 1; body.removeFirst() }
        else if value.hasPrefix("-") { sign = -1; body.removeFirst() }
        else { return nil }
        let pieces = body.split(separator: ":")
        let hours: Int
        let minutes: Int
        if pieces.count == 1, body.count == 4 {
            hours = Int(body.prefix(2)) ?? -1
            minutes = Int(body.suffix(2)) ?? -1
        } else {
            hours = Int(pieces.first ?? "") ?? -1
            minutes = pieces.count > 1 ? (Int(pieces[1]) ?? -1) : 0
        }
        guard (0...14).contains(hours), (0...59).contains(minutes) else { return nil }
        return sign * (hours * 3600 + minutes * 60)
    }

    /// Resolves the EXIF wall time to an absolute instant. `clockOffset` is added to correct
    /// a camera body whose clock runs ahead or behind (positive moves the timestamp forward).
    func date(fallbackTimeZone: TimeZone, clockOffset: TimeInterval = 0) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = fallbackTimeZone
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        components.second = second
        let base: Date?
        if let explicitOffsetSeconds {
            // Interpret EXIF wall time with its recorded offset instead of the fallback time zone.
            var gmt = Calendar(identifier: .gregorian)
            gmt.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
            guard let wallAsUTC = gmt.date(from: components) else { return nil }
            base = wallAsUTC.addingTimeInterval(-TimeInterval(explicitOffsetSeconds))
        } else {
            base = calendar.date(from: components)
        }
        guard let base else { return nil }
        return base.addingTimeInterval(subsecond + clockOffset)
    }

    var hasExplicitOffset: Bool { explicitOffsetSeconds != nil }
}

enum GPXTimeResolver {
    static func resolve(_ wall: GPXWallTime?, options: GPXMatchOptions) -> Date? {
        wall?.date(fallbackTimeZone: options.fallbackTimeZone, clockOffset: options.clockOffsetSeconds)
    }
}

struct GPXMatchLocation: Equatable, Sendable {
    var coordinate: PhotoCoordinate
    var elevation: Double?
}

/// Sorted timeline that linearly interpolates between adjacent track points.
struct GPXTimeline: Equatable, Sendable {
    let points: [GPXPoint]

    init(tracks: [GPXTrack]) {
        let flattened = tracks.flatMap(\.timedPoints)
        points = flattened.sorted { ($0.time ?? .distantPast) < ($1.time ?? .distantPast) }
    }

    init(points: [GPXPoint]) {
        self.points = points.filter { $0.time != nil }.sorted {
            ($0.time ?? .distantPast) < ($1.time ?? .distantPast)
        }
    }

    var count: Int { points.count }
    var start: Date? { points.first?.time }
    var end: Date? { points.last?.time }

    var durationText: String {
        guard let start, let end else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .short
        formatter.timeStyle = .short
        if Calendar.current.isDate(start, inSameDayAs: end) {
            return "\(formatter.string(from: start)) – \(Self.timeString(end))"
        }
        return "\(formatter.string(from: start)) – \(formatter.string(from: end))"
    }

    private static func timeString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    /// Returns nil outside the track range or across a gap wider than `maxGap`.
    func location(at date: Date, maxGap: TimeInterval) -> GPXMatchLocation? {
        guard !points.isEmpty, maxGap >= 0 else { return nil }
        guard let firstTime = points.first?.time, let lastTime = points.last?.time else { return nil }
        guard date >= firstTime, date <= lastTime else { return nil }

        // Binary search for the first point at or after `date`.
        var low = 0
        var high = points.count - 1
        while low < high {
            let middle = (low + high) / 2
            if let time = points[middle].time, time < date { low = middle + 1 }
            else { high = middle }
        }
        let right = points[low]
        guard let rightTime = right.time else { return nil }
        if abs(rightTime.timeIntervalSince(date)) < 1e-6 {
            guard let coordinate = right.coordinate else { return nil }
            return GPXMatchLocation(coordinate: coordinate, elevation: right.elevation)
        }
        guard low > 0 else { return nil }
        let left = points[low - 1]
        guard let leftTime = left.time else { return nil }
        let gap = rightTime.timeIntervalSince(leftTime)
        guard gap <= maxGap, gap > 0 else { return nil }
        let fraction = min(1, max(0, date.timeIntervalSince(leftTime) / gap))
        return GPXInterpolator.interpolate(left, right, fraction: fraction)
    }
}

enum GPXInterpolator {
    static func interpolate(_ left: GPXPoint, _ right: GPXPoint, fraction: Double) -> GPXMatchLocation? {
        let t = min(1, max(0, fraction))
        guard let coordinate = PhotoCoordinate(
            latitude: left.latitude + (right.latitude - left.latitude) * t,
            longitude: left.longitude + (right.longitude - left.longitude) * t
        ) else { return nil }
        let elevation: Double?
        if let lhs = left.elevation, let rhs = right.elevation {
            elevation = lhs + (rhs - lhs) * t
        } else {
            elevation = nil
        }
        return GPXMatchLocation(coordinate: coordinate, elevation: elevation)
    }
}

struct GPXMatchOptions: Equatable, Sendable {
    var fallbackTimeZone: TimeZone = .current
    var clockOffsetSeconds: TimeInterval = 0
    var maxGap: TimeInterval = 15 * 60
    var overwriteExisting = false
    var writeAltitude = true
    var supplementPlaceName = false
}

struct GPXPhotoCandidate: Equatable, Sendable {
    let photo: Photo
    let wallTime: GPXWallTime?
    let existing: PhotoCoordinate?
    let existingLocation: String?
}

enum GPXMatchDisposition: Equatable, Sendable {
    case write
    case skippedExisting
    case unmatched
}

struct GPXMatchItem: Equatable, Sendable {
    let photo: Photo
    let captureTime: Date?
    let location: GPXMatchLocation?
    let disposition: GPXMatchDisposition
    let existing: PhotoCoordinate?
    let existingLocation: String?
}

struct GPXMatchPlan: Equatable, Sendable {
    let items: [GPXMatchItem]
    let options: GPXMatchOptions

    var writeItems: [GPXMatchItem] {
        items.filter { $0.disposition == .write && $0.location != nil }
    }
    var writeCount: Int { writeItems.count }
    var skippedCount: Int { items.count { $0.disposition == .skippedExisting } }
    var unmatchedCount: Int { items.count { $0.disposition == .unmatched } }
    var matchedLocations: [GPXMatchLocation] {
        items.compactMap { $0.disposition != .unmatched ? $0.location : nil }
    }
}

enum GPXMatcher {
    static func plan(timeline: GPXTimeline, candidates: [GPXPhotoCandidate],
                     options: GPXMatchOptions) -> GPXMatchPlan {
        let items: [GPXMatchItem] = candidates.map { candidate in
            let time = GPXTimeResolver.resolve(candidate.wallTime, options: options)
            let location = time.flatMap { timeline.location(at: $0, maxGap: options.maxGap) }
            let disposition: GPXMatchDisposition
            if candidate.existing != nil && !options.overwriteExisting {
                disposition = .skippedExisting
            } else if location != nil {
                disposition = .write
            } else {
                disposition = .unmatched
            }
            return GPXMatchItem(photo: candidate.photo, captureTime: time, location: location,
                                disposition: disposition, existing: candidate.existing,
                                existingLocation: candidate.existingLocation)
        }
        return GPXMatchPlan(items: items, options: options)
    }
}
