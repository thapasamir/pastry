import AppKit
import Carbon.HIToolbox

/// A global-hotkey definition, stored as Carbon codes so it round-trips straight
/// into `RegisterEventHotKey`. `label` is the display character captured when the
/// shortcut was recorded (mapping a keyCode back to a glyph is otherwise fiddly).
struct HotKeyConfig: Codable, Equatable {
    var keyCode: Int
    var carbonModifiers: Int
    var label: String

    static let `default` = HotKeyConfig(
        keyCode: kVK_ANSI_V, carbonModifiers: cmdKey | shiftKey, label: "V"
    )

    enum CodingKeys: String, CodingKey {
        case keyCode = "key_code"
        case carbonModifiers = "carbon_modifiers"
        case label
    }

    /// Human display like "⌘⇧V" (order matches Apple's: ⌃⌥⇧⌘).
    var display: String {
        var s = ""
        if carbonModifiers & controlKey != 0 { s += "⌃" }
        if carbonModifiers & optionKey != 0 { s += "⌥" }
        if carbonModifiers & shiftKey != 0 { s += "⇧" }
        if carbonModifiers & cmdKey != 0 { s += "⌘" }
        return s + label
    }

    /// Cocoa modifier flags, for showing the shortcut on an NSMenuItem.
    var cocoaModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if carbonModifiers & cmdKey != 0 { flags.insert(.command) }
        if carbonModifiers & shiftKey != 0 { flags.insert(.shift) }
        if carbonModifiers & optionKey != 0 { flags.insert(.option) }
        if carbonModifiers & controlKey != 0 { flags.insert(.control) }
        return flags
    }
}

/// Convert Cocoa modifier flags (from a recorded NSEvent) to a Carbon mask.
func carbonModifiers(from flags: NSEvent.ModifierFlags) -> Int {
    var mask = 0
    if flags.contains(.command) { mask |= cmdKey }
    if flags.contains(.shift) { mask |= shiftKey }
    if flags.contains(.option) { mask |= optionKey }
    if flags.contains(.control) { mask |= controlKey }
    return mask
}

/// User-editable settings, persisted to `~/.pastry/config.json` — the same file
/// the Python engine reads for `max_items` / `max_age_days` (it ignores
/// `hotkey`). Decoding is lenient so a partial or engine-written file still loads.
struct AppConfig: Codable, Equatable {
    var maxItems: Int
    var maxAgeDays: Int
    /// Extra age cap for image clips only (days, 0 = none) — images dwarf text
    /// on disk, so they usually warrant a shorter leash.
    var imageMaxAgeDays: Int
    var hotKey: HotKeyConfig

    static let `default` = AppConfig(
        maxItems: 0, maxAgeDays: 0, imageMaxAgeDays: 0, hotKey: .default
    )

    enum CodingKeys: String, CodingKey {
        case maxItems = "max_items"
        case maxAgeDays = "max_age_days"
        case imageMaxAgeDays = "image_max_age_days"
        case hotKey = "hotkey"
    }

    init(maxItems: Int, maxAgeDays: Int, imageMaxAgeDays: Int, hotKey: HotKeyConfig) {
        self.maxItems = maxItems
        self.maxAgeDays = maxAgeDays
        self.imageMaxAgeDays = imageMaxAgeDays
        self.hotKey = hotKey
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        maxItems = (try? c.decode(Int.self, forKey: .maxItems)) ?? 0
        maxAgeDays = (try? c.decode(Int.self, forKey: .maxAgeDays)) ?? 0
        imageMaxAgeDays = (try? c.decode(Int.self, forKey: .imageMaxAgeDays)) ?? 0
        hotKey = (try? c.decode(HotKeyConfig.self, forKey: .hotKey)) ?? .default
    }
}

/// Reads and writes the shared config file under the data directory.
enum ConfigStore {
    static var url: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".pastry/config.json")
    }

    static func load() -> AppConfig {
        guard let data = try? Data(contentsOf: url),
              let config = try? JSONDecoder().decode(AppConfig.self, from: data)
        else { return .default }
        return config
    }

    static func save(_ config: AppConfig) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try? data.write(to: url)
    }
}
