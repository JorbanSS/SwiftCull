import SwiftUI

struct EditorMenu: View {
    let photo: Photo
    let library: Library
    private static let editors = [
        ("Adobe Photoshop", "com.adobe.Photoshop"),
        ("Lightroom Classic", "com.adobe.LightroomClassicCC7"),
        ("Capture One", "com.captureone.captureone16"),
        ("Affinity Photo 2", "com.seriflabs.affinityphoto2"),
        ("Pixelmator Pro", "com.pixelmatorteam.pixelmator.x"),
        ("预览", "com.apple.Preview")
    ]

    var body: some View {
        Menu(photo.rawSource == nil ? "使用其他应用编辑" : "使用其他应用编辑 RAW", systemImage: "pencil.and.outline") {
            ForEach(Self.editors, id: \.1) { name, id in
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                Button {
                    if let app { open(app) }
                } label: {
                    if let app {
                        let icon = Self.icon(app)
                        Label { Text(name) } icon: { Image(nsImage: icon).renderingMode(.original) }
                    } else { Label(name, systemImage: "app.dashed") }
                }.disabled(app == nil)
            }
            Divider()
            Button("选择其他应用…") {
                let panel = NSOpenPanel()
                panel.directoryURL = URL(filePath: "/Applications")
                panel.allowedContentTypes = [.applicationBundle]
                if panel.runModal() == .OK, let app = panel.url { open(app) }
            }
        }.disabled(library.inBin || library.moving || library.pending[photo.id] != nil || library.addressWriting)
    }

    private static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    private func open(_ app: URL) {
        let file = photo.rawSource ?? photo.preview
        Task {
            do {
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
            } catch { library.issue = "无法打开 \(file.lastPathComponent)\n\(error.localizedDescription)" }
        }
    }
}
