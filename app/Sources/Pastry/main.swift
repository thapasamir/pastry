import AppKit

// Plain executable bootstrap (no @main): build the app, run as an accessory so
// there is no dock icon — Pastry lives in the menu bar.
//
// Top-level executable code runs on the main thread, but the compiler treats it
// as a nonisolated context — so assert main-actor isolation to construct the
// @MainActor AppDelegate and drive NSApplication.
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
