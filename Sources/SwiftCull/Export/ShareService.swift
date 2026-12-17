import AppKit

/// Presents the system share menu (AirDrop, Copy, Mail, …) and tracks the chosen
/// service so temporary export folders are cleaned up and success is recorded once.
@MainActor
final class ShareService: NSObject, @preconcurrency NSSharingServicePickerDelegate, NSSharingServiceDelegate {
    static let shared = ShareService()

    private final class Session {
        let items: [Any]
        let folder: URL?
        let onShared: () -> Void
        var picker: NSSharingServicePicker?
        var service: NSSharingService?
        var customCopy: NSSharingService?
        var finished = false

        init(items: [Any], folder: URL?, onShared: @escaping () -> Void) {
            self.items = items
            self.folder = folder
            self.onShared = onShared
        }
    }

    private var session: Session?
    var isBusy: Bool { session != nil }

    /// Shows the native share picker anchored near the pointer (or the window's top-right).
    @discardableResult
    func present(_ items: [Any], cleanup folder: URL? = nil,
                 onShared: @escaping () -> Void = {}) -> Bool {
        guard session == nil else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return false
        }
        cleanupStale(keeping: folder)
        guard !items.isEmpty,
              let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first,
              let view = window.contentView else {
            if let folder { try? FileManager.default.removeItem(at: folder) }
            return false
        }

        let session = Session(items: items, folder: folder, onShared: onShared)
        let icon = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制")
            ?? NSImage(size: NSSize(width: 16, height: 16))
        let copy = NSSharingService(title: "复制", image: icon, alternateImage: nil) { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.copyToPasteboard(items)
                self.finish(session, shared: true)
            }
        }
        session.customCopy = copy

        let picker = NSSharingServicePicker(items: items)
        picker.delegate = self
        session.picker = picker
        self.session = session

        let pointer = view.convert(window.mouseLocationOutsideOfEventStream, from: nil)
        let anchor = view.bounds.contains(pointer)
            ? pointer
            : CGPoint(x: view.bounds.maxX - 28, y: view.bounds.maxY - 28)
        picker.show(relativeTo: NSRect(x: anchor.x, y: anchor.y, width: 1, height: 1),
                    of: view, preferredEdge: .minY)
        return true
    }

    /// Used by callers that already own a service instance (and by tests).
    func track(_ service: NSSharingService, cleanup folder: URL? = nil,
               onShared: @escaping () -> Void = {}) {
        let session = Session(items: [], folder: folder, onShared: onShared)
        session.service = service
        self.session = session
        service.delegate = self
    }

    func cleanupStale(keeping active: URL? = nil) {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: fm.temporaryDirectory,
                                                        includingPropertiesForKeys: nil) else { return }
        for entry in entries {
            let name = entry.lastPathComponent
            guard (name.hasPrefix("SwiftCull-Share-") || name.hasPrefix("SwiftCull-AirDrop-")),
                  name != active?.lastPathComponent else { continue }
            try? fm.removeItem(at: entry)
        }
    }

    // MARK: - NSSharingServicePickerDelegate

    func sharingServicePicker(_ picker: NSSharingServicePicker,
                              sharingServicesForItems items: [Any],
                              proposedSharingServices proposed: [NSSharingService]) -> [NSSharingService] {
        guard let session, let copy = session.customCopy else { return proposed }
        guard !proposed.contains(where: Self.isCopyService) else { return proposed }
        var services = proposed
        let index = services.firstIndex(where: Self.isAirDropService).map { $0 + 1 } ?? 0
        services.insert(copy, at: index)
        return services
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker,
                              delegateFor sharingService: NSSharingService) -> NSSharingServiceDelegate? {
        self
    }

    func sharingServicePicker(_ picker: NSSharingServicePicker,
                              didChoose sharingService: NSSharingService?) {
        guard let session else { return }
        guard let sharingService else {
            finish(session, shared: false)
            return
        }
        session.service = sharingService
        if sharingService === session.customCopy {
            // The custom service runs its handler directly; don't wait for delegate callbacks.
            return
        }
        sharingService.delegate = self
    }

    // MARK: - NSSharingServiceDelegate

    func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        guard let session, session.service === sharingService else { return }
        finish(session, shared: true)
    }

    func sharingService(_ sharingService: NSSharingService,
                        didFailToShareItems items: [Any], error: any Error) {
        guard let session, session.service === sharingService else { return }
        finish(session, shared: false)
    }

    func sharingService(_ sharingService: NSSharingService,
                        sourceWindowForShareItems items: [Any],
                        sharingContentScope scope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
        NSApp.keyWindow ?? NSApp.mainWindow
    }

    // MARK: - Helpers

    private static func isCopyService(_ service: NSSharingService) -> Bool {
        let title = service.title.lowercased()
        return title.contains("复制") || title.contains("拷贝") || title.contains("copy")
    }

    private static func isAirDropService(_ service: NSSharingService) -> Bool {
        let title = service.title.lowercased()
        return title.contains("隔空投送") || title.contains("airdrop")
    }

    private func copyToPasteboard(_ items: [Any]) {
        let board = NSPasteboard.general
        board.clearContents()
        var objects: [NSPasteboardWriting] = []
        for item in items {
            if let url = item as? URL, url.isFileURL {
                objects.append(url as NSURL)
            } else if let url = item as? NSURL {
                objects.append(url)
            } else if let image = item as? NSImage {
                objects.append(image)
            } else if let string = item as? String {
                objects.append(string as NSString)
            } else if let writing = item as? NSPasteboardWriting {
                objects.append(writing)
            }
        }
        if !objects.isEmpty { board.writeObjects(objects) }
    }

    private func finish(_ session: Session, shared: Bool) {
        guard self.session === session, !session.finished else { return }
        session.finished = true
        session.service?.delegate = nil
        session.picker?.delegate = nil
        session.picker = nil
        if let folder = session.folder { try? FileManager.default.removeItem(at: folder) }
        let callback = shared ? session.onShared : nil
        self.session = nil
        callback?()
    }
}
