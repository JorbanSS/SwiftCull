import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var library: Library?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let stored = UserDefaults.standard.string(forKey: AppAppearance.storageKey)
        AppAppearance.apply(stored ?? AppAppearance.system.rawValue)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library else { return .terminateNow }
        guard library.busy || library.card.copying || library.importing else {
            library.finish()
            AirDropSharer.shared.cleanupStale()
            return .terminateNow
        }
        Task {
            while library.busy || library.card.copying || library.importing { try? await Task.sleep(for: .milliseconds(80)) }
            library.finish()
            AirDropSharer.shared.cleanupStale()
            if let issue = library.issue {
                let alert = NSAlert()
                alert.messageText = "有更改未能保存"
                alert.informativeText = issue
                alert.runModal()
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
