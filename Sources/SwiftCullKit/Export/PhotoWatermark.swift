import Foundation
import CoreGraphics

struct WatermarkColor: Codable, Equatable, Sendable {
    var red: Double
    var green: Double
    var blue: Double
    var alpha: Double

    static let white = WatermarkColor(red: 1, green: 1, blue: 1, alpha: 1)
    static let black = WatermarkColor(red: 0, green: 0, blue: 0, alpha: 1)
    static let ink = WatermarkColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 1)

    var cgColor: CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, components: [
            min(1, max(0, red)), min(1, max(0, green)), min(1, max(0, blue)), min(1, max(0, alpha))
        ]) ?? CGColor(gray: 0.5, alpha: 1)
    }

    func opacity(_ value: Double) -> WatermarkColor {
        WatermarkColor(red: red, green: green, blue: blue, alpha: alpha * value)
    }
}

struct PhotoWatermarkFields: Codable, Equatable, Sendable {
    var model: String
    var lens: String
    var params: String
    var custom: String

    init(model: String = "", lens: String = "", params: String = "", custom: String = "") {
        self.model = model
        self.lens = lens
        self.params = params
        self.custom = custom
    }

    static func defaults(for style: PhotoWatermark.Style) -> PhotoWatermarkFields {
        switch style {
        case .banner, .matte, .blur:
            return PhotoWatermarkFields(model: "{机型}", lens: "{镜头}",
                                        params: "{焦距}  {光圈}  {快门}  {ISO}", custom: "")
        case .brand:
            return PhotoWatermarkFields(model: "{机型}", lens: "{镜头}\n{焦距}  {光圈}  {快门}  {ISO}", custom: "")
        case .corner:
            return PhotoWatermarkFields(model: "{机型}", lens: "{镜头}",
                                        params: "{焦距}  {光圈}  {快门}  {ISO}", custom: "")
        case .caption:
            return PhotoWatermarkFields(model: "{机型}", lens: "",
                                        params: "{焦距} {光圈} {快门} {ISO}", custom: "")
        case .signature:
            return PhotoWatermarkFields(model: "{机型}", lens: "",
                                        params: "{焦距} · {光圈} · {ISO}", custom: "")
        }
    }
}

struct PhotoWatermark: Codable, Equatable, Sendable {
    enum Style: String, Codable, CaseIterable, Sendable {
        case banner = "横幅"
        case matte = "留白"
        case blur = "模糊"
        case brand = "品牌"
        case corner = "角标"
        case caption = "图注"
        case signature = "签名"
    }

    enum Aspect: String, Codable, CaseIterable, Sendable {
        case original = "原始比例"
        case square = "1:1"
        case portrait = "4:5"
        case landscape = "3:2"
        case portrait34 = "3:4"
        case landscape43 = "4:3"
        case widescreen = "16:9"
        case tall = "9:16"
        case cinema = "2.35:1"

        var ratio: CGFloat? {
            switch self {
            case .original: nil
            case .square: 1
            case .portrait: 4.0 / 5
            case .landscape: 3.0 / 2
            case .portrait34: 3.0 / 4
            case .landscape43: 4.0 / 3
            case .widescreen: 16.0 / 9
            case .tall: 9.0 / 16
            case .cinema: 2.35
            }
        }
    }

    var style = Style.banner
    var fields = PhotoWatermarkFields.defaults(for: .banner)
    var fontScale = 1.0
    var textColor = WatermarkColor.white
    var secondaryColor = WatermarkColor(red: 1, green: 1, blue: 1, alpha: 0.72)
    var backgroundColor = WatermarkColor.black
    var showDivider = true
    var shadow = false
    var margin = 0.05
    var cornerRadius = 0.0
    var aspect = Aspect.original
    /// Empty means automatic detection, "none" hides the brand wordmark, otherwise a brand name.
    var brand = ""
    var showBrandMark = true
    var customLogo: Data?
    var logoWidth = 0.16
    var textOpacity = 1.0
    var blurAmount = 0.05

