import Foundation

struct ReleaseNotes {
    struct Section: Identifiable {
        let version: String
        let content: String
        var id: String { version }

        var items: [String] {
            var result: [String] = []
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    result.append(String(trimmed.dropFirst(2)))
                } else if !trimmed.isEmpty {
                    if result.isEmpty { result.append(trimmed) }
                    else { result[result.count - 1] += "\n" + trimmed }
                }
            }
            return result
        }
    }

    static func sections(in markdown: String, previous: String?, current: String) -> [Section] {
        guard validVersion(current), previous.map(validVersion) ?? true else { return [] }
        if let previous, compare(previous, current) != .orderedAscending { return [] }

        var sections: [Section] = []
        var version: String?
        var lines: [String] = []
        func appendSection() {
            guard let version, validVersion(version),
                  compare(version, current) != .orderedDescending,
                  previous.map({ compare(version, $0) == .orderedDescending }) ?? (compare(version, current) == .orderedSame)
            else { return }
            let content = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !content.isEmpty { sections.append(Section(version: version, content: content)) }
        }
        for line in markdown.components(separatedBy: .newlines) {
            if line.hasPrefix("## ") {
                appendSection()
                version = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                lines = []
            } else if version != nil {
                lines.append(line)
            }
        }
        appendSection()
        return sections
    }

    private static func validVersion(_ version: String) -> Bool {
        let parts = version.split(separator: ".", omittingEmptySubsequences: false)
        return !parts.isEmpty && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
    }

    private static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        lhs.compare(rhs, options: .numeric)
    }
}
