import AppKit
import ServiceManagement
import SwiftUI

/// "Start at login" toggle backed by SMAppService. Applies immediately (it
/// talks to launchd, not our config file), shows the failure inline if macOS
/// refuses, and re-reads the real state so the toggle never lies.
private struct LaunchAtLoginToggle: View {
    @State private var enabled = SMAppService.mainApp.status == .enabled
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Start Pastry at login", isOn: $enabled)
                .onChange(of: enabled) { _, on in apply(on) }
            if let error {
                Text(error).font(.caption).foregroundStyle(.red)
            }
        }
    }

    private func apply(_ on: Bool) {
        // No-op when already in the requested state — also breaks the loop when
        // a failed apply resets the toggle and re-triggers onChange.
        guard on != (SMAppService.mainApp.status == .enabled) else { return }
        do {
            if on {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            error = nil
        } catch {
            self.error = "Couldn't update login item: \(error.localizedDescription)"
            enabled = SMAppService.mainApp.status == .enabled
        }
    }
}

/// Records a global shortcut: click to arm, then the next key combo (with at
/// least one modifier) is captured via a local event monitor and consumed.
private struct ShortcutRecorder: View {
    @Binding var hotKey: HotKeyConfig
    @State private var recording = false
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Type a shortcut…" : hotKey.display) {
            recording ? stop() : start()
        }
        .frame(minWidth: 130)
        .onDisappear(perform: stop)
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let carbon = carbonModifiers(from: event.modifierFlags)
            guard carbon != 0 else { return nil }  // require a modifier; ignore bare keys
            let label = (event.charactersIgnoringModifiers ?? "").uppercased()
            hotKey = HotKeyConfig(
                keyCode: Int(event.keyCode),
                carbonModifiers: carbon,
                label: label.isEmpty ? "?" : label
            )
            stop()
            return nil  // consume so the key doesn't leak into the field
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// Settings form: global shortcut + history retention. "Save" hands the new
/// config back to the app, which persists it and applies it.
struct SettingsView: View {
    @State private var maxItems: String
    @State private var maxAgeDays: String
    @State private var imageMaxAgeDays: String
    @State private var hotKey: HotKeyConfig
    private let onSave: (AppConfig) -> Void

    init(config: AppConfig, onSave: @escaping (AppConfig) -> Void) {
        _maxItems = State(initialValue: String(config.maxItems))
        _maxAgeDays = State(initialValue: String(config.maxAgeDays))
        _imageMaxAgeDays = State(initialValue: String(config.imageMaxAgeDays))
        _hotKey = State(initialValue: config.hotKey)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Pastry Settings").font(.title2.weight(.semibold))

            VStack(alignment: .leading, spacing: 8) {
                Text("General").font(.headline)
                LaunchAtLoginToggle()
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("Shortcut").font(.headline)
                HStack {
                    Text("Open Pastry")
                    Spacer()
                    ShortcutRecorder(hotKey: $hotKey)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                Text("History").font(.headline)
                HStack {
                    Text("Keep at most")
                    TextField("0", text: $maxItems).frame(width: 64)
                    Text("items  (0 = unlimited)").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Delete older than")
                    TextField("0", text: $maxAgeDays).frame(width: 64)
                    Text("days  (0 = never)").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Delete images after")
                    TextField("0", text: $imageMaxAgeDays).frame(width: 64)
                    Text("days  (0 = never)").foregroundStyle(.secondary)
                }
                Text("Images take far more disk space than text, so they can have their own, shorter limit. Pinned clips are never auto-deleted. Retention changes restart the engine.")
                    .font(.caption).foregroundStyle(.tertiary)
            }

            HStack {
                Spacer()
                Button("Save") {
                    onSave(AppConfig(
                        maxItems: max(0, Int(maxItems) ?? 0),
                        maxAgeDays: max(0, Int(maxAgeDays) ?? 0),
                        imageMaxAgeDays: max(0, Int(imageMaxAgeDays) ?? 0),
                        hotKey: hotKey
                    ))
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 400)
    }
}

/// Hosts the settings form in a standard titled window (rebuilt each open so it
/// reflects the current config and starts with fresh field state).
@MainActor
final class SettingsWindowController {
    private var window: NSWindow?

    func show(config: AppConfig, onSave: @escaping (AppConfig) -> Void) {
        let view = SettingsView(config: config) { [weak self] newConfig in
            onSave(newConfig)
            self?.window?.close()
        }
        let hosting = NSHostingController(rootView: view)

        if let window {
            window.contentViewController = hosting
        } else {
            let window = NSWindow(contentViewController: hosting)
            window.title = "Pastry Settings"
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            self.window = window
        }

        NSApp.activate(ignoringOtherApps: true)
        window?.center()
        window?.makeKeyAndOrderFront(nil)
    }
}
