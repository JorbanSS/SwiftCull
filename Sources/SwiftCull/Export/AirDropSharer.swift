import AppKit

@MainActor
final class AirDropSharer: NSObject, NSSharingServiceDelegate {
    static let shared = AirDropSharer()

    private var service: NSSharingService?
    private var folder: URL?

    private override init() {
        super.init()
    }

    func share(_ files: [URL]) -> Bool {
        if let service { finish(service) }
        cleanupStale()
        guard !files.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: files) else { return false }
        self.service = service
        folder = nil
        service.delegate = self
        service.perform(withItems: files)
        return true
    }

    func share(_ files: [URL], cleanup folder: URL) -> Bool {
        if let service { finish(service) }
        cleanupStale(keeping: folder)
        guard !files.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop),
              service.canPerform(withItems: files) else {
            try? FileManager.default.removeItem(at: folder)
            return false
        }
        self.service = service
        self.folder = folder
        service.delegate = self
        service.perform(withItems: files)
        return true
    }

    func cleanupStale(keeping active: URL? = nil) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: fm.temporaryDirectory,
                                                        includingPropertiesForKeys: nil) else { return }
        for entry in entries where entry.lastPathComponent.hasPrefix("SwiftCull-AirDrop-")
            && entry.lastPathComponent != active?.lastPathComponent {
            try? fm.removeItem(at: entry)
        }
    }

    private func finish(_ service: NSSharingService) {
        guard self.service === service else { return }
        self.service = nil
        service.delegate = nil
        if let folder { try? FileManager.default.removeItem(at: folder) }
        folder = nil
    }

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        finish(sharingService)
    }

    func sharingService(_ sharingService: NSSharingService, didFailToShareItems items: [Any], error: any Error) {
        finish(sharingService)
    }

    func sharingService(_ sharingService: NSSharingService,
                        sourceWindowForShareItems items: [Any],
                        sharingContentScope scope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
    }
}
