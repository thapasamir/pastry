import Foundation

/// Drives the search UI: debounces the query, talks to the engine, and tracks
/// the highlighted result. An empty query shows recent clips.
@MainActor
final class SearchViewModel: ObservableObject {
    @Published var query = ""
    @Published private(set) var results: [Clip] = []
    @Published var selection = 0
    @Published private(set) var errorMessage: String?
    /// Active kind filter (the chips under the field); nil shows all kinds.
    @Published private(set) var filter: ClipKind?
    /// Bumped each time the window opens so the view can (re-)focus the field.
    @Published private(set) var focusTick = 0

    var onSelect: ((Clip) -> Void)?
    var onClose: (() -> Void)?

    private let engine: EngineClient
    private var searchTask: Task<Void, Never>?

    init(engine: EngineClient) {
        self.engine = engine
    }

    /// Called when the window opens: clear the field and filter, show recent clips.
    func reset() {
        query = ""
        filter = nil
        selection = 0
        focusTick &+= 1
        runSearch(debounce: false)
    }

    /// Narrow results to one kind (nil = all). Chips call this; Tab cycles it.
    func setFilter(_ kind: ClipKind?) {
        guard kind != filter else { return }
        filter = kind
        runSearch(debounce: false)
    }

    /// Step the filter All → Text → Links → Email → Colors → Code → All.
    func cycleFilter() {
        let order: [ClipKind?] = [nil] + ClipKind.allCases
        let current = order.firstIndex(of: filter) ?? 0
        setFilter(order[(current + 1) % order.count])
    }

    /// Copy the n-th visible result directly (⌘1–⌘9), skipping navigation.
    func quickCopy(_ index: Int) {
        guard results.indices.contains(index) else { return }
        selection = index
        onSelect?(results[index])
    }

    /// Re-run the current query without clearing the field. Used when the window
    /// regains focus so newly-copied clips appear without reopening or restarting.
    /// Preserves the highlight — only a new query or (re)opening jumps to the top.
    func refresh() {
        runSearch(debounce: false, resetSelection: false)
    }

    /// Re-fetch only while showing recent clips (empty query). Safe to call on a
    /// timer: it keeps the open window live without re-running an active search
    /// (which would embed every tick) or disturbing the user's highlight.
    func refreshIfRecent() {
        guard query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        runSearch(debounce: false, resetSelection: false)
    }

    func queryChanged() {
        runSearch(debounce: true)
    }

    func moveUp() {
        if selection > 0 { selection -= 1 }
    }

    func moveDown() {
        if selection < results.count - 1 { selection += 1 }
    }

    func activateSelection() {
        guard results.indices.contains(selection) else { return }
        onSelect?(results[selection])
    }

    /// Delete the highlighted clip from history (store + index) and drop it from
    /// the list right away, keeping the highlight on a sensible neighbour.
    func deleteSelected() {
        guard results.indices.contains(selection) else { return }
        let clip = results[selection]
        let removedIndex = selection
        Task {
            do {
                try await engine.delete(id: clip.id)
                // Re-find by id: a refresh may have reordered things meanwhile.
                if let index = results.firstIndex(where: { $0.id == clip.id }) {
                    results.remove(at: index)
                }
                selection = min(removedIndex, max(0, results.count - 1))
                errorMessage = nil
            } catch {
                errorMessage = String(describing: error)
            }
        }
    }

    /// Pin or unpin the highlighted clip, then refresh so it re-sorts (pinned
    /// clips float to the top). The highlight follows the clip by id.
    func togglePinSelected() {
        guard results.indices.contains(selection) else { return }
        let clip = results[selection]
        Task {
            do {
                try await engine.setPin(id: clip.id, pinned: !clip.pinned)
                refresh()
                errorMessage = nil
            } catch {
                errorMessage = String(describing: error)
            }
        }
    }

    func close() {
        onClose?()
    }

    private func runSearch(debounce: Bool, resetSelection: Bool = true) {
        searchTask?.cancel()
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask = Task {
            if debounce {
                try? await Task.sleep(for: .milliseconds(150))
                if Task.isCancelled { return }
            }
            do {
                let clips = text.isEmpty
                    ? try await engine.recent(limit: 50, kind: filter)
                    : try await engine.search(query: text, limit: 30, kind: filter)
                if Task.isCancelled { return }
                DebugLog.write("fetch \(text.isEmpty ? "<recent>" : "search=\(text)") -> \(clips.count) clips; top=\(clips.first?.preview ?? "none")")
                errorMessage = nil

                // Nothing changed (the common case for the refresh poll): leave the
                // list and the user's highlight completely untouched — otherwise the
                // poll would yank the selection back to the top while they hover.
                guard clips != results else { return }

                // Remember the highlighted clip so a background refresh can keep the
                // highlight on it rather than snapping to the top when the list shifts.
                let selectedID = results.indices.contains(selection) ? results[selection].id : nil
                results = clips
                if resetSelection {
                    selection = 0
                } else if let selectedID, let index = clips.firstIndex(where: { $0.id == selectedID }) {
                    selection = index
                } else {
                    selection = min(selection, max(0, clips.count - 1))
                }
            } catch {
                if Task.isCancelled { return }
                results = []
                errorMessage = String(describing: error)
            }
        }
    }
}
