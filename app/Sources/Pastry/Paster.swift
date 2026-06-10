import AppKit

/// Copies a chosen clip onto the system clipboard.
///
/// Picking a clip puts its content on the clipboard and returns focus to the app
/// you were in, so you can paste it yourself with ⌘V. (The engine's watcher
/// notices the clipboard change and bumps the clip's recency.)
@MainActor
final class Paster {
    private var previousApp: NSRunningApplication?

    func rememberFrontmostApp() {
        previousApp = NSWorkspace.shared.frontmostApplication
    }

    func copy(_ clip: Clip) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(clip.content, forType: .string)
        // Return you to whatever app you were in; ⌘V there pastes the clip.
        previousApp?.activate()
    }
}
