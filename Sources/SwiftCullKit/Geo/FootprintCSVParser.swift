import CoreFoundation
import Foundation

/// Reads footprint history CSV exports (for example from 人生点点 or 一生足迹).
/// Column names are matched generically (Chinese/English aliases), delimiters and text encodings
/// are detected, and rows without a usable coordinate are ignored.
enum FootprintCSVParser {
    static func parse(url: URL) throws -> [GPXTrack] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw FileIssue("无法读取 \(url.lastPathComponent)：\(error.localizedDescription)")
        }
        return try parse(data: data, sourceName: url.lastPathComponent)
    }

    static func parse(data: Data, sourceName: String = "CSV") throws -> [GPXTrack] {
        guard let decoded = decode(data) else {
            throw GPXParserError.noValidPoints(sourceName)
        }
        let text = decoded.hasPrefix("\u{FEFF}") ? String(decoded.dropFirst()) : decoded
        let delimiter = detectDelimiter(in: text)
        let rows = parseRows(text, delimiter: delimiter)
        guard !rows.isEmpty else { throw GPXParserError.noValidPoints(sourceName) }

        let header = rows[0]
        var map = columnMap(for: header)
        let headerHasRoles = map.hasAnyRole
        let dataRows: [[String]]
        if map.latitude != nil && map.longitude != nil {
            dataRows = Array(rows.dropFirst())
        } else if map.coordinate != nil {
            dataRows = Array(rows.dropFirst())
        } else if headerHasRoles {
            map = inferColumns(rows: Array(rows.dropFirst()), into: map)
            dataRows = Array(rows.dropFirst())
        } else {
            map = inferColumns(rows: rows, into: map)
            dataRows = rows
        }

        guard map.latitude != nil || map.longitude != nil || map.coordinate != nil else {
            throw GPXParserError.noValidPoints(sourceName)
        }

        var points: [GPXPoint] = []
        points.reserveCapacity(dataRows.count)
        for row in dataRows {
            guard let point = makePoint(from: row, map: map) else { continue }
            points.append(point)
        }
        guard !points.isEmpty else { throw GPXParserError.noValidPoints(sourceName) }

        let timed = points.filter { $0.time != nil }.sorted {
            ($0.time ?? .distantPast) < ($1.time ?? .distantPast)
        }
        let untimed = points.filter { $0.time == nil }
        let ordered = timed + untimed
        let name = (sourceName as NSString).deletingPathExtension
        return [GPXTrack(name: name, points: ordered)]
    }

    // MARK: - Text decoding

    private static func decode(_ data: Data) -> String? {
        if data.isEmpty { return nil }
        if let text = String(data: data, encoding: .utf8) { return text }
        if data.count >= 2 {
            let bom = [UInt8](data.prefix(2))
            if bom == [0xFF, 0xFE] || bom == [0xFE, 0xFF] {
                if let text = String(data: data, encoding: .utf16) { return text }
            }
        }
        if let text = String(data: data, encoding: .utf16LittleEndian), text.contains(",") || text.contains("\t") {
            return text
        }
        let gbRaw = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        let gbEncoding = String.Encoding(rawValue: gbRaw)
        if let text = String(data: data, encoding: gbEncoding) { return text }
        if let text = String(data: data, encoding: .utf16BigEndian) { return text }
        return nil
    }

    // MARK: - CSV tokenization

    private static func detectDelimiter(in text: String) -> Character {
        let candidates: [Character] = [",", "\t", ";", "|"]
        var totals: [Character: Int] = [:]
        let lines = text.split(whereSeparator: \.isNewline).prefix(8)
        for candidate in candidates {
            var count = 0
            for line in lines {
                var inQuotes = false
                for character in line {
                    if character == "\"" { inQuotes.toggle() }
                    else if character == candidate, !inQuotes { count += 1 }
                }
            }
            totals[candidate] = count
        }
        return candidates.max { (totals[$0] ?? 0) < (totals[$1] ?? 0) } ?? ","
    }

    private static func parseRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let characters = Array(text)
        var index = 0

        func finishField() {
            row.append(field)
            field = ""
        }
        func finishRow() {
            finishField()
            if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                rows.append(row)
            }
            row = []
        }

        while index < characters.count {
            let character = characters[index]
            if inQuotes {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(character)
                }
            } else if character == "\"" {
                inQuotes = true
            } else if character == delimiter {
                finishField()
            } else if character == "\n" {
                finishRow()
            } else if character == "\r" {
                if index + 1 >= characters.count || characters[index + 1] != "\n" {
                    finishRow()
                }
            } else {
                field.append(character)
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            finishRow()
        }
        return rows
    }

    // MARK: - Header matching

    private enum Role: Hashable {
        case latitude, longitude, time, date, altitude, name, coordinate
    }

    private struct ColumnMap {
        var latitude: Int?
        var longitude: Int?
        var time: Int?
        var date: Int?
        var altitude: Int?
        var name: Int?
        var coordinate: Int?

        var hasAnyRole: Bool {
            latitude != nil || longitude != nil || time != nil || date != nil
                || altitude != nil || name != nil || coordinate != nil
        }
    }

    private static func aliases(for raw: String) -> (Role, Int)? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\u{FEFF}", with: "")
            .replacingOccurrences(of: "（", with: "(")
            .replacingOccurrences(of: "）", with: ")")
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
        guard !normalized.isEmpty else { return nil }

        if ["坐标", "坐标点", "经纬度", "经纬度坐标", "位置坐标", "gps坐标",
            "coordinate", "coordinates", "latlng", "lonlat", "latlon"].contains(where: { normalized.contains($0) })
            || normalized == "gps" {
            return (.coordinate, 90)
        }
        if normalized.contains("纬度") || normalized == "lat" || normalized == "latitude"
            || normalized.contains("latitude") || normalized == "y" {
            return (.latitude, 100)
        }
        if normalized.contains("经度") || normalized == "lon" || normalized == "lng"
            || normalized == "long" || normalized == "longitude" || normalized.contains("longitude")
            || normalized == "x" {
            return (.longitude, 100)
        }
        if normalized.contains("高度") || normalized.contains("海拔") || normalized.contains("高程")
            || normalized == "alt" || normalized == "ele" || normalized == "elevation"
            || normalized.contains("altitude") {
            return (.altitude, 90)
        }
        if normalized.contains("时间") || normalized.contains("date time")
            || normalized == "time" || normalized == "datetime" || normalized == "timestamp"
            || normalized == "localtime" || normalized == "utc" || normalized == "时间戳" {
            return (.time, 95)
        }
        if normalized.contains("日期") || normalized == "date" || normalized == "day" {
            return (.date, 90)
        }
        if ["地点", "位置", "地址", "地名", "名称", "城市", "省份", "国家", "地区",
            "位置名称", "详细地址", "详细位置", "location", "address", "place", "name",
            "poi", "city", "province", "country"].contains(where: { normalized == $0 || normalized.contains($0) }) {
            return (.name, 70)
        }
        return nil
    }

    private static func columnMap(for row: [String]) -> ColumnMap {
        var map = ColumnMap()
        var scores: [Role: Int] = [:]
        for (index, cell) in row.enumerated() {
            guard let (role, score) = aliases(for: cell) else { continue }
            if let existing = scores[role], existing >= score { continue }
            scores[role] = score
            switch role {
            case .latitude: map.latitude = index
            case .longitude: map.longitude = index
            case .time: map.time = index
            case .date: map.date = index
            case .altitude: map.altitude = index
            case .name: map.name = index
            case .coordinate: map.coordinate = index
            }
        }
        return map
    }

    private static func inferColumns(rows: [[String]], into existing: ColumnMap) -> ColumnMap {
        var map = existing
        let sample = Array(rows.prefix(60))
        guard !sample.isEmpty else { return map }
        let maxColumns = sample.map(\.count).max() ?? 0
        guard maxColumns > 0 else { return map }

        struct NumericColumn {
            let index: Int
            let values: [Double]
            let maxAbs: Double
            let latitudeValid: Bool
            let longitudeValid: Bool
        }

        let reserved = Set([map.time, map.date, map.altitude, map.latitude, map.longitude, map.name]
            .compactMap { $0 })
        var numeric: [NumericColumn] = []
        for column in 0..<maxColumns where !reserved.contains(column) {
            var values: [Double] = []
            for row in sample where column < row.count {
                if let value = coordinateValue(row[column]) { values.append(value) }
            }
            guard !values.isEmpty, values.count * 2 >= sample.count else { continue }
            numeric.append(NumericColumn(index: column, values: values,
                                         maxAbs: values.map(abs).max() ?? 0,
                                         latitudeValid: values.allSatisfy { abs($0) <= 90 },
                                         longitudeValid: values.allSatisfy { abs($0) <= 180 }))
        }

        if map.latitude == nil && map.longitude == nil {
            if let lon = numeric.first(where: { $0.longitudeValid && $0.maxAbs > 90 }) {
                map.longitude = lon.index
                if let lat = numeric.first(where: { $0.index != lon.index && $0.latitudeValid }) {
                    map.latitude = lat.index
                }
            } else if numeric.count >= 2, numeric[0].latitudeValid || numeric[1].latitudeValid {
                map.latitude = numeric[0].index
                map.longitude = numeric[1].index
            } else if let single = numeric.first {
                if single.longitudeValid { map.longitude = single.index }
                if single.latitudeValid { map.latitude = single.index }
            }
        } else if map.latitude == nil {
            map.latitude = numeric.first(where: { $0.index != map.longitude && $0.latitudeValid })?.index
        } else if map.longitude == nil {
            map.longitude = numeric.first(where: { $0.index != map.latitude && $0.longitudeValid })?.index
        }

        if map.time == nil && map.date == nil {
            let excluded = Set([map.latitude, map.longitude, map.altitude, map.name].compactMap { $0 })
            for column in 0..<maxColumns where !excluded.contains(column) {
                var parsed = 0
                var nonEmpty = 0
                for row in sample where column < row.count {
                    let cell = row[column].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cell.isEmpty else { continue }
                    nonEmpty += 1
                    if parseDate(cell) != nil { parsed += 1 }
                }
                if nonEmpty > 0, parsed * 2 >= nonEmpty {
                    map.time = column
                    break
                }
            }
        }
        return map
    }

    // MARK: - Row parsing

    private static func makePoint(from row: [String], map: ColumnMap) -> GPXPoint? {
        var latitude: Double?
        var longitude: Double?
        var time: Date?
        var elevation: Double?

        if let coordinateColumn = map.coordinate, coordinateColumn < row.count,
           let pair = coordinatePair(row[coordinateColumn]) {
            latitude = pair.latitude
            longitude = pair.longitude
        }
        if let latitudeColumn = map.latitude, latitudeColumn < row.count {
            latitude = coordinateValue(row[latitudeColumn])
        }
        if let longitudeColumn = map.longitude, longitudeColumn < row.count {
            longitude = coordinateValue(row[longitudeColumn])
        }
        guard let latitude, let longitude,
              PhotoCoordinate(latitude: latitude, longitude: longitude) != nil else { return nil }

        if let timeColumn = map.time, timeColumn < row.count {
            let timeText = row[timeColumn].trimmingCharacters(in: .whitespacesAndNewlines)
            if !timeText.isEmpty {
                time = parseDate(timeText)
                if time == nil, let dateColumn = map.date, dateColumn < row.count {
                    let dateText = row[dateColumn].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !dateText.isEmpty {
                        time = parseDate(dateText + " " + timeText)
                    }
                }
            }
        }
        if time == nil, let dateColumn = map.date, dateColumn < row.count {
            time = parseDate(row[dateColumn])
        }
        if let altitudeColumn = map.altitude, altitudeColumn < row.count {
            elevation = elevationValue(row[altitudeColumn])
        }
        return GPXPoint(latitude: latitude, longitude: longitude, elevation: elevation, time: time)
    }

    private static func coordinateValue(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        // Strip wrapping quotes often present in CSV exports.
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
        guard !text.isEmpty else { return nil }

        var sign = 1.0
        let directions: [(String, Double)] = [("n", 1), ("s", -1), ("e", 1), ("w", -1),
                                              ("北", 1), ("南", -1), ("东", 1), ("西", -1)]
        for (symbol, directionSign) in directions {
            if text.lowercased().hasPrefix(symbol) {
                sign = directionSign
                text = String(text.dropFirst(symbol.count)).trimmingCharacters(in: .whitespaces)
                break
            } else if text.lowercased().hasSuffix(symbol) {
                sign = directionSign
                text = String(text.dropLast(symbol.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }
        if let value = Double(text) { return value * sign }

        // Degrees / minutes / seconds such as 25°12'30.5".
        let hasDegrees = text.contains("°") || text.contains("º")
        if hasDegrees {
            let parts = text
                .replacingOccurrences(of: "°", with: " ")
                .replacingOccurrences(of: "º", with: " ")
                .replacingOccurrences(of: "'", with: " ")
                .replacingOccurrences(of: "’", with: " ")
                .replacingOccurrences(of: "\"", with: " ")
                .replacingOccurrences(of: "”", with: " ")
                .split(whereSeparator: \.isWhitespace)
                .compactMap { Double($0) }
            if let first = parts.first, !parts.isEmpty {
                let minutes = parts.count > 1 ? parts[1] : 0
                let seconds = parts.count > 2 ? parts[2] : 0
                return (first + minutes / 60 + seconds / 3600) * sign
            }
        }
        return nil
    }

    private static func coordinatePair(_ raw: String) -> (latitude: Double, longitude: Double)? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "()（）[]【】"))
        let parts = trimmed
            .components(separatedBy: CharacterSet(charactersIn: ",，;；/ "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard parts.count >= 2,
              let first = coordinateValue(parts[0]),
              let second = coordinateValue(parts[1]) else { return nil }

        let firstIsLongitude = parts[0].lowercased().contains("e") || parts[0].contains("东")
            || parts[0].contains("西")
        let secondIsLatitude = parts[1].lowercased().contains("n") || parts[1].lowercased().contains("s")
            || parts[1].contains("北") || parts[1].contains("南")
        if firstIsLongitude || secondIsLatitude {
            return validPair(latitude: second, longitude: first)
        }
        if abs(first) > 90, abs(second) <= 90 {
            return validPair(latitude: second, longitude: first)
        }
        return validPair(latitude: first, longitude: second)
            ?? validPair(latitude: second, longitude: first)
    }

    private static func validPair(latitude: Double, longitude: Double) -> (latitude: Double, longitude: Double)? {
        PhotoCoordinate(latitude: latitude, longitude: longitude) == nil ? nil : (latitude, longitude)
    }

    private static func elevationValue(_ raw: String) -> Double? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = text.replacingOccurrences(of: "m", with: "")
            .replacingOccurrences(of: "M", with: "")
            .replacingOccurrences(of: "米", with: "")
            .trimmingCharacters(in: .whitespaces)
        guard let value = Double(text), value.isFinite else { return nil }
        return value
    }

    // MARK: - Date parsing

    private static func parseDate(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if text.allSatisfy({ $0.isNumber }), let number = Double(text) {
            switch text.count {
            case 10: return Date(timeIntervalSince1970: number)
            case 13: return Date(timeIntervalSince1970: number / 1000)
            case 8: return parseWithFormats([text], formats: ["yyyyMMdd", "yyyy/MM/dd"])
            case 14: return parseWithFormats([text], formats: ["yyyyMMddHHmmss"])
            default: break
            }
        }

        if text.hasSuffix("Z") || text.hasSuffix("z") || hasExplicitOffset(text) {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) { return date }
            let plain = ISO8601DateFormatter()
            plain.formatOptions = [.withInternetDateTime]
            if let date = plain.date(from: text) { return date }
        }

        let normalized = text
            .replacingOccurrences(of: "年", with: "-")
            .replacingOccurrences(of: "月", with: "-")
            .replacingOccurrences(of: "日", with: " ")
            .replacingOccurrences(of: "时", with: ":")
            .replacingOccurrences(of: "分", with: ":")
            .replacingOccurrences(of: "秒", with: "")
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "T", with: " ")
            .replacingOccurrences(of: "t", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = normalized.trimmingCharacters(in: CharacterSet(charactersIn: ":"))

        let formats = [
            "yyyy-MM-dd HH:mm:ss.SSS",
            "yyyy-MM-dd HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "yyyy-MM-dd",
            "yyyy-M-d H:mm:ss",
            "yyyy-M-d H:mm",
            "yyyy-M-d",
            "yyyy-MM-dd HH:mm:ss Z",
            "yyyy-MM-dd HH:mm:ssZ",
            "yyyy/MM/dd HH:mm:ss.SSS",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy/MM/dd HH:mm",
            "yyyy/MM/dd",
            "yyyy/M/d H:mm:ss",
            "yyyy/M/d H:mm",
            "yyyy/M/d",
            "yyyy/MM/dd HH:mm:ss Z",
            "yyyy/MM/dd HH:mm:ssZ",
            "yyyy.MM.dd HH:mm:ss",
            "yyyy.MM.dd HH:mm",
            "yyyy.MM.dd",
            "MM/dd/yyyy HH:mm:ss",
            "MM/dd/yyyy",
            "yyyyMMdd HHmmss"
        ]
        return parseWithFormats([cleaned], formats: formats)
    }

    private static func parseWithFormats(_ texts: [String], formats: [String]) -> Date? {
        for text in texts {
            for format in formats {
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.timeZone = .current
                formatter.dateFormat = format
                formatter.isLenient = false
                if let date = formatter.date(from: text) { return date }
            }
        }
        return nil
    }

    private static func hasExplicitOffset(_ text: String) -> Bool {
        guard text.count > 16 else { return false }
        for index in text.indices.dropFirst(10) {
            let character = text[index]
            if character == "+" || character == "-" {
                let remainder = text[index...].dropFirst()
                let digits = remainder.prefix { $0.isNumber || $0 == ":" }
                if digits.count >= 4 { return true }
            }
        }
        return false
    }
}
