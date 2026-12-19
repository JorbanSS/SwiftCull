import Foundation

/// Bookmark-backed backup destination. The app is not sandboxed and has no iCloud
/// entitlement, so "backup to iCloud" means writing into a folder the user picked
/// inside iCloud Drive; macOS handles the upload itself.
enum BackupDestination {
    private static let bookmarkKey = "backupDestinationBookmark"

    /// ~/Library/Mobile Documents/com~apple~CloudDocs when iCloud Drive is enabled.
    static var iCloudDrive: URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let url = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory)
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
            return nil
        }
        return url
    }

    static func isICloudDrive(_ url: URL) -> Bool {
        guard let iCloud = iCloudDrive else { return false }
        let root = iCloud.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == root || path.hasPrefix(root + "/")
    }

    static func load(defaults: UserDefaults = .standard) -> URL? {
        guard let data = defaults.data(forKey: bookmarkKey) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) else {
            return nil
        }
        var directory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &directory), directory.boolValue else {
            return nil
        }
        return url
    }

    @discardableResult
    static func save(_ url: URL, defaults: UserDefaults = .standard) -> Bool {
        guard let data = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) else {
            return false
        }
        defaults.set(data, forKey: bookmarkKey)
        return true
    }

    static func clear(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: bookmarkKey)
    }
}
