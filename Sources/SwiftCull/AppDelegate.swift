import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var library: Library?
    private var keyMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let stored = UserDefaults.standard.string(forKey: AppAppearance.storageKey)
        AppAppearance.apply(stored ?? AppAppearance.system.rawValue)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(textFocusChanged(_:)),
                           name: NSText.didBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(textFocusChanged(_:)),
                           name: NSText.didEndEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(textFocusChanged(_:)),
                           name: NSWindow.didBecomeKeyNotification, object: nil)
        center.addObserver(self, selector: #selector(textFocusChanged(_:)),
                           name: NSWindow.didResignKeyNotification, object: nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handleKeyDown(event) ?? event
        }
    }

    @objc private func textFocusChanged(_ notification: Notification) {
        TextInputFocus.shared.refresh()
        Task { @MainActor in TextInputFocus.shared.refresh() }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        let flags = event.modifierFlags
        let key = ReviewAssistShortcut.Key(
            characters: event.charactersIgnoringModifiers,
            command: flags.contains(.command), control: flags.contains(.control),
            option: flags.contains(.option), shift: flags.contains(.shift),
            isRepeat: event.isARepeat)
        let editing = TextInputFocus.isEditing(NSApp.keyWindow?.firstResponder)
        let modal = NSApp.modalWindow != nil || event.window?.attachedSheet != nil
        guard let command = ReviewAssistShortcut.command(for: key, isTextInput: editing, isModal: modal) else {
            return event
        }
        ReviewAssistState.toggle(command)
        return nil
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
