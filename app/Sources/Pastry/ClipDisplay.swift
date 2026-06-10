import AppKit
import CoreTransferable
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

/// Presentation helpers derived from a clip's content. Kept out of Models.swift
/// so the wire types stay free of SwiftUI.
extension Clip {
    /// Where an `.image` clip's PNG lives on disk, nil for other kinds.
    var imageFileURL: URL? {
        kind == .image ? URL(fileURLWithPath: content) : nil
    }
    /// The actual color of a `.color` clip ("#abc" or "#aabbcc"), shown as a
    /// swatch in place of the kind icon. Nil when the hex doesn't parse.
    var swatchColor: Color? {
        guard kind == .color else { return nil }
        var hex = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255
        )
    }

    /// Host of a `.url` clip ("github.com"), shown as secondary row detail so
    /// long URLs are recognisable at a glance.
    var urlHost: String? {
        guard kind == .url,
              let host = URL(string: content.trimmingCharacters(in: .whitespacesAndNewlines))?.host
        else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Kind icon or, for parseable colors, a filled swatch. Image clips show a
    /// real thumbnail of their pixels. MainActor because the thumbnail and app
    /// icon caches are — view bodies (the only callers) already run there.
    @MainActor
    @ViewBuilder
    func iconView(selected: Bool) -> some View {
        if let swatch = swatchColor {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(swatch)
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.white.opacity(0.3))
                )
                .frame(width: 18, height: 18)
                .frame(width: 22)
        } else if let thumb = ThumbnailCache.thumbnail(for: self) {
            Image(nsImage: thumb)
                .resizable()
                .scaledToFill()
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(.white.opacity(0.25))
                )
        } else {
            Image(systemName: kind.symbol)
                .font(.system(size: 15))
                .foregroundStyle(selected ? Color.white : Color.secondary)
                .frame(width: 22)
        }
    }
}

/// Small downscaled previews of image clips, decoded once via ImageIO (which
/// reads only enough of the PNG to build the thumbnail) and kept in an NSCache
/// so scrolling the list never re-decodes multi-megabyte screenshots.
@MainActor
enum ThumbnailCache {
    private static let cache = NSCache<NSString, NSImage>()

    static func thumbnail(for clip: Clip, maxPixels: CGFloat = 64) -> NSImage? {
        guard let url = clip.imageFileURL else { return nil }
        let key = url.path as NSString
        if let cached = cache.object(forKey: key) { return cached }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels * 2,  // retina
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        let image = NSImage(cgImage: cg, size: .zero)
        cache.setObject(image, forKey: key)
        return image
    }
}

/// Icons of the apps clips were copied from, resolved from the recorded bundle
/// id and cached (NSWorkspace lookups touch the filesystem). A missing app —
/// uninstalled since the copy — yields nil and the UI just omits the badge.
@MainActor
enum SourceAppIcon {
    private static var cache: [String: NSImage?] = [:]

    static func icon(forBundleId bundleId: String?) -> NSImage? {
        guard let bundleId else { return nil }
        if let cached = cache[bundleId] { return cached }
        let icon = NSWorkspace.shared
            .urlForApplication(withBundleIdentifier: bundleId)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[bundleId] = icon
        return icon
    }
}

/// Drag payload for image clips: dragging hands receivers the PNG file itself
/// (Finder copies it, image-aware apps embed the pixels), with the file URL as
/// a fallback for receivers that only take URLs.
struct ImageFileTransfer: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .png) {
            SentTransferredFile($0.url, allowAccessingOriginalFile: true)
        }
        ProxyRepresentation { $0.url }
    }
}