    mutating func applyDefaults(for style: Style) {
        self.style = style
        fields = .defaults(for: style)
        switch style {
        case .banner, .brand:
            textColor = .white
            secondaryColor = WatermarkColor(red: 1, green: 1, blue: 1, alpha: 0.72)
            backgroundColor = style == .brand ? .ink : .black
            showDivider = true
            shadow = false
            margin = 0.05
            cornerRadius = 0
            aspect = .original
        case .matte:
            textColor = .ink
            secondaryColor = WatermarkColor(red: 0.08, green: 0.08, blue: 0.09, alpha: 0.62)
            backgroundColor = .white
            showDivider = true
            shadow = true
            margin = 0.06
            cornerRadius = 0.012
            aspect = .original
        case .blur:
            textColor = .white
            secondaryColor = WatermarkColor(red: 1, green: 1, blue: 1, alpha: 0.78)
            backgroundColor = .black
            showDivider = false
            shadow = true
            margin = 0.06
            cornerRadius = 0.018
            aspect = .original
        case .corner, .caption, .signature:
            textColor = .white
            secondaryColor = WatermarkColor(red: 1, green: 1, blue: 1, alpha: 0.84)
            backgroundColor = .black
            showDivider = false
            shadow = true
            margin = 0.035
            cornerRadius = 0
            aspect = .original
        }
    }

    var expandsCanvas: Bool {
        style == .banner || style == .matte || style == .brand || aspect != .original
    }
}

extension Watermark {
    private enum CodingKeys: String, CodingKey {
        case kind, text, font, ink, shadow, png, position, width, photo
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        kind = try container.decodeIfPresent(Kind.self, forKey: .kind) ?? .off
        text = try container.decodeIfPresent(String.self, forKey: .text) ?? ""
        font = try container.decodeIfPresent(String.self, forKey: .font) ?? "HelveticaNeue"
        ink = try container.decodeIfPresent(Ink.self, forKey: .ink) ?? .auto
        shadow = try container.decodeIfPresent(Bool.self, forKey: .shadow) ?? false
        png = try container.decodeIfPresent(Data.self, forKey: .png)
        position = try container.decodeIfPresent(Int.self, forKey: .position) ?? 8
        width = try container.decodeIfPresent(Double.self, forKey: .width) ?? 20
        photo = try container.decodeIfPresent(PhotoWatermark.self, forKey: .photo) ?? PhotoWatermark()
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .kind)
        try container.encode(text, forKey: .text)
        try container.encode(font, forKey: .font)
        try container.encode(ink, forKey: .ink)
        try container.encode(shadow, forKey: .shadow)
        try container.encodeIfPresent(png, forKey: .png)
        try container.encode(position, forKey: .position)
        try container.encode(width, forKey: .width)
        try container.encode(photo, forKey: .photo)
    }
}

struct WatermarkContext: Equatable, Sendable {
    var make = ""
    var model = ""
    var lens = ""
    var date = ""
    var time = ""
    var location = ""
    var filename = ""
    var focalLength = 0.0
    var aperture = 0.0
    var exposureTime = 0.0
    var iso = 0

    init() {}

    init(capture: PhotoFilter.Capture, filename: String = "") {
        make = capture.make
        model = capture.camera
        lens = capture.lens
        location = capture.location
        self.filename = filename
        focalLength = capture.focalLength
        aperture = capture.aperture
        exposureTime = capture.exposureTime
        iso = capture.iso
        let raw = capture.taken.isEmpty ? capture.day : capture.taken
        let cleaned = raw.replacingOccurrences(of: ":", with: "-")
        let pieces = cleaned.split(whereSeparator: { $0 == " " || $0 == "T" })
        if let first = pieces.first {
            let parts = first.split(separator: "-")
            if parts.count >= 3 {
                date = parts.prefix(3).map(String.init).joined(separator: ".")
            }
        }
        if pieces.count > 1 {
            let sub = pieces[1].split(separator: ".").first.map(String.init) ?? ""
            time = String(sub.prefix(8))
        }
    }

    var brandName: String {
        let source = (make.isEmpty ? model : make).uppercased()
        let brands: [(String, String)] = [
            ("SONY", "Sony"), ("NIKON", "Nikon"), ("CANON", "Canon"), ("FUJI", "Fujifilm"),
            ("LEICA", "Leica"), ("PANASONIC", "Panasonic"), ("LUMIX", "Lumix"),
            ("OLYMPUS", "Olympus"), ("OM DIGITAL", "OM System"), ("RICOH", "Ricoh"), ("PENTAX", "Pentax"),
            ("HASSELBLAD", "Hasselblad"), ("APPLE", "Apple"), ("XIAOMI", "Xiaomi"), ("HUAWEI", "Huawei"),
            ("VIVO", "vivo"), ("OPPO", "OPPO"), ("SAMSUNG", "Samsung"), ("DJI", "DJI"),
            ("GOPRO", "GoPro"), ("INSTA360", "Insta360")
        ]
        return brands.first { source.contains($0.0) }?.1 ?? ""
    }

