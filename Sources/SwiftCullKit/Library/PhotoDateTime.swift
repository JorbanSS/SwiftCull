import Foundation

/// Date/time overrides are stored as ISO-8601 local wall time with an explicit UTC offset.
enum PhotoDateTime {
    struct Parsed: Sendable {
        let date: Date
        let timeZone: TimeZone
    }

    static func isoString(from date: Date, timeZone: TimeZone) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let offset = timeZone.secondsFromGMT(for: date)
        let sign = offset < 0 ? "-" : "+"
        let total = abs(offset)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d%@%02d:%02d",
                      c.year ?? 0, c.month ?? 0, c.day ?? 0,
                      c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
                      sign, hours, minutes)
    }

    static func parse(_ value: String) -> Parsed? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count >= 19 else { return nil }
        let main = String(text.prefix(19))
        let parts = main.split(whereSeparator: { $0 == "-" || $0 == ":" || $0 == "T" || $0 == " " })
            .compactMap { Int($0) }
        guard parts.count == 6 else { return nil }
        let rest = String(text.dropFirst(19))
        let offset: Int
        if rest.isEmpty {
            offset = TimeZone.current.secondsFromGMT()
        } else if rest == "Z" || rest == "z" {
            offset = 0
        } else {
            guard let sign = rest.first, sign == "+" || sign == "-" else { return nil }
            let digits = rest.dropFirst().filter(\.isNumber)
            guard digits.count == 2 || digits.count == 4,
                  let hours = Int(digits.prefix(2)) else { return nil }
            let minutes = digits.count == 4 ? Int(digits.suffix(2)) ?? 0 : 0
            guard hours <= 14, minutes < 60 else { return nil }
            offset = (sign == "-" ? -1 : 1) * (hours * 3600 + minutes * 60)
        }
        guard let timeZone = TimeZone(secondsFromGMT: offset) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                        hour: parts[3], minute: parts[4], second: parts[5])
        guard let date = calendar.date(from: components) else { return nil }
        return Parsed(date: date, timeZone: timeZone)
    }

    static func capture(_ base: PhotoFilter.Capture, dateTime: String?) -> PhotoFilter.Capture {
        guard let dateTime, !dateTime.isEmpty, let parsed = parse(dateTime) else { return base }
        return capture(base, date: parsed.date, timeZone: parsed.timeZone)
    }

    static func capture(_ base: PhotoFilter.Capture, date: Date, timeZone: TimeZone) -> PhotoFilter.Capture {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let day = String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
        let taken = String(format: "%04d:%02d:%02d %02d:%02d:%02d",
                           c.year ?? 0, c.month ?? 0, c.day ?? 0,
                           c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
        return base.withDateTime(day: day, taken: taken)
    }

    static func date(from capture: PhotoFilter.Capture?, timeZone: TimeZone) -> Date? {
        guard let capture else { return nil }
        let raw = capture.taken.isEmpty ? capture.day : capture.taken
        guard !raw.isEmpty else { return nil }
        let text = String(raw.prefix(19))
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == ":" || $0 == "T" || $0 == " " })
            .compactMap { Int($0) }
        guard parts.count >= 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = DateComponents(year: parts[0], month: parts[1], day: parts[2])
        if parts.count >= 5 {
            components.hour = parts[3]
            components.minute = parts[4]
        }
        if parts.count >= 6 { components.second = parts[5] }
        return calendar.date(from: components)
    }

    static func display(_ iso: String) -> String? {
        guard let parsed = parse(iso) else { return nil }
        return display(date: parsed.date, timeZone: parsed.timeZone)
    }

    static func display(date: Date, timeZone: TimeZone) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let text = date.formatted(.verbatim(
            "\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日 \(weekday: .wide)  \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "zh_CN"), timeZone: timeZone, calendar: calendar))
        return "\(text)（\(offsetText(timeZone, at: date))）"
    }

    static func offsetText(_ timeZone: TimeZone, at date: Date) -> String {
        let offset = timeZone.secondsFromGMT(for: date)
        guard offset != 0 else { return "UTC" }
        let sign = offset < 0 ? "-" : "+"
        let total = abs(offset)
        return String(format: "UTC%@%02d:%02d", sign, total / 3600, (total % 3600) / 60)
    }

    static func zoneLabel(_ timeZone: TimeZone, at date: Date) -> String {
        let offset = offsetText(timeZone, at: date)
        let id = timeZone.identifier
        if id.hasPrefix("GMT") || id.hasPrefix("UTC") { return offset }
        return "\(id)（\(offset)）"
    }

    static func zones(including included: TimeZone) -> [TimeZone] {
        var result = TimeZone.knownTimeZoneIdentifiers.compactMap { TimeZone(identifier: $0) }
        if !result.contains(where: { $0.identifier == included.identifier }) {
            result.insert(included, at: 0)
        }
        return result.sorted {
            let locale = Locale(identifier: "zh_CN")
            let left = $0.localizedName(for: .standard, locale: locale) ?? $0.identifier
            let right = $1.localizedName(for: .standard, locale: locale) ?? $1.identifier
            return left < right
        }
    }
}
