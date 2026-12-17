import AppKit

/// Remembers the last directory used by open/save panels across launches.
@MainActor
enum FolderPanelMemory {
    private static let key = "lastFolderPanelDirectory"

    static func configure(_ panel: NSOpenPanel, fallback: URL? = nil) {
        if let path = UserDefaults.standard.string(forKey: key) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue {
                panel.directoryURL = URL(filePath: path, directoryHint: .isDirectory)
                return
            }
        }
        if let fallback { panel.directoryURL = fallback }
    }

    static func remember(_ url: URL) {
        let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let directory = isDirectory ? url : url.deletingLastPathComponent()
        UserDefaults.standard.set(directory.path, forKey: key)
    }
}