    var displayModel: String {
        var value = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return "" }
        let upper = value.uppercased()
        let replacements: [(String, String)] = [
            ("ILCE-7RM5", "α7R V"), ("ILCE-7RM4", "α7R IV"), ("ILCE-7M4", "α7 IV"),
            ("ILCE-7M3", "α7 III"), ("ILCE-7CM2", "α7C II"), ("ILCE-7C", "α7C"),
            ("ILCE-9M3", "α9 III"), ("ILCE-9M2", "α9 II"), ("ILCE-1", "α1"),
            ("ILCE-6700", "α6700"), ("ILCE-6400", "α6400")
        ]
        for item in replacements where upper.contains(item.0) {
            return item.1
        }
        for prefix in ["NIKON CORPORATION ", "NIKON ", "CANON ", "SONY ", "FUJIFILM ", "FUJI ", "OLYMPUS ", "PANASONIC "] {
            if value.uppercased().hasPrefix(prefix) {
                value.removeFirst(prefix.count)
                break
            }
        }
        return value.isEmpty ? model : value
    }

    var dateYear: String {
        date.split(separator: ".").first.map(String.init) ?? ""
    }

    var focalText: String {
        guard focalLength > 0 else { return "" }
        let value = focalLength < 10
            ? focalLength.formatted(.number.precision(.fractionLength(0...1)))
            : focalLength.rounded().formatted(.number.precision(.fractionLength(0)))
        return value + "mm"
    }

    var apertureText: String {
        guard aperture > 0 else { return "" }
        return "ƒ/" + aperture.formatted(.number.precision(.fractionLength(0...1)))
    }

    var shutterText: String {
        guard exposureTime > 0 else { return "" }
        if exposureTime >= 1 {
            return exposureTime.formatted(.number.precision(.fractionLength(0...1))) + "s"
        }
        let denominator = max(1, Int((1 / exposureTime).rounded()))
        return "1/\(denominator)s"
    }

    var isoText: String { iso > 0 ? "ISO \(iso)" : "" }

    var params: String {
        [focalText, apertureText, shutterText, isoText].filter { !$0.isEmpty }.joined(separator: "  ")
    }

    func resolved(_ template: String, redact: Bool) -> String {
        let values: [String: String] = [
            "{品牌型号}": [brandName, displayModel].filter { !$0.isEmpty }.joined(separator: " "),
            "{品牌}": brandName,
            "{相机型号}": displayModel,
            "{机型}": displayModel,
            "{镜头}": lens,
            "{焦距}": focalText,
            "{光圈}": apertureText,
            "{快门}": shutterText,
            "{ISO}": isoText,
            "{参数}": params,
            "{拍摄日期}": redact ? "" : date,
            "{拍摄时间}": redact ? "" : time,
            "{地点}": redact ? "" : location,
            "{年份}": redact ? "" : dateYear,
            "{文件名}": filename
        ]
        var result = template
        for key in values.keys.sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: key, with: values[key] ?? "")
        }
        return Self.cleaned(result)
    }

    static func cleaned(_ value: String) -> String {
        value.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            var text = String(line)
            let separators = ["·", "•", "|", "/", ","]
            for separator in separators {
                let escaped = NSRegularExpression.escapedPattern(for: separator)
                if let regex = try? NSRegularExpression(pattern: "(?:\\s*\(escaped)\\s*){2,}") {
                    let range = NSRange(text.startIndex..., in: text)
                    text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "\(separator) ")
                }
                if let regex = try? NSRegularExpression(pattern: "^\\s*\(escaped)\\s*|\\s*\(escaped)\\s*$") {
                    let range = NSRange(text.startIndex..., in: text)
                    text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
                }
            }
            if let regex = try? NSRegularExpression(pattern: "\\s{2,}") {
                let range = NSRange(text.startIndex..., in: text)
                text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: " ")
            }
            return text.trimmingCharacters(in: .whitespaces)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
