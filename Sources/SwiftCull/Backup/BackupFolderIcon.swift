import AppKit
import Foundation

/// Gives the created backup folders the app icon so they are recognizable in Finder.
@MainActor
enum BackupFolderIcon {
    private static var icon: NSImage? {
        if let icon = NSApp?.applicationIconImage { return icon }
        if let url = Bundle.main.url(forResource: "SwiftCull", withExtension: "icns"),
           let image = NSImage(contentsOf: url) { return image }
        return NSImage(named: NSImage.applicationIconName)
    }

    static func apply(root: URL) {
        let fm = FileManager.default
        let container = DataBackup.container(root: root)
        guard fm.fileExists(atPath: container.path) else { return }
        // Only the outermost backup folder carries the app icon; subfolders stay plain.
        for subfolder in [DataBackup.photosDirectory(root: root), DataBackup.dataDirectory(root: root)]
            where fm.fileExists(atPath: subfolder.path) {
            NSWorkspace.shared.setIcon(nil, forFile: subfolder.path, options: [])
        }
        guard let icon, icon.size.width > 0 else { return }
        NSWorkspace.shared.setIcon(icon, forFile: container.path, options: [])
    }
}
