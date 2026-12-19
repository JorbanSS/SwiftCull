import SwiftUI

struct EditorMenu: View {
    let photo: Photo
    let library: Library
    private static let photoshopID = "com.adobe.Photoshop"
    private static let editors = [
        ("Lightroom Classic", "com.adobe.LightroomClassicCC7"),
        ("Capture One", "com.captureone.captureone16"),
        ("Affinity Photo 2", "com.seriflabs.affinityphoto2"),
        ("Pixelmator Pro", "com.pixelmatorteam.pixelmator.x"),
        ("预览", "com.apple.Preview")
    ]

    var body: some View {
        Menu(photo.rawSource == nil ? "使用其他应用编辑" : "使用其他应用编辑 RAW", systemImage: "pencil.and.outline") {
            let photoshop = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.photoshopID)
            Button {
                if let photoshop { open(photoshop) }
            } label: {
                editorLabel("Adobe Photoshop", app: photoshop)
            }.disabled(photoshop == nil)
            Button {
                if let photoshop { openInCameraRaw(photoshop) }
            } label: {
                editorLabel("Adobe Photoshop Camera Raw", app: photoshop)
            }.disabled(photoshop == nil)
            Divider()
            ForEach(Self.editors, id: \.1) { name, id in
                let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                Button {
                    if let app { open(app) }
                } label: {
                    editorLabel(name, app: app)
                }.disabled(app == nil)
            }
            Divider()
            Button("选择其他应用…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.applicationBundle]
                FolderPanelMemory.configure(panel, fallback: URL(filePath: "/Applications"))
                if panel.runModal() == .OK, let app = panel.url {
                    FolderPanelMemory.remember(app)
                    open(app)
                }
            }
        }.disabled(library.inBin || library.exclusiveMove || library.addressWriting)
    }

    @ViewBuilder
    private func editorLabel(_ name: String, app: URL?) -> some View {
        if let app {
            let icon = Self.icon(app)
            Label { Text(name) } icon: { Image(nsImage: icon).renderingMode(.original) }
        } else {
            Label(name, systemImage: "app.dashed")
        }
    }

    private static func icon(_ app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path)
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    private func open(_ app: URL) {
        Task {
            guard let file = await library.materialize(photo) ?? photo.rawSource else { return }
            do {
                _ = try await NSWorkspace.shared.open([file], withApplicationAt: app, configuration: .init())
            } catch { library.issue = "无法打开 \(file.lastPathComponent)\n\(error.localizedDescription)" }
        }
    }

    private func openInCameraRaw(_ app: URL) {
        guard photo.rawSource != nil || !photo.isPhotoLibraryAsset else {
            open(app)
            return
        }
        let file = photo.rawSource ?? photo.preview
        guard !Photo.rawTypes.contains(file.pathExtension.lowercased()) else {
            // Photoshop already sends RAW documents straight into Camera Raw.
            open(app)
            return
        }
        let escaped = file.path
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        let javascript = """
        app.displayDialogs = DialogModes.NO;
        var doc = app.open(new File('\(escaped)'));
        var filter = stringIDToTypeID('Adobe Camera Raw Filter');
        try { executeAction(filter, new ActionDescriptor(), DialogModes.ALL); }
        catch (actionError) { app.runMenuItem(filter); }
        """
        let source = """
        tell application id "\(Self.photoshopID)"
            do javascript \(Self.appleScriptQuoted(javascript))
        end tell
        """
        BackgroundTask.launch(priority: .userInitiated) {
            var error: NSDictionary?
            NSAppleScript(source: source)?.executeAndReturnError(&error)
            if let error {
                let message = error[NSAppleScript.errorMessage] as? String ?? "无法执行 Photoshop 脚本。"
                await MainActor.run {
                    library.issue = "无法在 Camera Raw 中打开 \(file.lastPathComponent)\n\(message)"
                }
            }
        }
    }

    private static func appleScriptQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
