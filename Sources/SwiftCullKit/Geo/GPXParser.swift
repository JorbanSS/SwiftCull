import Foundation

struct GPXPoint: Codable, Equatable, Sendable {
    var latitude: Double
    var longitude: Double
    var elevation: Double?
    var time: Date?

    var coordinate: PhotoCoordinate? {
        PhotoCoordinate(latitude: latitude, longitude: longitude)
    }
}

struct GPXTrack: Codable, Equatable, Sendable {
    var name: String?
    var points: [GPXPoint]

    var timedPoints: [GPXPoint] {
        points.filter { $0.time != nil }.sorted {
            guard let lhs = $0.time, let rhs = $1.time else { return false }
            return lhs < rhs
        }
    }
}

enum GPXParserError: LocalizedError, Equatable {
    case invalidXML(String)
    case noValidPoints(String)

    var errorDescription: String? {
        switch self {
        case .invalidXML(let name): "\(name) 不是有效的 GPX 文件。"
        case .noValidPoints(let name): "\(name) 中没有可用的轨迹点。"
        }
    }
}

/// Pure Foundation GPX 1.0 / 1.1 reader. Supports `<trkpt>` and `<rtept>`, multiple segments,
/// optional elevation and ISO-8601 UTC timestamps. Invalid coordinates are discarded and
/// timed points are sorted chronologically.
enum GPXParser {
    static func parse(data: Data, sourceName: String = "GPX") throws -> [GPXTrack] {
        let delegate = Delegate(sourceName: sourceName)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        let succeeded = parser.parse()
        if delegate.sawGPX == false {
            if !succeeded { throw GPXParserError.invalidXML(sourceName) }
            throw GPXParserError.invalidXML(sourceName)
        }
        if let error = delegate.error { throw error }
        let tracks = delegate.finish()
        guard tracks.contains(where: { !$0.points.isEmpty }) else {
            throw GPXParserError.noValidPoints(sourceName)
        }
        return tracks
    }

    static func parse(url: URL) throws -> [GPXTrack] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw FileIssue("无法读取 \(url.lastPathComponent)：\(error.localizedDescription)")
        }
        let ext = url.pathExtension.lowercased()
        if ext == "csv" || ext == "tsv" {
            return try FootprintCSVParser.parse(data: data, sourceName: url.lastPathComponent)
        }
        return try parse(data: data, sourceName: url.lastPathComponent)
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        let sourceName: String
        var error: GPXParserError?
        var sawGPX = false

        private struct WorkingTrack {
            var name: String?
            var points: [GPXPoint] = []
        }

        private var tracks: [WorkingTrack] = []
        private var route: WorkingTrack?
        private var currentPoint: GPXPoint?
        private var currentElement = ""
        private var text = ""
        private var inRoute = false
        private var sawRoutePoint = false

        init(sourceName: String) {
            self.sourceName = sourceName
        }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            let name = Self.localName(elementName)
            currentElement = name
            text = ""
            switch name {
            case "gpx":
                sawGPX = true
            case "trk":
                tracks.append(WorkingTrack())
            case "rte":
                inRoute = true
                route = WorkingTrack()
                sawRoutePoint = false
            case "trkpt":
                guard let point = makePoint(attributeDict) else { return }
                if tracks.isEmpty { tracks.append(WorkingTrack()) }
                currentPoint = point
            case "rtept":
                guard let point = makePoint(attributeDict) else { return }
                if route == nil { route = WorkingTrack() }
                inRoute = true
                currentPoint = point
            case "ele", "time", "name":
                break
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            text += string
        }

        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
            if let value = String(data: CDATABlock, encoding: .utf8) { text += value }
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?) {
            let name = Self.localName(elementName)
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "ele":
                if var point = currentPoint, let elevation = Double(value), elevation.isFinite {
                    point.elevation = elevation
                    currentPoint = point
                }
            case "time":
                if var point = currentPoint, let date = GPXDate.parse(value) {
                    point.time = date
                    currentPoint = point
                }
            case "name":
                if currentPoint == nil, !value.isEmpty {
                    if inRoute {
                        if route?.name == nil { route?.name = value }
                    } else if !tracks.isEmpty, tracks[tracks.count - 1].name == nil {
                        tracks[tracks.count - 1].name = value
                    }
                }
            case "trkpt":
                if let point = currentPoint {
                    if tracks.isEmpty { tracks.append(WorkingTrack()) }
                    tracks[tracks.count - 1].points.append(point)
                }
                currentPoint = nil
            case "rtept":
                if let point = currentPoint {
                    if route == nil { route = WorkingTrack() }
                    route?.points.append(point)
                    sawRoutePoint = true
                }
                currentPoint = nil
            case "rte":
                if let route, !route.points.isEmpty {
                    var copy = route
                    copy.name = copy.name ?? "路线"
                    tracks.append(copy)
                }
                route = nil
                inRoute = false
                sawRoutePoint = false
            default:
                break
            }
            text = ""
            currentElement = ""
        }

        func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {
            if error == nil { error = .invalidXML(sourceName) }
        }

        func finish() -> [GPXTrack] {
            // A route left open at EOF is still valid GPX.
            if let route, sawRoutePoint, !route.points.isEmpty { tracks.append(route) }
            return tracks.compactMap { working in
                guard !working.points.isEmpty else { return nil }
                let timed = working.points.filter { $0.time != nil }.sorted {
                    guard let lhs = $0.time, let rhs = $1.time else { return false }
                    return lhs < rhs
                }
                let untimed = working.points.filter { $0.time == nil }
                let points = timed + untimed
                guard !points.isEmpty else { return nil }
                return GPXTrack(name: working.name, points: points)
            }
        }

        private func makePoint(_ attributes: [String: String]) -> GPXPoint? {
            var latitudeValue: String?
            var longitudeValue: String?
            for (key, value) in attributes {
                switch Self.localName(key).lowercased() {
                case "lat": latitudeValue = value
                case "lon": longitudeValue = value
                default: break
                }
            }
            guard let latitudeText = latitudeValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let longitudeText = longitudeValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let latitude = Double(latitudeText), let longitude = Double(longitudeText),
                  PhotoCoordinate(latitude: latitude, longitude: longitude) != nil else { return nil }
            return GPXPoint(latitude: latitude, longitude: longitude, elevation: nil, time: nil)
        }

        private static func localName(_ name: String) -> String {
            if let colon = name.lastIndex(of: ":") { return String(name[name.index(after: colon)...]) }
            return name
        }
    }
}

