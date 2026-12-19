import Foundation

/// Marks backed-up source folders with a Finder tag so Finder shows the folder as backed up.
/// Existing user tags are preserved.
enum BackupFinderTag {
    static let name = "☁️ 已备份"
    static let legacyNames: Set<String> = ["SwiftCull 已备份"]
    /// Blue tag dot ("name\ncolorIndex" is Finder's tag storage format).
    private static let entry = "\(name)\n4"

    private static func tags(of url: URL) -> [String] {
        (try? url.standardizedFileURL.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
    }

    private static func isOurs(_ tag: String) -> Bool {
        let first = tag.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? tag
        return first == name || legacyNames.contains(first)
    }

    static func isMarked(_ url: URL) -> Bool {
        tags(of: url).contains(where: isOurs)
    }

    @discardableResult
    static func mark(_ url: URL) -> Bool {
        var current = tags(of: url)
        guard !current.contains(where: isOurs) else { return true }
        current.append(entry)
        do {
            try (url.standardizedFileURL as NSURL).setResourceValue(current, forKey: .tagNamesKey)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    static func unmark(_ url: URL) -> Bool {
        let current = tags(of: url)
        guard current.contains(where: isOurs) else { return true }
        let remaining = current.filter { !isOurs($0) }
        do {
            try (url.standardizedFileURL as NSURL).setResourceValue(remaining, forKey: .tagNamesKey)
            return true
        } catch {
            return false
        }
    }
}
