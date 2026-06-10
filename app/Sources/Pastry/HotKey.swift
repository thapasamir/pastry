import AppKit
import Carbon.HIToolbox

/// A system-wide hotkey registered through Carbon's `RegisterEventHotKey`.
///
/// Unlike a global `NSEvent` monitor, this captures the combo even when another
/// app is frontmost and needs no Accessibility permission. The Carbon API hands
/// events to a single C handler, so instances register themselves in a table
/// keyed by id and the handler dispatches by looking the id up.
final class HotKey {
    private var ref: EventHotKeyRef?
    private let callback: () -> Void
    private let identifier: UInt32

    private static var registry: [UInt32: HotKey] = [:]
    private static var nextID: UInt32 = 1
    private static var handlerInstalled = false
    private static let signature = fourCharCode("RCLP")

    /// - Parameters:
    ///   - keyCode: a `kVK_*` virtual key code (e.g. `kVK_ANSI_V`).
    ///   - modifiers: a Carbon modifier mask (e.g. `cmdKey | shiftKey`).
    init?(keyCode: Int, modifiers: Int, callback: @escaping () -> Void) {
        self.callback = callback
        self.identifier = HotKey.nextID
        HotKey.nextID += 1
        HotKey.installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(signature: HotKey.signature, id: identifier)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(keyCode), UInt32(modifiers), hotKeyID,
            GetApplicationEventTarget(), 0, &ref
        )
        guard status == noErr, let ref else { return nil }
        self.ref = ref
        HotKey.registry[identifier] = self
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        HotKey.registry[identifier] = nil
    }

    private func fire() { callback() }

    private static func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }
        handlerInstalled = true

        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    event, EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID), nil,
                    MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID
                )
                if err == noErr, let hotKey = HotKey.registry[hotKeyID.id] {
                    hotKey.fire()
                }
                return noErr
            },
            1, &spec, nil, nil
        )
    }
}

private func fourCharCode(_ string: String) -> OSType {
    string.utf8.prefix(4).reduce(0) { ($0 << 8) + OSType($1) }
}
