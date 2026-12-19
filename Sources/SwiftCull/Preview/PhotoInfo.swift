import Foundation
import ImageIO

struct PhotoInfo: Codable, Sendable {
    var camera = ""
    var lens = ""
    var date = ""
    var dimensions = ""
    var megapixels = ""
    var iso = "—"
    var focal = "—"
    var aperture = "—"
    var shutter = "—"
    var compensation = "—"
    var latitude: Double?
    var longitude: Double?
    var embeddedAddress: PhotoAddress?
    var details: [String: String] = [:]

    var overlayParameters: String {
        let values = [iso, focal, aperture, shutter]
        guard values.allSatisfy({ !$0.isEmpty && $0 != "—" }) else { return "" }
        return values.joined(separator: " · ")
    }

    /// Lightweight metadata for Photos library assets before their original is fetched.
    init(creationDate: Date?, pixelWidth: Int, pixelHeight: Int,
         latitude: Double?, longitude: Double?) {
        if let creationDate {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.dateFormat = "yyyy年M月d日 EEEE HH:mm"
            date = formatter.string(from: creationDate)
        }
        if pixelWidth > 0, pixelHeight > 0 {
            dimensions = "\(pixelWidth) × \(pixelHeight)"
            let mp = Double(pixelWidth) * Double(pixelHeight) / 1_000_000
            if mp >= 0.1 { megapixels = mp.formatted(.number.precision(.fractionLength(0...1))) + " MP" }
        }
        if let latitude, let longitude, abs(latitude) <= 90, abs(longitude) <= 180 {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    init(source: CGImageSource) {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return }
        let tiff = props["{TIFF}"] as? [String: Any] ?? [:]
        let exif = props["{Exif}"] as? [String: Any] ?? [:]
        let aux = props["{ExifAux}"] as? [String: Any] ?? [:]
        let model = (tiff["Model"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let make = (tiff["Make"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        camera = model.isEmpty ? make : model
        if make == "Apple", !model.isEmpty, !model.hasPrefix(make) { camera = "\(make) \(model)" }
        lens = exif["LensModel"] as? String ?? aux["LensModel"] as? String ?? ""
        if let original = exif["DateTimeOriginal"] as? String ?? tiff["DateTime"] as? String {
            date = Self.dateString(original)
        }
        if let w = props["PixelWidth"] as? Int, let h = props["PixelHeight"] as? Int {
            let rotated = (props["Orientation"] as? Int ?? 1) >= 5
            dimensions = rotated ? "\(h) × \(w)" : "\(w) × \(h)"
            let mp = Double(w) * Double(h) / 1_000_000
            if mp >= 0.1 { megapixels = mp.formatted(.number.precision(.fractionLength(0...1))) + " MP" }
        }
        func number(_ n: Double) -> String { n.formatted(.number.grouping(.never).precision(.fractionLength(0...2))) }
        if let value = exif["FocalLength"] as? Double, value > 0 { focal = "\(number(value))mm" }
        if let f = exif["FNumber"] as? Double, f > 0 { aperture = "ƒ/\(number(f))" }
        if let t = exif["ExposureTime"] as? Double, t > 0 {
            shutter = t < 0.5 ? "1/\(number((1/t).rounded()))s" : "\(number(t))s"
        }
        if let value = (exif["ISOSpeedRatings"] as? [Int])?.first { iso = "ISO\(value)" }
        if let ev = exif["ExposureBiasValue"] as? Double { compensation = "\(ev > 0 ? "+" : "")\(number(ev)) EV" }

        if let n = exif["FocalLenIn35mmFilm"] as? Int, n > 0 { details["等效焦距"] = "\(n) mm" }
        if let n = exif["ExposureProgram"] as? Int {
            details["拍摄模式"] = [1: "手动", 2: "程序自动", 3: "光圈优先", 4: "快门优先",
                                5: "创意模式", 6: "运动", 7: "人像", 8: "风景"][n]
        }
        if let n = exif["MeteringMode"] as? Int {
            details["测光方式"] = [1: "平均测光", 2: "中央重点", 3: "点测光", 4: "多点测光", 5: "矩阵测光", 6: "局部测光"][n]
        }
        if let n = exif["WhiteBalance"] as? Int { details["白平衡"] = [0: "自动", 1: "手动"][n] }
        if let n = exif["Flash"] as? Int { details["闪光灯"] = n & 1 == 1 ? "已闪光" : "未闪光" }
        if let profile = props["ProfileName"] as? String { details["色彩空间"] = profile }
        if let gps = props["{GPS}"] as? [String: Any], let lat = gps["Latitude"] as? Double,
           let lon = gps["Longitude"] as? Double, abs(lat) <= 90, abs(lon) <= 180 {
            latitude = gps["LatitudeRef"] as? String == "S" ? -abs(lat) : lat
            longitude = gps["LongitudeRef"] as? String == "W" ? -abs(lon) : lon
        }
        if let iptc = props["{IPTC}"] as? [String: Any],
           let value = iptc["SubLocation"] as? String ?? iptc["Sub-location"] as? String {
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                embeddedAddress = PhotoAddress(formatted: text, latitude: latitude, longitude: longitude)
            }
        }
    }

    private static func dateString(_ input: String) -> String {
        let parts = input.split(whereSeparator: { $0 == ":" || $0 == " " }).compactMap { Int($0) }
        guard parts.count >= 5 else { return "" }
        let calendar = Calendar(identifier: .gregorian)
        let components = DateComponents(calendar: calendar, timeZone: .gmt, year: parts[0], month: parts[1],
                                        day: parts[2], hour: parts[3], minute: parts[4])
        guard let date = components.date else { return "" }
        return date.formatted(.verbatim("\(year: .defaultDigits)年\(month: .defaultDigits)月\(day: .defaultDigits)日 \(weekday: .wide)  \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)",
            locale: Locale(identifier: "zh_CN"), timeZone: .gmt, calendar: calendar))
    }
}
