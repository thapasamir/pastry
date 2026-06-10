import SwiftUI

/// Dimmed scrim + a floating card showing one clip's full, scrollable content
/// with its kind and size up top and when it was last copied below. Code is
/// shown monospaced; the text is selectable so a snippet can be lifted with ⌘C.
struct PreviewCard: View {
    let clip: Clip
    let onCopy: () -> Void
    let onDismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.4)
                .contentShape(Rectangle())
                .onTapGesture(perform: onDismiss)

            VStack(alignment: .leading, spacing: 10) {
                header
                if let url = clip.imageFileURL, let image = NSImage(contentsOf: url) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                } else {
                    ScrollView {
                        Text(clip.content)
                            .font(.system(size: 13, design: clip.kind == .code ? .monospaced : .default))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                Text(provenance)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(width: 540, height: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(.white.opacity(0.18))
            )
            .shadow(radius: 24, y: 8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 10) {
            clip.iconView(selected: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(clip.kind.label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Text(stats)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            // Copies this clip and closes — same as Return. The drag-to-select
            // text + ⌘C also works for grabbing just part of it.
            Button(action: onCopy) {
                Label("Copy", systemImage: "doc.on.doc")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            Text("esc to close").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    private var stats: String {
        // An image's content is a file path — its preview ("Image 1440×900 ·
        // 2.1 MB") already says everything counts would.
        if clip.kind == .image { return clip.preview }
        let chars = clip.content.count
        let words = clip.content.split(whereSeparator: \.isWhitespace).count
        let lines = clip.content.split(separator: "\n", omittingEmptySubsequences: false).count
        return "\(chars) characters · \(words) words · \(lines) line\(lines == 1 ? "" : "s")"
    }

    /// "Copied from Safari · Jun 10, 2026 at 8:14 PM" — source omitted when unknown.
    private var provenance: String {
        let when = Self.fullDate(clip.copiedAt)
        if let app = clip.sourceApp { return "Copied from \(app) · \(when)" }
        return "Copied \(when)"
    }

    private static func fullDate(_ epoch: Double) -> String {
        Date(timeIntervalSince1970: epoch)
            .formatted(date: .abbreviated, time: .shortened)
    }
}
