import AppKit
import Carbon.HIToolbox

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var statusLine: NSMenuItem!

    private let engine = EngineProcess()
    private let paster = Paster()
    private lazy var search = SearchWindowController(engine: engine.client, paster: paster)
    private let settingsWindow = SettingsWindowController()
    private var config = ConfigStore.load()
    private var hotKey: HotKey?
    private var debugSignal: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installEditMenu()
        buildStatusItem()

        engine.onStatusChange = { [weak self] status in
            self?.statusLine.title = status.menuLabel
        }
        engine.start()

        // Register the configured global shortcut (default ⌘⇧V). The Carbon
        // handler fires on the main thread, so driving the UI here is safe.
        registerHotKey(config.hotKey)

        // Debug affordance: `kill -USR1 <pid>` toggles the search window, so it
        // can be driven without the GUI hotkey when diagnosing refresh issues.
        signal(SIGUSR1, SIG_IGN)
        let src = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
        src.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.search.toggle() }
        }
        src.resume()
        debugSignal = src
    }

    func applicationWillTerminate(_ notification: Notification) {
        engine.stop()
    }

    /// (Re)register the global hotkey, replacing any previous one (HotKey's deinit
    /// unregisters it). Failure means another app owns the combo.
    private func registerHotKey(_ hk: HotKeyConfig) {
        hotKey = nil
        hotKey = HotKey(keyCode: hk.keyCode, modifiers: hk.carbonModifiers) { [weak self] in
            MainActor.assumeIsolated { self?.search.toggle() }
        }
        if hotKey == nil {
            NSLog("Pastry: could not register hotkey \(hk.display) — it may be in use by another app. Use the menu bar icon to open search.")
        }
    }

    @objc private func openSettings() {
        settingsWindow.show(config: config) { [weak self] newConfig in
            guard let self else { return }
            let retentionChanged = newConfig.maxItems != self.config.maxItems
                || newConfig.maxAgeDays != self.config.maxAgeDays
                || newConfig.imageMaxAgeDays != self.config.imageMaxAgeDays
            let hotKeyChanged = newConfig.hotKey != self.config.hotKey

            self.config = newConfig
            ConfigStore.save(newConfig)
            self.rebuildMenu()                     // refresh the shortcut shown in the menu
            if hotKeyChanged { self.registerHotKey(newConfig.hotKey) }
            if retentionChanged { self.engine.restart() }  // engine reads limits on start
        }
    }

    /// Install a main menu carrying a standard Edit menu. We're an accessory app
    /// with no visible menu bar, but macOS routes the text-editing shortcuts
    /// (⌘A/⌘C/⌘V/⌘X/⌘Z) through the Edit menu's key equivalents — without it they
    /// do nothing in the search field. The menu isn't shown; it exists only so
    /// those keys reach the focused text control. Nil actions target the first
    /// responder (the field editor).
    private func installEditMenu() {
        let mainMenu = NSMenu()
        let editItem = NSMenuItem()
        mainMenu.addItem(editItem)

        let edit = NSMenu(title: "Edit")
        editItem.submenu = edit
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        NSApp.mainMenu = mainMenu
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "doc.on.clipboard", accessibilityDescription: "Pastry"
        )
        rebuildMenu()
    }

    /// (Re)build the status-bar menu. Separate from creating the status item so
    /// it can be refreshed (e.g. after the shortcut changes) without spawning a
    /// duplicate menu-bar icon.
    private func rebuildMenu() {
        let menu = NSMenu()
        statusLine = NSMenuItem(title: EngineProcess.Status.starting.menuLabel, action: nil, keyEquivalent: "")
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())

        // Show the configured global shortcut next to the item so it's
        // discoverable. The menu accelerator only fires while the menu is open;
        // the real system-wide trigger is the Carbon hotkey registered above.
        let open = NSMenuItem(
            title: "Open Search",
            action: #selector(openSearch),
            keyEquivalent: config.hotKey.label.lowercased()
        )
        open.keyEquivalentModifierMask = config.hotKey.cocoaModifiers
        menu.addItem(open)

        menu.addItem(withTitle: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Clear History…", action: #selector(clearHistory), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Pastry", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items where item.action != nil {
            item.target = self
        }
        statusItem.menu = menu
    }

    @objc private func openSearch() {
        search.show()
    }

    @objc private func clearHistory() {
        // Confirm first — this is destructive and irreversible. Activate so the
        // alert comes to the front for this accessory (menu-bar-only) app.
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Clear all clipboard history?"
        alert.informativeText = "This permanently deletes every saved clip and cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Clear All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        Task {
            do {
                let count = try await engine.client.clearAll()
                NSLog("Pastry: cleared \(count) clips")
            } catch {
                NSLog("Pastry: clear failed: \(error)")
            }
        }
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }
}
