import Foundation

struct PhotoFilter: Equatable {
    enum Comparison: String, CaseIterable {
        case equal = "=", atLeast = "≥", atMost = "≤", different = "≠"

        func accepts(_ stars: Int, _ rating: Int) -> Bool {
            switch self {
            case .equal: stars == rating
            case .atLeast: stars >= rating
            case .atMost: stars <= rating
            case .different: stars != rating
            }
        }
    }

    var comparison = Comparison.equal
    var rating: Int?
    var camera: String?
    var lens: String?
    var dates: Set<String> = []

    init(comparison: Comparison = .equal, rating: Int? = nil, camera: String? = nil,
         lens: String? = nil, day: String? = nil) {
        self.comparison = comparison
        self.rating = rating
        self.camera = camera
        self.lens = lens
        if let day { dates.insert(day) }
    }

    var active: Bool { rating != nil || camera != nil || lens != nil || !dates.isEmpty }

    struct Capture: Sendable, Codable {
        let camera: String
        let lens: String
        let day: String
        let taken: String
        let make: String
        let focalLength: Double
        let aperture: Double
        let exposureTime: Double
        let iso: Int
        let location: String
        let serial: String

        private enum CodingKeys: String, CodingKey {
            case camera, lens, day, taken, make, focalLength, aperture, exposureTime, iso, location, serial
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            camera = try container.decodeIfPresent(String.self, forKey: .camera) ?? ""
            lens = try container.decodeIfPresent(String.self, forKey: .lens) ?? ""
            day = try container.decodeIfPresent(String.self, forKey: .day) ?? ""
            taken = try container.decodeIfPresent(String.self, forKey: .taken) ?? ""
            make = try container.decodeIfPresent(String.self, forKey: .make) ?? ""
            focalLength = try container.decodeIfPresent(Double.self, forKey: .focalLength) ?? 0
            aperture = try container.decodeIfPresent(Double.self, forKey: .aperture) ?? 0
            exposureTime = try container.decodeIfPresent(Double.self, forKey: .exposureTime) ?? 0
            iso = try container.decodeIfPresent(Int.self, forKey: .iso) ?? 0
            location = try container.decodeIfPresent(String.self, forKey: .location) ?? ""
            serial = try container.decodeIfPresent(String.self, forKey: .serial) ?? ""
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(camera, forKey: .camera)
            try container.encode(lens, forKey: .lens)
            try container.encode(day, forKey: .day)
            try container.encode(taken, forKey: .taken)
            try container.encode(make, forKey: .make)
            try container.encode(focalLength, forKey: .focalLength)
            try container.encode(aperture, forKey: .aperture)
            try container.encode(exposureTime, forKey: .exposureTime)
            try container.encode(iso, forKey: .iso)
            try container.encode(location, forKey: .location)
            try container.encode(serial, forKey: .serial)
        }

        init(row: [String: Any]) {
            func field(_ names: String...) -> String {
                for name in names {
                    if let value = row[name] {
                        let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { return text }
                    }
                }
                return ""
            }
            func number(_ names: String...) -> Double {
                for name in names {
                    guard let value = row[name] else { continue }
                    if let number = value as? Double { return number }
                    if let number = value as? Int { return Double(number) }
                    if let list = value as? [Any] {
                        for item in list {
                            if let number = item as? Double { return number }
                            if let number = item as? Int { return Double(number) }
                        }
                    }
                    if let text = value as? String {
                        if let number = Double(text) { return number }
                        var buffer = ""
                        var dot = false
                        for character in text {
                            if character.isNumber { buffer.append(character) }
                            else if character == ".", !dot, !buffer.isEmpty { buffer.append(character); dot = true }
                            else if !buffer.isEmpty { break }
                        }
                        if let number = Double(buffer) { return number }
                    }
                }
                return 0
            }
            make = field("IFD0:Make")
            camera = field("IFD0:Model", "IFD0:Make")
            lens = field("ExifIFD:LensModel", "XMP-aux:Lens", "Composite:LensID")
            let date = field("ExifIFD:DateTimeOriginal", "ExifIFD:CreateDate", "IFD0:ModifyDate")
            day = date.count >= 10 ? date.prefix(10).replacingOccurrences(of: ":", with: "-") : ""
            let subsecond = field("ExifIFD:SubSecTimeOriginal")
            if !date.isEmpty, !subsecond.isEmpty, date.contains(" ") {
                taken = date + "." + subsecond.filter(\.isNumber)
            } else {
                taken = date
            }
            focalLength = number("ExifIFD:FocalLength", "Composite:FocalLength")
            aperture = number("ExifIFD:FNumber", "Composite:FNumber")
            exposureTime = number("ExifIFD:ExposureTime", "Composite:ExposureTime")
            iso = Int(number("ExifIFD:ISOSpeedRatings", "ExifIFD:ISO", "Composite:ISO").rounded())
            location = field("XMP-iptcCore:Location")
            serial = Self.serial(in: row)
        }

