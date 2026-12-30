import SQLiteCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Shows one inspected value in the ways that suit it, with a picker when there are several.
struct ValueViewer: View {
    var value: InspectedValue
    /// The way to show the value picked with the picker. The inspector keeps it while the focus
    /// stays in one column.
    @Binding var chosenMode: ValueMode?
    /// Whether a ``ValueCard`` frames the value, so it needs no frame of its own.
    var isInCard = false
    var showWholeValue: () -> Void

    private var mode: ValueMode? { chosenMode[in: value.modes] }

    var body: some View {
        VStack(alignment: .leading, spacing: isInCard ? 0 : 8) {
            if !isInCard {
                if hasReadings { InterpretationList(interpretations: value.interpretations) }
                if value.modes.count > 1 {
                    ValueModePicker(modes: value.modes, chosenMode: $chosenMode)
                }
            }
            content
                .frame(maxWidth: .infinity, maxHeight: fitsContent ? nil : .infinity, alignment: .topLeading)
            if isInCard, hasReadings, link == nil {
                InterpretationList(interpretations: value.interpretations)
                    .modifier(CardPadding(edges: [.horizontal, .bottom]))
            }
            footer.modifier(CardPadding(isOn: isInCard))
            if isInCard, let link {
                Link(destination: link) {
                    CardRow(systemImage: "arrow.up.right") { Text("Open Link") }
                }
            }
        }
    }

    /// Whether to list the value's other readings here. A number has its own beside it.
    private var hasReadings: Bool { !value.interpretations.isEmpty && mode != .number }
    private var link: URL? { value.interpretations.first?.url }

