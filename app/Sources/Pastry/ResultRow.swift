import SwiftUI

/// One result row — a fixed height so moving the selection only crossfades the
/// highlight, never reflows the list (that reflow was the source of the jank).
/// Rows can also be dragged straight into another app to drop the text there.
struct ResultRow: View {
    let clip: Clip
    let selected: Bool
    let onPreview: () -> Void
    let onDelete: () -> Void
    let onTogglePin: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            clip.iconView(selected: selected)

            // Code reads better in its natural shape; everything else as body text.
            Text(clip.preview)
                .font(.system(size: 13, design: clip.kind == .code ? .monospaced : .default))
                .lineLimit(1)
                .foregroundStyle(selected ? Color.white : Color.primary)

            // The domain makes long URLs recognisable when the path is noise.
            if let host = clip.urlHost {
                Text(host)
                    .font(.caption)
                    .lineLimit(1)
                    .foregroundStyle(selected ? AnyShapeStyle(Color.white.opacity(0.7)) : AnyShapeStyle(.tertiary))
            }

            Spacer(minLength: 8)

            // Pin marker on inactive rows so you can see what's pinned at a glance.
            // On the active row the pin button below shows the state instead.
            if clip.pinned, !selected {
                Image(systemName: "pin.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }

            // Where this was copied from, as the app's own icon.
            if let icon = SourceAppIcon.icon(forBundleId: clip.sourceBundleId) {
                Image(nsImage: icon)
                    .resizable()
                    .frame(width: 16, height: 16)
                    .help("Copied from \(clip.sourceApp ?? "unknown app")")
            }

            Text(Self.relativeTime(clip.copiedAt))
                .font(.caption2)
                .foregroundStyle(selected ? AnyShapeStyle(Color.white.opacity(0.75)) : AnyShapeStyle(.tertiary))

            // Row actions: preview / pin / delete. Only the active row shows them,
            // but their space is reserved always so the row doesn't shift.
            HStack(spacing: 10) {
                Button(action: onPreview) {
                    Image(systemName: "eye").font(.system(size: 13))
                }
                .help("Show full text")
                Button(action: onTogglePin) {
                    Image(systemName: clip.pinned ? "pin.fill" : "pin").font(.system(size: 13))
                }
                .help(clip.pinned ? "Unpin" : "Pin to top")
                Button(action: onDelete) {
                    Image(systemName: "trash").font(.system(size: 13))
                }
                .help("Delete this clip")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.white.opacity(0.9))
            .opacity(selected ? 1 : 0)
            .allowsHitTesting(selected)
        }
        .padding(.horizontal, 12)
        .frame(height: 44)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(selected ? AnyShapeStyle(Color.accentColor.gradient) : AnyShapeStyle(Color.clear))
        )
        .contentShape(Rectangle())
        .modifier(ClipDrag(clip: clip))
        .animation(.easeOut(duration: 0.12), value: selected)
    }

    /// Kind-aware drag payload: image clips drag as their PNG file, everything
    /// else as plain text. A ViewModifier because `.draggable` needs one
    /// concrete Transferable type per call site.
    private struct ClipDrag: ViewModifier {
        let clip: Clip

        func body(content: Content) -> some View {
            if let url = clip.imageFileURL {
                content.draggable(ImageFileTransfer(url: url))
            } else {
                content.draggable(clip.content)
            }
        }
    }

    private static let relativeFormatter: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f
    }()

    private static func relativeTime(_ epoch: Double) -> String {
        relativeFormatter.localizedString(for: Date(timeIntervalSince1970: epoch), relativeTo: Date())
    }
}
