import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static let browserWindowID = "browser"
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
            guard let self else { return event }
            return self.handleKeyDown(event)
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
        let window = event.window ?? NSApp.keyWindow
        let editing = TextInputFocus.isEditing(window?.firstResponder)
        let modal = NSApp.modalWindow != nil || window?.attachedSheet != nil || window?.sheetParent != nil
        let slideshow = library?.slideshowActive == true
        // Route browser selection and undo before AppKit handles the standard shortcuts.
        // Keep text editing and sheets on the standard responder chain.
        if !editing, !modal, !slideshow, window?.identifier?.rawValue == Self.browserWindowID,
           handleBrowserCommand(event) { return nil }
        guard !slideshow,
              let command = ReviewAssistShortcut.command(for: key, isTextInput: editing, isModal: modal) else {
            return event
        }
        ReviewAssistState.toggle(command)
        return nil
    }

    func handleBrowserCommand(_ event: NSEvent) -> Bool {
        guard let library, !library.exporting, !library.editingExport, library.mode != .creation else { return false }
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.charactersIgnoringModifiers?.lowercased(), modifiers) {
        case (" ", []) where library.quick && !library.grid && library.canMove:
            if !event.isARepeat { library.requestDecision(.keep, animate: true) }
        case ("a", .command) where library.canSelectAll:
            if !event.isARepeat { library.beginSelection(all: true) }
        case ("z", [.command, .shift]) where library.canRedoBrowseAction:
            if !event.isARepeat { library.redoBrowseAction() }
        case ("z", .command) where library.canUndoBrowseAction:
            if !event.isARepeat { library.undoBrowseAction() }
        default: return false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let library else { return .terminateNow }
        guard library.busy || library.card.copying || library.importing else {
            library.finish()
            ShareService.shared.cleanupStale()
            return .terminateNow
        }
        Task {
            while library.busy || library.card.copying || library.importing { try? await Task.sleep(for: .milliseconds(80)) }
            library.finish()
            ShareService.shared.cleanupStale()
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
