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

    struct Capture: Sendable {
        let camera: String
        let lens: String
        let day: String
        let taken: String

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
        }

        init(camera: String, lens: String, day: String, taken: String = "") {
            self.camera = camera
            self.lens = lens
            self.day = day
            self.taken = taken
        }

        func merging(_ other: Capture) -> Capture {
            Capture(camera: other.camera.isEmpty ? camera : other.camera,
                    lens: other.lens.isEmpty ? lens : other.lens,
                    day: other.day.isEmpty ? day : other.day,
                    taken: other.taken.isEmpty ? taken : other.taken)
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
