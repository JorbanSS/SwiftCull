import SwiftUI

struct SwiftCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var library = Library()
    @ViewState private var studio = CreationStudio()

    @AppStorage("showQuickFolders") private var showFolders = true
    @ViewState private var compact = false
    @AppStorage("lastSeenReleaseVersionWithContent") private var lastSeenReleaseVersion = ""
    @ViewState private var pendingReleaseNotes: PendingReleaseNotes?

    private var inspector: Binding<Bool> {
        Binding {
            library.showInspector && !(library.browsing && compact && showFolders)
        } set: { visible in
            if visible && library.browsing && compact { showFolders = false }
            library.showInspector = visible
        }
    }

    private func showReleaseNotesIfNeeded() {
        guard pendingReleaseNotes == nil,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              let url = Bundle.main.url(forResource: "CHANGELOG", withExtension: "md"),
              let markdown = try? String(contentsOf: url, encoding: .utf8) else { return }
        let sections = ReleaseNotes.sections(in: markdown, previous: lastSeenReleaseVersion.isEmpty ? nil : lastSeenReleaseVersion, current: version)
        guard !sections.isEmpty else { return }
        pendingReleaseNotes = PendingReleaseNotes(version: version, sections: sections)
    }

    var body: some Scene {
        Window("SwiftCull", id: AppDelegate.browserWindowID) {
            Browser(library: library, studio: studio, compact: $compact, inspector: inspector)
                .appAppearance()
                .onAppear {
                    delegate.library = library
                    library.start(arguments: CommandLine.arguments)
                    library.mode = .preview
                    NSApp.activate(ignoringOtherApps: true)
                    showReleaseNotesIfNeeded()
                }
                .sheet(item: $pendingReleaseNotes) { notes in
                    ReleaseNotesSheet(sections: notes.sections) {
                        lastSeenReleaseVersion = notes.version
                        pendingReleaseNotes = nil
                    }
                }
        }
        .defaultSize(width: 1220, height: 820)
        .windowResizability(.contentMinSize)
        .commands {
            SwiftCullCommands(library: library, studio: studio, inspector: inspector)
        }
        Settings {
            Preferences(library: library)
                .appAppearance()
        }
    }
}

private struct PendingReleaseNotes: Identifiable {
    let version: String
    let sections: [ReleaseNotes.Section]
    var id: String { version }
}
