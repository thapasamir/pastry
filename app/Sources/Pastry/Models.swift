import Foundation

/// A coarse content category, mirroring the engine's `ClipKind`. Decoded
/// leniently: a kind this build doesn't know (from a newer engine) falls back
/// to `.text` instead of failing the whole response.
enum ClipKind: String, Codable, CaseIterable {
    case text, url, email, color, code, image

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ClipKind(rawValue: raw) ?? .text
    }

    /// SF Symbol shown beside clips of this kind.
    var symbol: String {
        switch self {
        case .text: return "doc.plaintext"
        case .url: return "link"
        case .email: return "envelope"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .image: return "photo"
        }
    }

    /// Short human label, used by the filter chips and the preview card.
    var label: String {
        switch self {
        case .text: return "Text"
        case .url: return "Links"
        case .email: return "Email"
        case .color: return "Colors"
        case .code: return "Code"
        case .image: return "Images"
        }
    }
}

/// One stored clipboard entry, mirroring the engine's `Clip.to_dict()`.
/// For `.image` clips, `content` is the path of the PNG in the engine's data
/// dir, not the pixels. Source fields are nil for clips captured before they
/// were tracked, or when no app was frontmost.
struct Clip: Codable, Identifiable, Hashable {
    let id: Int
    let content: String
    let preview: String
    let kind: ClipKind
    let createdAt: Double
    let copiedAt: Double
    let pinned: Bool
    let sourceApp: String?
    let sourceBundleId: String?

    enum CodingKeys: String, CodingKey {
        case id, content, preview, kind, pinned
        case createdAt = "created_at"
        case copiedAt = "copied_at"
        case sourceApp = "source_app"
        case sourceBundleId = "source_bundle_id"
    }
}

/// The engine's response envelope: `{"ok": true, "result": ...}` or
/// `{"ok": false, "error": "..."}`. The concrete result shape is per-command.
struct EngineResponse<Result: Decodable>: Decodable {
    let ok: Bool
    let result: Result?
    let error: String?
}

struct ClipsResult: Decodable {
    let clips: [Clip]
}

struct ClipResult: Decodable {
    let clip: Clip
}

struct DeletedResult: Decodable {
    let deleted: Bool
}

struct ClearedResult: Decodable {
    let cleared: Int
}

struct PinnedResult: Decodable {
    let pinned: Bool
}

struct PongResult: Decodable {
    let pong: Bool
}
