import AppKit
import QuartzCore
import SwiftUI

/// Borderless, floating panel that hosts the SwiftUI search UI — the Spotlight
/// look. A plain `NSWindow` can't become key when borderless, so this overrides
/// `canBecomeKey` to accept typing.
final class SpotlightPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .floating
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        // We drive the show/hide animation ourselves (fade + rise), so opt out
        // of the system's window animation to avoid a double effect.
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the panel and its view model: shows it centered, focuses the field, and
/// hides it on dismissal or click-away.
@MainActor
final class SearchWindowController: NSObject, NSWindowDelegate {
    private let panel: SpotlightPanel
    private let model: SearchViewModel
    private let paster: Paster
    private var isHiding = false
    private var pollTimer: Timer?

    init(engine: EngineClient, paster: Paster) {
        self.paster = paster
        self.model = SearchViewModel(engine: engine)
        self.panel = SpotlightPanel(
            contentRect: NSRect(origin: .zero, size: SearchView.panelSize)
        )
        super.init()

        model.onSelect = { [weak self] clip in self?.copy(clip) }
        model.onClose = { [weak self] in self?.hide() }

        panel.contentView = NSHostingView(rootView: SearchView(model: model))
        panel.delegate = self
    }

    func toggle() {
        NSLog("Pastry[ui]: toggle() — panel.isVisible=\(panel.isVisible)")
        panel.isVisible ? hide() : show()
    }

    func show() {
        DebugLog.write("show() — was isVisible=\(panel.isVisible), isHiding=\(isHiding)")
        // Remember who was frontmost so we can paste back into it later. Capture
        // before we activate, while the target app is still in front.
        paster.rememberFrontmostApp()
        position()
        model.reset()
        NSApp.activate(ignoringOtherApps: true)

        // Animate in: start a touch lower and transparent, then rise + fade to
        // the resting frame. Feels like the panel floats up into place.
        let resting = panel.frame
        var start = resting
        start.origin.y -= 12
        panel.setFrame(start, display: false)
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().alphaValue = 1
            panel.animator().setFrame(resting, display: true)
        }

        startPolling()
    }

    /// While the panel is open, re-fetch recent clips on a short timer so newly
    /// copied items appear live — independent of any focus/visibility event.
    private func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.refreshIfRecent() }
        }
    }

    private func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func hide() {
        guard panel.isVisible, !isHiding else { return }
        isHiding = true
        stopPolling()
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            // Animation completion handlers fire on the main thread.
            MainActor.assumeIsolated {
                guard let self else { return }
                self.panel.orderOut(nil)
                self.panel.alphaValue = 1
                self.isHiding = false
            }
        })
    }

    private func copy(_ clip: Clip) {
        hide()
        paster.copy(clip)
    }

    private func position() {
        // Center on whichever screen the pointer is on (not always the main
        // display), then nudge up a little so it sits slightly above center —
        // the Spotlight feel — without flying to the top of the screen.
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
        guard let screen else { return }
        let visible = screen.visibleFrame
        let frame = panel.frame
        let x = visible.midX - frame.width / 2
        let y = visible.midY - frame.height / 2 + visible.height * 0.10
        // Snap to whole pixels so text stays crisp (subpixel origins blur it).
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    func windowDidBecomeKey(_ notification: Notification) {
        // Re-fetch every time the panel gains focus — on first open, on reopen,
        // and when the user clicks back after copying elsewhere. show() alone
        // only refreshes when the panel was fully hidden first, so a panel that
        // stayed visible across an app-switch would otherwise show stale history.
        DebugLog.write("windowDidBecomeKey -> refresh()")
        model.refresh()
    }

    func windowDidResignKey(_ notification: Notification) {
        NSLog("Pastry[ui]: windowDidResignKey -> hide()")
        hide()
    }
}
