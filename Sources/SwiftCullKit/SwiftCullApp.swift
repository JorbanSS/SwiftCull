import SwiftUI

struct SwiftCullApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var library = Library()
    @ViewState private var studio = CreationStudio()

    @AppStorage("showQuickFolders") private var showFolders = true
    @ViewState private var compact = false

    private var inspector: Binding<Bool> {
        Binding {
            library.showInspector && !(library.browsing && compact && showFolders)
        } set: { visible in
            if visible && library.browsing && compact { showFolders = false }
            library.showInspector = visible
        }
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
