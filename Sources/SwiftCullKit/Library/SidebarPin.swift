import Foundation

/// Sidebar shortcuts pinned to the top of the source list. Pins reference the
/// existing folder, collection, smart folder or device instead of copying it.
enum SidebarPin: Codable, Hashable, Identifiable, Sendable {
    struct Device: Codable, Hashable, Sendable {
        let id: String
        let name: String
        let isCamera: Bool

        init(_ device: CardTransfer.Device) {
            id = device.id
            name = device.name
            if case .camera = device.kind { isCamera = true } else { isCamera = false }
        }
    }

    case folder(URL)
    case collection(UUID)
    case smartFolder(SmartFolderID)
    case device(Device)

    var id: String {
        switch self {
        case .folder(let url): "folder:\(url.standardizedFileURL.path)"
        case .collection(let id): "collection:\(id.uuidString)"
        case .smartFolder(let id): "smart:\(id.rawValue)"
        case .device(let device): "device:\(device.id)"
        }
    }
}

extension Library {
    func isPinned(_ pin: SidebarPin) -> Bool {
        pinnedSidebar.contains { $0.id == pin.id }
    }

    func togglePinned(_ pin: SidebarPin) {
        if isPinned(pin) { unpin(pin) }
        else {
            pinnedSidebar.append(pin)
            persistPinnedSidebar()
        }
    }

    func unpin(_ pin: SidebarPin) {
        guard let index = pinnedSidebar.firstIndex(where: { $0.id == pin.id }) else { return }
        pinnedSidebar.remove(at: index)
        persistPinnedSidebar()
    }

    private func persistPinnedSidebar() {
        guard let data = try? JSONEncoder().encode(pinnedSidebar) else { return }
        UserDefaults.standard.set(data, forKey: Self.pinnedSidebarKey)
    }
}