    /// Whether the value takes only the height it needs, leaving the rest to the row's values.
    private var fitsContent: Bool {
        #if os(macOS)
        false
        #else
        switch mode {
        case .null?, .number?, .text?: true
        default: false
        }
        #endif
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case .null? where isInCard:
            Text("NULL").foregroundStyle(.secondary).modifier(CardPadding())
        case .null?:
            VStack(spacing: 6) {
                Text("NULL")
                    .font(.callout.weight(.semibold).monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.quaternary, in: .capsule)
                Text("No value")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, minHeight: 80)
        case .text? where isInCard && value.text?.isEmpty == true:
            Text("Empty").foregroundStyle(.tertiary).modifier(CardPadding())
        case .number?:
            VStack(alignment: .leading, spacing: 8) {
                Text(value.cell.value.plainText)
                    .font((isInCard ? Font.body : .title2).monospacedDigit())
                    .textSelection(.enabled)
                InterpretationList(interpretations: value.interpretations)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(CardPadding(isOn: isInCard))
        case .text?:
            ReadOnlyTextView(text: value.text ?? "", monospaced: false, margins: textMargins)
                .modifier(ValueFrame(isInCard: isInCard, minHeight: fitsContent ? 36 : 80))
        case .json?:
            if let json = value.json { TreeView(root: json.root, isTruncated: json.isTruncated, isInCard: isInCard) }
        case .propertyList?:
            if let tree = value.propertyList { TreeView(root: tree.root, isTruncated: tree.isTruncated, isInCard: isInCard) }
        case .image?:
            if let image = value.image {
                VStack(spacing: 6) {
                    // Small images stay at their pixel size rather than blurring up.
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .background(CheckerboardBackground())
                        .frame(maxWidth: CGFloat(image.width), maxHeight: CGFloat(image.height))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if let description = value.imageDescription {
                        Text(description).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .modifier(CardPadding(isOn: isInCard))
            }
        case .hex?:
            HexView(data: value.bytes ?? Data(), margins: textMargins)
                .modifier(ValueFrame(isInCard: isInCard))
        case nil:
            EmptyView()
        }
    }

    /// Lines text up with the rest of a card. The text view pads each line by 5 points of its own.
    private var textMargins: CGSize {
        isInCard ? CGSize(width: ValueCard.inset - 5, height: CardPadding.vertical) : CGSize(width: 4, height: 6)
    }

    @ViewBuilder private var footer: some View {
        let cell = value.cell
        if cell.isTruncated, let length = cell.length {
            HStack {
                Text(truncationMessage(length: length))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Show All", action: showWholeValue)
                    .controlSize(.small)
            }
        } else if mode == .hex, let length = cell.length, length > InspectedValue.hexLimit {
            Text("Showing the first \(InspectedValue.hexLimit.formatted(.byteCount(style: .memory))) of \(length.formatted(.byteCount(style: .file))).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func truncationMessage(length: Int) -> String {
        if value.cell.storageClass == .blob {
            let shown = min(length, InspectedValue.initialLimit).formatted(.byteCount(style: .file))
            return "Showing \(shown) of \(length.formatted(.byteCount(style: .file)))."
        }
        return "Showing \(InspectedValue.initialLimit.formatted()) of \(length.formatted()) characters."
    }
}

/// Chooses how to show a value that can be shown in several ways.
struct ValueModePicker: View {
    var modes: [ValueMode]
    @Binding var chosenMode: ValueMode?

    var body: some View {
        Picker("Show as", selection: $chosenMode[in: modes]) {
            ForEach(modes) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.small)
    }
}

private struct InterpretationList: View {
    var interpretations: [Interpretation]

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(interpretations) { item in
                GridRow(alignment: .firstTextBaseline) {
                    Text(item.label)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        #if os(macOS)
                    .gridColumnAlignment(.trailing)
                        #endif
                    VStack(alignment: .leading, spacing: 1) {
                        if let url = item.url {
                            Link(item.value, destination: url)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .help(item.value)
                        } else {
                            Text(item.value).textSelection(.enabled)
                        }
                        if let detail = item.detail {
                            Text(detail).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout)
                }
            }
        }
    }
}

/// A hex dump. The Mac's lines are 16 bytes long and scroll sideways; elsewhere they're as long as
/// fits without wrapping.
private struct HexView: View {
    var data: Data
    var margins: CGSize

    var body: some View {
        #if os(macOS)
        ReadOnlyTextView(text: HexDump.make(data), monospaced: true, margins: margins)
        #else
        GeometryReader { geometry in
            let characters = Int((geometry.size.width - margins.width * 2 - 10) / ReadOnlyTextView.monospacedDigitWidth)
            let bytesPerLine = [16, 8, 4].first { HexDump.lineLength(bytesPerLine: $0) <= characters } ?? 2
            ReadOnlyTextView(text: HexDump.make(data, bytesPerLine: bytesPerLine), monospaced: true, margins: margins)
        }
        #endif
    }
}

/// An outline of a JSON or property-list document.
private struct TreeView: View {
    var root: TreeNode
    var isTruncated: Bool
    var isInCard: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            List {
                OutlineGroup(root.children ?? [root], children: \.children) { node in
                    TreeRow(node: node)
                }
                #if !os(macOS)
                .listRowInsets(.horizontal, isInCard ? ValueCard.inset : 12)
                .listRowInsets(.vertical, 4)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                #endif
            }
            .listStyle(.plain)
            #if !os(macOS)
            .environment(\.defaultMinListRowHeight, 40)
            .contentMargins(.vertical, 6, for: .scrollContent)
            #endif
            .scrollContentBackground(.hidden)
            .modifier(ValueFrame(isInCard: isInCard))
            if isTruncated {
                Text("Showing the first \(TreeBuilder.nodeLimit.formatted()) items. Switch to Text to see everything.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .modifier(CardPadding(isOn: isInCard))
            }
        }
    }
}

private struct TreeRow: View {
    var node: TreeNode

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: node.symbolName)
                .foregroundStyle(.secondary)
                .imageScale(.small)
                .frame(width: 14)
            if !node.key.isEmpty {
                Text(node.key)
                    .fontWeight(.medium)
                    .lineLimit(1)
            }
            Text(node.kind == .string ? "\u{201C}\(node.value)\u{201D}" : node.value)
                .foregroundStyle(node.children == nil && node.kind != .object && node.kind != .array ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .font(.callout)
        .help(node.value)
        .contextMenu {
            Button("Copy Value") { copy(node.value) }
            if !node.key.isEmpty {
                Button("Copy Key") { copy(node.key) }
            }
        }
    }

    private func copy(_ string: String) {
        Platform.copy(string)
    }
}

private struct CheckerboardBackground: View {
    var body: some View {
        Canvas { context, size in
            let square: CGFloat = 8
            for row in 0..<Int(size.height / square + 1) {
                for column in 0..<Int(size.width / square + 1) where (row + column).isMultiple(of: 2) {
                    let rect = CGRect(x: CGFloat(column) * square, y: CGFloat(row) * square, width: square, height: square)
                    context.fill(Path(rect), with: .color(.secondary.opacity(0.12)))
                }
            }
        }
    }
}

/// The inset well a long value scrolls in, unless it's in a card.
private struct ValueFrame: ViewModifier {
    var isInCard: Bool
    var minHeight: CGFloat = 80

