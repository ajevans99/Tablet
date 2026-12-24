import SQLiteCore
import SwiftUI

/// ⌘K: type to jump to a table, view or column. `orders.total` narrows columns to a table.
struct CommandPalette: View {
    var session: DatabaseSession
    @State private var query = ""
    @State private var highlighted: PaletteItem.ID?
    /// The highlight slides from row to row.
    @Namespace private var highlight
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var results: [PaletteResult] {
        PaletteSearch.results(for: query, in: session.paletteItems)
    }

    var body: some View {
        let results = self.results
        let highlightedID = highlightedResult(in: results)?.id
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                PaletteField(
                    text: $query,
                    prompt: "Jump to a table, view, or column",
                    onMove: { move($0, in: results) },
                    onSubmit: { open(highlightedResult(in: results)?.item) },
                    onCancel: { session.showsCommandPalette = false }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            if !results.isEmpty {
                Divider()
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(results) { result in
                                PaletteRow(result: result, isHighlighted: result.id == highlightedID, highlight: highlight)
                                    .id(result.id)
                                    .onTapGesture { open(result.item) }
                            }
                        }
                        .padding(6)
                        .animation(reduceMotion ? nil : .snappy(duration: 0.18), value: highlightedID)
                    }
                    .frame(maxHeight: 380)
                    .fixedSize(horizontal: false, vertical: true)
                    .onChange(of: highlighted) { _, id in
                        if let id { proxy.scrollTo(id) }
                    }
                }
            } else if !query.isEmpty {
                Divider()
                Text("No tables or columns match “\(query)”")
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity)
            }
        }
        #if os(macOS)
        .frame(width: 560)
        #else
        .frame(maxWidth: 560)
        #endif
        // The panel grows and shrinks with the results.
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: results.count)
        .panelGlass(in: .rect(cornerRadius: 18))
        .shadow(color: .black.opacity(0.25), radius: 24, y: 10)
        #if !os(macOS)
        .padding(.horizontal, 16)
        #endif
        .onChange(of: query) { highlighted = nil }
        .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
        .accessibilityAddTraits(.isModal)
    }

    /// The highlighted result, or the first one before the arrow keys are used.
    private func highlightedResult(in results: [PaletteResult]) -> PaletteResult? {
        results.first { $0.id == highlighted } ?? results.first
    }

    private func move(_ delta: Int, in results: [PaletteResult]) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex { $0.id == highlightedResult(in: results)?.id } ?? 0
        highlighted = results[min(max(current + delta, 0), results.count - 1)].id
    }

    private func open(_ item: PaletteItem?) {
        guard let item else { return }
        session.open(item)
    }
}

private struct PaletteRow: View {
    var result: PaletteResult
    var isHighlighted: Bool
    var highlight: Namespace.ID

    var body: some View {
        let item = result.item
        HStack(spacing: 10) {
            Image(systemName: item.symbolName)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white) : AnyShapeStyle(.tint))
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(highlightedName)
                    .lineLimit(1)
                if item.kind == .column {
                    Text(item.declaredType.isEmpty ? item.tableName : "\(item.tableName) · \(item.declaredType)")
                        .font(.caption)
                        .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.secondary))
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Text(item.kindName)
                .font(.caption)
                .foregroundStyle(isHighlighted ? AnyShapeStyle(.white.opacity(0.8)) : AnyShapeStyle(.tertiary))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(isHighlighted ? .white : .primary)
        .background {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 8).fill(.tint)
                    .matchedGeometryEffect(id: "highlight", in: highlight)
            }
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(item.kind == .column ? "\(item.name), column of \(item.tableName)" : "\(item.name), \(item.kindName)")
        .accessibilityAddTraits(isHighlighted ? [.isButton, .isSelected] : .isButton)
    }

    private var highlightedName: AttributedString {
        var name = AttributedString()
        let matched = Set(result.offsets)
        for (offset, character) in result.item.name.enumerated() {
            var piece = AttributedString(String(character))
            if matched.contains(offset) { piece.inlinePresentationIntent = .stronglyEmphasized }
            name += piece
        }
        return name
    }
}
