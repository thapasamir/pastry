import SwiftUI

/// The Spotlight-style search UI: a query field over filter chips, a results
/// list, and a footer of key hints. Arrow keys move the highlight, Return
/// copies the clip and closes, Tab cycles the kind filter, ⌘1–⌘9 copy the n-th
/// result directly, Esc dismisses. Hover highlights too, but is briefly
/// suppressed after a key press so keyboard navigation doesn't fight the pointer.
struct SearchView: View {
    /// Single source of truth for the panel's size — the window controller
    /// sizes the NSPanel from this so the two can never drift apart.
    static let panelSize = CGSize(width: 640, height: 470)

    @ObservedObject var model: SearchViewModel
    @FocusState private var fieldFocused: Bool

    // After an arrow-key move the list may scroll, sliding a different row under a
    // stationary pointer. Without this gate, that row's onHover would snap the
    // selection back. We ignore hover for a beat after each key press.
    @State private var ignoreHover = false
    @State private var hoverToken = 0
    // Whether the full-text preview card is showing (always for the selected clip).
    @State private var isPreviewing = false

    var body: some View {
        VStack(spacing: 0) {
            field
            Divider().opacity(0.4)
            FilterBar(selected: model.filter, onSelect: model.setFilter)
            content
            footer
        }
        .frame(width: Self.panelSize.width, height: Self.panelSize.height)
        .background(.ultraThinMaterial)
        // Glass sheen: a top highlight fading to a faint bottom shade gives the
        // panel depth instead of looking like flat frosted plastic.
        .overlay(
            LinearGradient(
                colors: [.white.opacity(0.16), .clear, .black.opacity(0.05)],
                startPoint: .top, endPoint: .bottom
            )
            .allowsHitTesting(false)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // Soft, light-catching rim — the hallmark of the glassmorphic look.
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.55), .white.opacity(0.12), .white.opacity(0.04)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
        )
        // Full-text preview, drawn inside the panel rather than as an NSPopover
        // (a real popover is its own window — it would steal key focus and trip
        // the panel's resign-key auto-hide, closing everything).
        .overlay {
            if isPreviewing, model.results.indices.contains(model.selection) {
                PreviewCard(
                    clip: model.results[model.selection],
                    onCopy: model.activateSelection,
                    onDismiss: { isPreviewing = false }
                )
            }
        }
        .onChange(of: model.query) { _, _ in isPreviewing = false }
        .onChange(of: model.filter) { _, _ in isPreviewing = false }
        .onAppear { focusField() }
        // The window opens via reset(), which bumps focusTick — re-grab focus
        // each time, since onAppear only fires on the very first presentation.
        .onChange(of: model.focusTick) { _, _ in
            isPreviewing = false
            focusField()
        }
        // Diagnostic: fires from inside the view's update cycle, so it proves
        // whether the rendered list actually observes new results.
        .onChange(of: model.results) { _, newResults in
            DebugLog.write("VIEW rendered \(newResults.count) results; top=\(newResults.first?.preview ?? "none")")
        }
    }

    /// Focus the search field after the panel opens. Doing it synchronously (or
    /// in onAppear) requests focus before the borderless panel is key, so the
    /// request is dropped and typing goes nowhere. A single delayed attempt can
    /// still lose the race, so re-assert focus a few times — setting it when it's
    /// already focused is a no-op.
    private func focusField() {
        for delay in [0.05, 0.15, 0.30] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                fieldFocused = true
            }
        }
    }

    /// Move the selection by keyboard and mute hover until the pointer next moves
    /// (approximated by a short timeout), so the two input modes don't conflict.
    private func keyboardMove(_ move: () -> Void) {
        // Suppress hover *before* moving, so the row that slides under a
        // stationary pointer can't snap the selection back the instant it moves.
        ignoreHover = true
        hoverToken &+= 1
        let token = hoverToken
        move()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            if token == hoverToken { ignoreHover = false }
        }
    }

    private var field: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.system(size: 18, weight: .medium))
            TextField("Search your clipboard…", text: $model.query)
                .textFieldStyle(.plain)
                .font(.system(size: 21))
                .focused($fieldFocused)
                .onChange(of: model.query) { _, _ in model.queryChanged() }
                .onKeyPress(.downArrow) { keyboardMove(model.moveDown); return .handled }
                .onKeyPress(.upArrow) { keyboardMove(model.moveUp); return .handled }
                .onKeyPress(.return) { model.activateSelection(); return .handled }
                // Tab has no other job in a single-field window, so it cycles
                // the kind filter — fast to reach while typing a query.
                .onKeyPress(.tab) { model.cycleFilter(); return .handled }
                .onKeyPress(.escape) {
                    // Esc closes the preview first, then (if none) the window.
                    if isPreviewing { isPreviewing = false } else { model.close() }
                    return .handled
                }
                // Command-key clip actions: ⌘⌫ delete, ⌘P pin/unpin, ⌘1–⌘9
                // quick-copy the n-th result. Plain keys (Backspace, "p", digits)
                // still edit the query — we only claim them with Command held.
                // ⌘A/⌘C/⌘V are handled earlier by the Edit menu.
                .onKeyPress { press in
                    guard press.modifiers.contains(.command) else { return .ignored }
                    if let digit = press.key.character.wholeNumberValue, (1...9).contains(digit) {
                        model.quickCopy(digit - 1)
                        return .handled
                    }
                    switch press.key {
                    case .delete: model.deleteSelected(); return .handled
                    case KeyEquivalent("p"): model.togglePinSelected(); return .handled
                    default: return .ignored
                    }
                }
        }
        .padding(.horizontal, 20)
        .frame(height: 60)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.errorMessage {
            placeholder(icon: "exclamationmark.triangle", title: "Engine unavailable", subtitle: error)
        } else if model.results.isEmpty {
            emptyPlaceholder
        } else {
            results
        }
    }

    /// Empty-state copy that reflects why the list is empty: no history yet, a
    /// filter with nothing in it, or a search with no matches.
    private var emptyPlaceholder: some View {
        let searching = !model.query.isEmpty
        let scope = model.filter.map { $0.label.lowercased() }
        return placeholder(
            icon: searching ? "magnifyingglass" : "doc.on.clipboard",
            title: searching ? "No matches" : (scope.map { "No \($0) yet" } ?? "Nothing here yet"),
            subtitle: searching
                ? (scope == nil ? "Try a different search." : "Try a different search or filter.")
                : (scope == nil ? "Copy something and it'll show up." : "Press Tab or pick another filter.")
        )
    }

    private var results: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(Array(model.results.enumerated()), id: \.element.id) { index, clip in
                        ResultRow(
                            clip: clip,
                            selected: index == model.selection,
                            onPreview: {
                                model.selection = index
                                isPreviewing = true
                            },
                            onDelete: {
                                model.selection = index
                                model.deleteSelected()
                            },
                            onTogglePin: {
                                model.selection = index
                                model.togglePinSelected()
                            }
                        )
                        .onHover { hovering in
                            if hovering, !ignoreHover { model.selection = index }
                        }
                        .onTapGesture {
                            model.selection = index
                            model.activateSelection()
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
            }
            // Scroll by the selected clip's id — the same identity ForEach uses.
            // A previous `.id(index)` here pinned each row's identity to its
            // position, which fought ForEach's clip-id keying: the row count
            // updated but the rows themselves never repainted with new clips
            // (the "stale until restart" bug). anchor: nil scrolls the minimum
            // needed; instant (no animation) keeps fast arrow nav smooth.
            .onChange(of: model.selection) { _, index in
                guard model.results.indices.contains(index) else { return }
                proxy.scrollTo(model.results[index].id, anchor: nil)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 12) {
            hint("↑↓", "Navigate")
            hint("↵", "Copy")
            hint("⌘P", "Pin")
            hint("⌘⌫", "Delete")
            hint("⌘1…9", "Quick copy")
            hint("esc", "Dismiss")
            Spacer()
            if !model.results.isEmpty {
                Text("\(model.results.count) clip\(model.results.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 34)
        .background(.white.opacity(0.04))
        .overlay(Divider().opacity(0.4), alignment: .top)
    }

    private func hint(_ key: String, _ label: String) -> some View {
        HStack(spacing: 5) {
            Text(key)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.12)))
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func placeholder(icon: String, title: String, subtitle: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 34))
                .foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(subtitle)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }
}