/// Parses the ISO-8601 timestamps found in GPX files (UTC or explicit offset, with or without fractions).
enum GPXDate {
    static func parse(_ value: String) -> Date? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tIndex = text.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return nil }
        let datePart = text[..<tIndex]
        var timeAndZone = text[text.index(after: tIndex)...]
        var offsetSeconds = 0
        if let last = timeAndZone.last, last == "Z" || last == "z" {
            timeAndZone = timeAndZone.dropLast()
        } else {
            var zoneStart: Substring.Index?
            for index in timeAndZone.indices {
                let character = timeAndZone[index]
                if (character == "+" || character == "-"),
                   timeAndZone.distance(from: timeAndZone.startIndex, to: index) >= 8 {
                    zoneStart = index
                    break
                }
            }
            if let zoneStart {
                let zone = String(timeAndZone[zoneStart...])
                guard let parsed = GPXWallTime.parseOffset(zone) else { return nil }
                offsetSeconds = parsed
                timeAndZone = timeAndZone[..<zoneStart]
            }
        }
        let datePieces = datePart.split(separator: "-").compactMap { Int($0) }
        guard datePieces.count == 3 else { return nil }
        var timeText = String(timeAndZone)
        var fraction = 0.0
        if let dot = timeText.firstIndex(of: ".") {
            let fractionText = String(timeText[timeText.index(after: dot)...])
            timeText = String(timeText[..<dot])
            if !fractionText.isEmpty, fractionText.allSatisfy(\.isNumber), let parsed = Double("0." + fractionText) {
                fraction = parsed
            }
        }
        let timePieces = timeText.split(separator: ":").compactMap { Int($0) }
        guard timePieces.count >= 2, timePieces.count <= 3 else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        var components = DateComponents()
        components.year = datePieces[0]
        components.month = datePieces[1]
        components.day = datePieces[2]
        components.hour = timePieces[0]
        components.minute = timePieces[1]
        components.second = timePieces.count > 2 ? timePieces[2] : 0
        guard let base = calendar.date(from: components) else { return nil }
        return base.addingTimeInterval(fraction - TimeInterval(offsetSeconds))
    }

    static func string(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = .gmt
        return formatter.string(from: date)
    }
}