    func body(content: Content) -> some View {
        if isInCard {
            content.frame(minHeight: ValueCard.rowHeight)
        } else {
            content
                .background(.background.secondary, in: .rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                .frame(minHeight: minHeight)
        }
    }
}

#if os(macOS)
/// A selectable, find-enabled, non-editable text view for long values and hex dumps.
struct ReadOnlyTextView: NSViewRepresentable {
    var text: String
    var monospaced: Bool
    var margins: CGSize

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.autohidesScrollers = true
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.textContainerInset = margins
        textView.textColor = .labelColor
        textView.setAccessibilityLabel(String(localized: "Value"))
        if monospaced {
            // Hex dumps keep their lines and scroll sideways instead of wrapping.
            textView.isHorizontallyResizable = true
            textView.textContainer?.widthTracksTextView = false
            textView.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            scrollView.hasHorizontalScroller = true
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        let font = monospaced ? NSFont.monospacedSystemFont(ofSize: 11, weight: .regular) : NSFont.systemFont(ofSize: NSFont.systemFontSize)
        if textView.font != font { textView.font = font }
        if context.coordinator.text != text {
            context.coordinator.text = text
            textView.string = text
            textView.font = font
            textView.textColor = .labelColor
            textView.scroll(.zero)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var text: String?
    }
}
#else
/// A selectable, find-enabled, non-editable text view for long values and hex dumps.
struct ReadOnlyTextView: UIViewRepresentable {
    var text: String
    var monospaced: Bool
    var margins: CGSize

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: true)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isFindInteractionEnabled = true
        textView.backgroundColor = .clear
        textView.textContainerInset = UIEdgeInsets(top: margins.height, left: margins.width, bottom: margins.height, right: margins.width)
        textView.textColor = .label
        textView.adjustsFontForContentSizeCategory = true
        textView.accessibilityLabel = String(localized: "Value")
        return textView
    }

    private static var monospacedFont: UIFont {
        UIFontMetrics(forTextStyle: .caption1).scaledFont(for: .monospacedSystemFont(ofSize: 12, weight: .regular))
    }

    static var monospacedDigitWidth: CGFloat { ("0" as NSString).size(withAttributes: [.font: monospacedFont]).width }

    func updateUIView(_ textView: UITextView, context: Context) {
        let font = monospaced ? Self.monospacedFont : UIFont.preferredFont(forTextStyle: .body)
        if context.coordinator.text != text {
            context.coordinator.text = text
            textView.text = text
            textView.font = font
            textView.textColor = .label
            textView.setContentOffset(.zero, animated: false)
        }
    }

    /// Wrapped text is as tall as it needs to be, up to the space offered. Text that's sure to
    /// fill that space isn't measured, which would lay out all of it.
    func sizeThatFits(_ proposal: ProposedViewSize, uiView textView: UITextView, context: Context) -> CGSize? {
        guard !monospaced, text.utf16.count < 4_000, let width = proposal.width, width > 0, width < .infinity else { return nil }
        let height = textView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: min(height, proposal.height ?? height))
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var text: String?
    }
}
#endif