        private static func serial(in row: [String: Any]) -> String {
            func text(_ value: Any?) -> String? {
                guard let value else { return nil }
                let text = String(describing: value).trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : text
            }
            if let value = text(row["ExifIFD:SerialNumber"]) { return value }
            for (key, value) in row where key.hasSuffix(":SerialNumber") {
                if let value = text(value) { return value }
            }
            for (key, value) in row where key.hasSuffix(":InternalSerialNumber") {
                if let value = text(value) { return value }
            }
            return ""
        }

        init(camera: String, lens: String, day: String, taken: String = "", make: String = "",
             focalLength: Double = 0, aperture: Double = 0, exposureTime: Double = 0, iso: Int = 0,
             location: String = "", serial: String = "") {
            self.camera = camera
            self.lens = lens
            self.day = day
            self.taken = taken
            self.make = make
            self.focalLength = focalLength
            self.aperture = aperture
            self.exposureTime = exposureTime
            self.iso = iso
            self.location = location
            self.serial = serial
        }

        /// Hour of day from the EXIF timestamp (`YYYY:MM:DD HH:MM:SS`).
        var hour: Int? {
            let parts = taken.split(separator: " ")
            guard parts.count >= 2,
                  let first = parts[1].split(separator: ":").first,
                  let hour = Int(first), (0..<24).contains(hour) else { return nil }
            return hour
        }

        func merging(_ other: Capture) -> Capture {
            Capture(camera: other.camera.isEmpty ? camera : other.camera,
                    lens: other.lens.isEmpty ? lens : other.lens,
                    day: other.day.isEmpty ? day : other.day,
                    taken: other.taken.isEmpty ? taken : other.taken,
                    make: other.make.isEmpty ? make : other.make,
                    focalLength: other.focalLength > 0 ? other.focalLength : focalLength,
                    aperture: other.aperture > 0 ? other.aperture : aperture,
                    exposureTime: other.exposureTime > 0 ? other.exposureTime : exposureTime,
                    iso: other.iso > 0 ? other.iso : iso,
                    location: other.location.isEmpty ? location : other.location,
                    serial: other.serial.isEmpty ? serial : other.serial)
        }

        func withSerial(_ value: String) -> Capture {
            Capture(camera: camera, lens: lens, day: day, taken: taken, make: make,
                    focalLength: focalLength, aperture: aperture, exposureTime: exposureTime,
                    iso: iso, location: location, serial: value.isEmpty ? serial : value)
        }

        func withDateTime(day: String, taken: String) -> Capture {
            Capture(camera: camera, lens: lens, day: day, taken: taken, make: make,
                    focalLength: focalLength, aperture: aperture, exposureTime: exposureTime,
                    iso: iso, location: location, serial: serial)
        }
    }

    func matches(_ capture: Capture?, stars: Int?) -> Bool {
        if let rating {
            guard let stars, comparison.accepts(stars, rating) else { return false }
        }
        if let camera, capture?.camera != camera { return false }
        if let lens, capture?.lens != lens { return false }
        if !dates.isEmpty { guard let capture, dates.contains(capture.day) else { return false } }
        return true
    }
}
