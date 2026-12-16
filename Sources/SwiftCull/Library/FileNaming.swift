import Foundation

struct FileNaming: Equatable, Sendable {
    var enabled = false
    var pattern = FileNaming.defaultPattern

    static let defaultPattern = "{YYYY}{MM}{DD}_{相机型号}_{镜头}_{4位序号}"

    struct Metadata: Equatable, Sendable {
        var year: String
        var month: String
        var day: String
        var hour: String
        var minute: String
        var second: String
        var camera: String
        var lens: String

        init(year: String = "", month: String = "", day: String = "", hour: String = "",
             minute: String = "", second: String = "", camera: String = "", lens: String = "") {
            self.year = year
            self.month = month
            self.day = day
            self.hour = hour
            self.minute = minute
            self.second = second
            self.camera = camera
            self.lens = lens
        }

        init(capture: PhotoFilter.Capture?, fallbackDate: Date? = nil) {
            var values = Self.numbers(in: capture?.taken ?? "")
            if values.count < 3 { values = Self.numbers(in: capture?.day ?? "") }
            self.init()
            if values.count >= 3 {
                year = Self.padded(values[0], 4)
                month = Self.padded(values[1], 2)
                day = Self.padded(values[2], 2)
                if values.count >= 6 {
                    hour = Self.padded(values[3], 2)
                    minute = Self.padded(values[4], 2)
                    second = Self.padded(values[5], 2)
                }
            } else if let fallbackDate {
                let pieces = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second],
                                                              from: fallbackDate)
                year = pieces.year.map { String(format: "%04d", $0) } ?? ""
                month = pieces.month.map { String(format: "%02d", $0) } ?? ""
                day = pieces.day.map { String(format: "%02d", $0) } ?? ""
                hour = pieces.hour.map { String(format: "%02d", $0) } ?? ""
                minute = pieces.minute.map { String(format: "%02d", $0) } ?? ""
                second = pieces.second.map { String(format: "%02d", $0) } ?? ""
            }
            camera = capture?.camera ?? ""
            lens = capture?.lens ?? ""
        }

        private static func numbers(in value: String) -> [Int] {
            value.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }

        private static func padded(_ value: Int, _ width: Int) -> String {
            String(format: "%0\(width)d", value)
        }
    }

    func stem(original: String, metadata: Metadata, sequence: Int) -> String {
        guard enabled else { return original }
        let template = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !template.isEmpty else { return original }
        let number = max(1, sequence)
        let camera = metadata.camera.isEmpty ? "未知相机" : metadata.camera
        let lens = metadata.lens.isEmpty ? "未知镜头" : metadata.lens
        let values: [(String, String)] = [
            ("{YYYY}", metadata.year.isEmpty ? "0000" : metadata.year),
            ("{MM}", metadata.month.isEmpty ? "00" : metadata.month),
            ("{DD}", metadata.day.isEmpty ? "00" : metadata.day),
            ("{HH}", metadata.hour.isEmpty ? "00" : metadata.hour),
            ("{mm}", metadata.minute.isEmpty ? "00" : metadata.minute),
            ("{ss}", metadata.second.isEmpty ? "00" : metadata.second),
            ("{相机型号}", camera),
            ("{镜头}", lens),
            ("{原文件名}", original)
        ]
        var result = template
        for (token, value) in values {
            result = result.replacingOccurrences(of: token, with: value)
        }
        result = Self.replacingSequence(in: result, number: number)
        result = Self.sanitized(result)
        guard !result.isEmpty, result != ".", result != ".." else { return original }
        return result
    }

    func filename(for original: URL, metadata: Metadata, sequence: Int) -> String {
        let originalStem = original.deletingPathExtension().lastPathComponent
        let result = stem(original: originalStem, metadata: metadata, sequence: sequence)
        let ext = original.pathExtension
        return ext.isEmpty ? result : "\(result).\(ext)"
    }

    private static func replacingSequence(in value: String, number: Int) -> String {
        var result = value
        if let regex = try? NSRegularExpression(pattern: #"\{(\d+)位序号\}"#) {
            let source = value as NSString
            let matches = regex.matches(in: value, range: NSRange(location: 0, length: source.length))
            let current = NSMutableString(string: value)
            for match in matches.reversed() {
                let width = min(12, max(1, Int(source.substring(with: match.range(at: 1))) ?? 1))
                let replacement = String(format: "%0\(width)d", number)
                current.replaceCharacters(in: match.range, with: replacement)
            }
            result = current as String
        }
        return result.replacingOccurrences(of: "{序号}", with: "\(number)")
    }

    private static func sanitized(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)
        var text = value.components(separatedBy: invalid).filter { !$0.isEmpty }.joined(separator: "-")
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if text.count > 120 {
            text = String(text.prefix(120)).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        }
        return text
    }
}
