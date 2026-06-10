import SwiftUI

/// Row of kind-filter chips under the search field. Click a chip to narrow the
/// results to one content category; Tab cycles through them from the keyboard.
struct FilterBar: View {
    let selected: ClipKind?
    let onSelect: (ClipKind?) -> Void

    var body: some View {
        HStack(spacing: 6) {
            chip(label: "All", kind: nil)
            ForEach(ClipKind.allCases, id: \.self) { kind in
                chip(label: kind.label, kind: kind, symbol: kind.symbol)
            }
            Spacer()
            Text("⇥ cycles")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
    }

    private func chip(label: String, kind: ClipKind?, symbol: String? = nil) -> some View {
        let isOn = kind == selected
        return Button {
            onSelect(kind)
        } label: {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 9, weight: .medium))
                }
                Text(label).font(.system(size: 11, weight: isOn ? .semibold : .regular))
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    isOn ? AnyShapeStyle(Color.accentColor.gradient)
                         : AnyShapeStyle(Color.white.opacity(0.08))
                )
            )
            .overlay(Capsule().strokeBorder(.white.opacity(isOn ? 0 : 0.10)))
            .foregroundStyle(isOn ? Color.white : Color.secondary)
        }
        .buttonStyle(.plain)
        .animation(.easeOut(duration: 0.12), value: isOn)
    }
}
