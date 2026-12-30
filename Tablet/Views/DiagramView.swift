import SQLiteCore
import SwiftUI

/// Every table of the database and the foreign keys between them. A table is placed to the
/// right of the tables it refers to. Click a table to select it in the sidebar; double-click it
/// to show its rows.
struct DiagramView: View {
    var session: DatabaseSession
    @AppStorage("DiagramShowsKeysOnly") private var keysOnly = false
    @State private var graph: SchemaGraph?
    @State private var model: DiagramModel?
    @State private var error: String?

    var body: some View {
        Group {
            if let model {
                if model.tables.isEmpty {
                    ContentUnavailableView("No Tables", systemImage: "tablecells", description: Text("This database doesn’t have any tables."))
                } else {
                    DiagramCanvas(session: session, model: model, keysOnly: $keysOnly)
                }
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn’t Read the Schema", systemImage: "exclamationmark.triangle")
                        .symbolEffectOnAppear(.wiggle)
                } description: {
                    Text(error)
                }
            } else {
                DelayedProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: session.schema) {
            do {
                let graph = try await session.database.schemaGraph()
                self.graph = graph
                model = DiagramModel(graph: graph, keysOnly: keysOnly)
                error = nil
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
        .onChange(of: keysOnly) {
            if let graph { model = DiagramModel(graph: graph, keysOnly: keysOnly) }
        }
    }
}

/// What the diagram draws, worked out once per schema (and Keys Only setting) rather than on
/// every scroll or hover.
private struct DiagramModel {
    let id = UUID()
    var tables: [SchemaGraph.Table]
    var edges: [SchemaGraph.Edge]
    var cards: [String: Card]
    var layout: DiagramLayout
    /// For VoiceOver: the tables each table refers to and is referred to by.
    var relations: [String: String]

    init(graph: SchemaGraph, keysOnly: Bool) {
        tables = graph.tables
        edges = graph.edges
        var keyColumns: [String: Set<String>] = [:]
        var foreignKeyColumns: [String: Set<String>] = [:]
        var refersTo: [String: Set<String>] = [:]
        var referencedBy: [String: Set<String>] = [:]
        for table in graph.tables {
            keyColumns[table.name] = Set(table.columns.filter { $0.primaryKeyPosition > 0 }.map(\.name))
        }
        for edge in graph.edges {
            keyColumns[edge.from, default: []].formUnion(edge.fromColumns)
            foreignKeyColumns[edge.from, default: []].formUnion(edge.fromColumns)
            keyColumns[edge.to, default: []].formUnion(edge.toColumns)
            if edge.from != edge.to {
                refersTo[edge.from, default: []].insert(edge.to)
                referencedBy[edge.to, default: []].insert(edge.from)
            }
        }
        var cards: [String: Card] = [:]
        var relations: [String: String] = [:]
        for table in graph.tables {
            cards[table.name] = Card(
                table: table, keyColumns: keyColumns[table.name] ?? [], foreignKeyColumns: foreignKeyColumns[table.name] ?? [],
                keysOnly: keysOnly)
            var parts: [String] = []
            if let names = refersTo[table.name] { parts.append("Refers to \(names.sorted().formatted(.list(type: .and)))") }
            if let names = referencedBy[table.name] { parts.append("Referenced by \(names.sorted().formatted(.list(type: .and)))") }
            relations[table.name] = parts.joined(separator: ". ")
        }
        self.cards = cards
        self.relations = relations
        layout = DiagramLayout(graph: graph, size: { cards[$0.name]?.size ?? .zero })
    }
}

/// Sizes of a table's box at 100%.
private enum Metrics {
    static let width: CGFloat = 230
    static let header: CGFloat = 28
    static let row: CGFloat = 19
    static let bottom: CGFloat = 6
    static let margin: CGFloat = 40
    /// More columns than this show the key columns, then the first others, then "N more".
    static let maxRows = 14
    static let zoomRange: ClosedRange<CGFloat> = 0.2...2
}

/// A table's box: the columns it shows and where each one's row is.
private struct Card {
    enum Row: Hashable {
        case column(SchemaGraph.Column, isForeignKey: Bool)
        case more(Int)
    }

    var table: SchemaGraph.Table
    var rows: [Row]

    init(table: SchemaGraph.Table, keyColumns: Set<String>, foreignKeyColumns: Set<String>, keysOnly: Bool) {
        self.table = table
        // One column more than the limit shows in full: its "1 more" row would take as much room.
        let limit = keysOnly ? 0 : table.columns.count <= Metrics.maxRows + 1 ? table.columns.count : Metrics.maxRows
        var others = max(limit - table.columns.count(where: { keyColumns.contains($0.name) }), 0)
        var shown: [Row] = []
        for column in table.columns {
            if keyColumns.contains(column.name) {
                shown.append(.column(column, isForeignKey: foreignKeyColumns.contains(column.name)))
            } else if others > 0 {
                others -= 1
                shown.append(.column(column, isForeignKey: false))
            }
        }
        let hidden = table.columns.count - shown.count
        if hidden > 0 { shown.append(.more(hidden)) }
        rows = shown
    }

    var size: CGSize {
        CGSize(width: Metrics.width, height: Metrics.header + CGFloat(rows.count) * Metrics.row + Metrics.bottom)
    }

    /// The middle of `column`'s row, from the top of the box at 100%; the header's for a column
    /// not shown.
    func anchor(_ column: String) -> CGFloat {
        let index = rows.firstIndex {
            if case .column(let shown, _) = $0 { shown.name == column } else { false }
        }
        guard let index else { return Metrics.header / 2 }
        return Metrics.header + (CGFloat(index) + 0.5) * Metrics.row
    }
}

private struct DiagramCanvas: View {
    var session: DatabaseSession
    var model: DiagramModel
    @Binding var keysOnly: Bool
    @State private var zoom: CGFloat = 1
    @State private var pinch: CGFloat = 1
    @State private var hovered: String?
    /// The content the scroll view shows, including what's under the toolbar and sidebar.
    @State private var visible: CGRect = .zero
    @State private var insets = EdgeInsets()
    @State private var position = ScrollPosition()
    /// A table chosen by clicking its box, which is in view already.
    @State private var clicked: String?
    /// Bumped to pulse a table's box once it's scrolled into view, by table name.
    @State private var pulses: [String: Int] = [:]
    /// The table ``reveal(_:animated:)`` is scrolling to, which pulses once it's in view. Its box
    /// may not exist until then: only boxes near the visible part of the diagram do.
    @State private var revealing: String?

    private var scale: CGFloat { (zoom * pinch).clamped(to: Metrics.zoomRange) }

    /// The part of ``visible`` not covered by the toolbar or sidebar.
    private var unobscured: CGRect {
        CGRect(
            x: visible.minX + insets.leading, y: visible.minY + insets.top,
            width: max(visible.width - insets.leading - insets.trailing, 0),
            height: max(visible.height - insets.top - insets.bottom, 0))
    }

    var body: some View {
        let scale = scale
        let layout = model.layout
        let contentSize = CGSize(
            width: layout.size.width * scale + Metrics.margin * 2, height: layout.size.height * scale + Metrics.margin * 2)
        // Only the boxes near what's on screen exist: hundreds of tables would otherwise take
        // hundreds of megabytes to draw.
        let near = (visible.isEmpty ? CGRect(x: 0, y: 0, width: 3000, height: 3000) : visible).insetBy(dx: -300, dy: -300)
        let shown = model.tables.filter { table in layout.frames[table.name].map { near.intersects(rect($0, scale: scale)) } ?? false }
        ScrollView([.horizontal, .vertical]) {
            ZStack(alignment: .topLeading) {
                edges(scale: scale)
                ForEach(shown) { table in
                    if let card = model.cards[table.name], let frame = layout.frames[table.name] {
                        cardView(card, named: table.name, frame: frame, scale: scale)
                    }
                }
            }
            .frame(width: contentSize.width, height: contentSize.height, alignment: .topLeading)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: CGRect.self, of: { $0.visibleRect }) { _, rect in
            visible = rect
            pulseIfRevealed(scale: scale)
        }
        .onScrollGeometryChange(for: EdgeInsets.self, of: { $0.contentInsets }) { _, value in insets = value }
        .onScrollPhaseChange { _, phase in
            // Scrolling somewhere else cancels a reveal's pulse.
            if phase == .interacting { revealing = nil }
        }
        .gesture(
            MagnifyGesture()
                .onChanged { pinch = $0.magnification }
                .onEnded { value in
                    zoom = (zoom * value.magnification).clamped(to: Metrics.zoomRange)
                    pinch = 1
                }
        )
        .background(Self.canvasColor)
        .overlay(alignment: .bottomTrailing) {
            controls
                .padding(12)
        }
        .task(id: model.id) {
            // Once the scroll view knows its size, bring the selected table into view.
            while unobscured.isEmpty && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) }
            reveal(session.selectedTableName, animated: false)
        }
        .onChange(of: session.selectedTableName) { _, name in
            revealing = nil
            // A box that was clicked stays where it is, so a double-click lands on it twice.
            if let name, name == clicked {
                clicked = nil
                return
            }
            guard let name, let frame = layout.frames[name], !unobscured.contains(rect(frame, scale: scale)) else { return }
            reveal(name, animated: true)
        }
        .onChange(of: scale) { old, new in
            // Keep the point in the middle of the window where it was.
            let area = unobscured
            let middle = CGPoint(x: area.midX - Metrics.margin, y: area.midY - Metrics.margin)
            let ratio = new / old
            position.scrollTo(
                point: CGPoint(
                    x: max(middle.x * ratio + Metrics.margin - area.width / 2, 0),
                    y: max(middle.y * ratio + Metrics.margin - area.height / 2, 0)))
        }
        // A detent at 100%, felt on a Force Touch trackpad or iPhone as a pinch passes it.
        .sensoryFeedback(.alignment, trigger: scale >= 1)
        .accessibilityLabel(model.tables.count == 1 ? String(localized: "Diagram of 1 table") : String(localized: "Diagram of \(model.tables.count) tables"))
    }

    #if os(macOS)
    private static let canvasColor = Color(nsColor: .underPageBackgroundColor)
    #else
    private static let canvasColor = Color(uiColor: .secondarySystemBackground)
    #endif

    private func cardView(_ card: Card, named name: String, frame: CGRect, scale: CGFloat) -> some View {
        CardView(
            card: card, scale: scale, isSelected: name == session.selectedTableName, isHovered: name == hovered,
            pulse: pulses[name, default: 0], coreData: session.coreData?.table(named: name)
        )
        .onHover { hovered = $0 ? name : (hovered == name ? nil : hovered) }
        .onTapGesture(count: 2) { show(name) }
        .simultaneousGesture(TapGesture().onEnded { select(name) })
        .accessibilityAction { select(name) }
        .contextMenu {
            Button("Show Rows") { show(name) }
            Button("Show Structure") {
                select(name)
                session.detailMode = .structure
            }
        }
        .accessibilityAction(named: "Show Rows") { show(name) }
        .accessibilityValue(model.relations[name] ?? "")
        .padding(.leading, Metrics.margin + frame.minX * scale)
        .padding(.top, Metrics.margin + frame.minY * scale)
    }

    private func select(_ name: String) {
        if name != session.selectedTableName { clicked = name }
        session.select(tableNamed: name)
    }

    /// Scrolls so `name`'s box is in the middle of the window.
    private func reveal(_ name: String?, animated: Bool) {
        guard let name, let frame = model.layout.frames[name] else { return }
        let box = rect(frame, scale: scale)
        let area = unobscured
        let point = CGPoint(x: max(box.midX - area.width / 2, 0), y: max(box.midY - area.height / 2, 0))
        if animated {
            revealing = name
            withAnimation { position.scrollTo(point: point) }
            // When there was nowhere to scroll, or the scroll stopped short of showing the box.
            Task {
                // Longer than the scroll takes.
                try? await Task.sleep(for: .milliseconds(800))
                guard revealing == name else { return }
                revealing = nil
                pulses[name, default: 0] += 1
            }
        } else {
            position.scrollTo(point: point)
        }
    }

    /// Pulses the box ``reveal(_:animated:)`` is scrolling to, once it's in view: all of it, or
    /// its middle when it's larger than the window.
    private func pulseIfRevealed(scale: CGFloat) {
        guard let name = revealing, let frame = model.layout.frames[name] else { return }
        let box = rect(frame, scale: scale)
        let area = unobscured
        let fits = box.width <= area.width && box.height <= area.height
        guard fits ? area.contains(box) : area.contains(CGPoint(x: box.midX, y: box.midY)) else { return }
        revealing = nil
        pulses[name, default: 0] += 1
    }

    private func show(_ name: String) {
        session.select(tableNamed: name)
        session.detailMode = .data
    }

    /// The keys, drawn only where the diagram is scrolled to: a canvas the size of a large
    /// diagram would need far more memory than the screen.
    private func edges(scale: CGFloat) -> some View {
        let layout = model.layout
        let cards = model.cards
        let focus = hovered ?? session.selectedTableName
        // The visible rectangle starts above and left of the content when it scrolls under the
        // toolbar and sidebar; the canvas starts at the content's edge.
        let origin = CGPoint(x: max(visible.minX, 0), y: max(visible.minY, 0))
        let size = CGSize(width: max(visible.maxX - origin.x, 1), height: max(visible.maxY - origin.y, 1))
        return Canvas { context, _ in
            context.translateBy(x: -origin.x, y: -origin.y)
            let bounds = CGRect(origin: origin, size: size).insetBy(dx: -40, dy: -40)
            for pass in 0..<2 {
                for edge in model.edges {
                    let highlighted = edge.from == focus || edge.to == focus
                    guard highlighted == (pass == 1),
                        let child = layout.frames[edge.from], let parent = layout.frames[edge.to],
                        let childCard = cards[edge.from], let parentCard = cards[edge.to]
                    else { continue }
                    let childRect = rect(child, scale: scale)
                    let parentRect = rect(parent, scale: scale)
                    guard bounds.intersects(childRect.union(parentRect)) else { continue }
                    let childY = childRect.minY + childCard.anchor(edge.fromColumns[0]) * scale
                    let parentY = parentRect.minY + parentCard.anchor(edge.toColumns[0]) * scale
                    let shape = Self.connector(
                        child: childRect, childY: childY, parent: parentRect, parentY: parentY, scale: scale, isSelf: edge.from == edge.to)
                    context.stroke(
                        shape,
                        with: .color(highlighted ? Color.accentColor : Color.secondary.opacity(0.5)),
                        lineWidth: highlighted ? 1.75 : 1)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .padding(.leading, origin.x)
        .padding(.top, origin.y)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func rect(_ frame: CGRect, scale: CGFloat) -> CGRect {
        CGRect(
            x: Metrics.margin + frame.minX * scale, y: Metrics.margin + frame.minY * scale,
            width: frame.width * scale, height: frame.height * scale)
    }

    /// A curve from the referring row to the referred-to row, with a crow's foot ("many") at the
    /// referring end and a bar ("one") at the other. Boxes side by side are joined between
    /// facing edges; boxes in the same column, or a key to its own table, loop out to the right.
    static func connector(child: CGRect, childY: CGFloat, parent: CGRect, parentY: CGFloat, scale: CGFloat, isSelf: Bool) -> Path {
        let childPoint: CGPoint
        let parentPoint: CGPoint
        let childOut: CGFloat
        let parentOut: CGFloat
        if !isSelf && parent.maxX <= child.minX {
            (childPoint, childOut) = (CGPoint(x: child.minX, y: childY), -1)
            (parentPoint, parentOut) = (CGPoint(x: parent.maxX, y: parentY), 1)
        } else if !isSelf && child.maxX <= parent.minX {
            (childPoint, childOut) = (CGPoint(x: child.maxX, y: childY), 1)
            (parentPoint, parentOut) = (CGPoint(x: parent.minX, y: parentY), -1)
        } else {
            (childPoint, childOut) = (CGPoint(x: child.maxX, y: childY), 1)
            (parentPoint, parentOut) = (CGPoint(x: parent.maxX, y: parentY), 1)
        }
        let foot = 9 * scale
        let spread = 4.5 * scale
        let reach = max(abs(parentPoint.x - childPoint.x) / 2, 36 * scale + abs(parentPoint.y - childPoint.y) * 0.12)
        var path = Path()
        let childStart = CGPoint(x: childPoint.x + childOut * foot, y: childPoint.y)
        let parentStart = CGPoint(x: parentPoint.x + parentOut * foot, y: parentPoint.y)
        path.move(to: childPoint)
        path.addLine(to: childStart)
        path.addCurve(
            to: parentStart,
            control1: CGPoint(x: childStart.x + childOut * reach, y: childStart.y),
            control2: CGPoint(x: parentStart.x + parentOut * reach, y: parentStart.y))
        path.addLine(to: parentPoint)
        // Crow's foot: prongs from the bend to the box.
        path.move(to: childStart)
        path.addLine(to: CGPoint(x: childPoint.x, y: childPoint.y - spread))
        path.move(to: childStart)
        path.addLine(to: CGPoint(x: childPoint.x, y: childPoint.y + spread))
        // One: a bar across the line near the box.
        let bar = CGPoint(x: parentPoint.x + parentOut * foot * 0.55, y: parentPoint.y)
        path.move(to: CGPoint(x: bar.x, y: bar.y - spread))
        path.addLine(to: CGPoint(x: bar.x, y: bar.y + spread))
        return path
    }

    private var controls: some View {
        HStack(spacing: 10) {
            Toggle("Keys Only", isOn: $keysOnly)
                .toggleStyle(.button)
                .help("Show only primary and foreign key columns")
            Divider().frame(height: 16)
            Button("Zoom Out", systemImage: "minus.magnifyingglass") { setZoom(zoom / 1.25) }
                .keyboardShortcut("-", modifiers: .command)
                .help("Zoom out (⌘-)")
            Button {
                setZoom(1)
            } label: {
                Text(Double(scale).formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit()
                    .frame(minWidth: 38)
            }
            .keyboardShortcut("0", modifiers: .command)
            .help("Actual size (⌘0)")
            Button("Zoom In", systemImage: "plus.magnifyingglass") { setZoom(zoom * 1.25) }
                .keyboardShortcut("=", modifiers: .command)
                .help("Zoom in (⌘=)")
            Button("Zoom to Fit", systemImage: "arrow.up.left.and.down.right.magnifyingglass") {
                let area = unobscured
                let width = (area.width - Metrics.margin * 2) / max(model.layout.size.width, 1)
                let height = (area.height - Metrics.margin * 2) / max(model.layout.size.height, 1)
                setZoom(min(width, height, 1))
            }
            .help("Fit the whole diagram in the window")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.borderless)
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .panelGlass(in: .capsule)
    }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.snappy) { zoom = value.clamped(to: Metrics.zoomRange) }
    }
}

/// A table's box, drawn at `scale` with text sized to match so it stays sharp at any zoom.
private struct CardView: View {
    var card: Card
    var scale: CGFloat
    var isSelected: Bool
    /// The pointer is over the box, which lifts a little.
    var isHovered = false
    /// Bumped to pulse the box, as when it's scrolled into view.
    var pulse = 0
    /// What Core Data calls the table and its columns.
    var coreData: CoreDataStore.Table?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String { coreData?.title ?? card.table.name }

    var body: some View {
        let size = card.size
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 5 * scale) {
                Image(systemName: "tablecells")
                    .foregroundStyle(.secondary)
                Text(title)
                    .fontWeight(.semibold)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .font(.system(size: 12 * scale))
            .padding(.horizontal, 8 * scale)
            .frame(width: size.width * scale, height: Metrics.header * scale, alignment: .leading)
            .background(isSelected ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.1))
            ForEach(card.rows, id: \.self) { row in
                rowView(row)
                    .font(.system(size: 11 * scale))
                    .padding(.horizontal, 8 * scale)
                    .frame(width: size.width * scale, height: Metrics.row * scale, alignment: .leading)
            }
        }
        .frame(width: size.width * scale, height: size.height * scale, alignment: .topLeading)
        .background(.background, in: .rect(cornerRadius: 8 * scale))
        .clipShape(.rect(cornerRadius: 8 * scale))
        .overlay {
            RoundedRectangle(cornerRadius: 8 * scale)
                .strokeBorder(isSelected ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: isSelected ? 2 : 1)
        }
        .shadow(color: .black.opacity(isHovered ? 0.16 : 0), radius: 10 * scale, y: 4 * scale)
        .scaleEffect(isHovered && !reduceMotion ? 1.015 : 1)
        // No pulse under Reduce Motion: the trigger never changes.
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : pulse) { content, value in
            content.scaleEffect(value)
        } keyframes: { _ in
            KeyframeTrack {
                SpringKeyframe(1.06, duration: 0.2, spring: .snappy)
                SpringKeyframe(1.0, duration: 0.35, spring: .bouncy)
            }
        }
        .animation(.snappy(duration: 0.18), value: isHovered)
        .animation(.easeInOut(duration: 0.2), value: isSelected)
        .contentShape(.rect(cornerRadius: 8 * scale))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            card.table.columns.count == 1 ? String(localized: "\(title), 1 column") : String(localized: "\(title), \(card.table.columns.count) columns")
        )
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder private func rowView(_ row: Card.Row) -> some View {
        switch row {
        case .column(let column, let isForeignKey):
            HStack(spacing: 4 * scale) {
                Group {
                    if column.primaryKeyPosition > 0 {
                        Image(systemName: "key.fill").foregroundStyle(.orange)
                    } else if isForeignKey {
                        Image(systemName: "arrow.up.forward").foregroundStyle(.tint)
                    } else {
                        Color.clear
                    }
                }
                .font(.system(size: 9 * scale))
                .frame(width: 11 * scale)
                Text(coreData?.columns[column.name]?.name ?? column.name)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6 * scale)
                Text(column.type.isEmpty ? "—" : column.type.lowercased())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        case .more(let count):
            Text(count == 1 ? String(localized: "1 more column") : String(localized: "\(count) more columns"))
                .foregroundStyle(.secondary)
                .padding(.leading, 15 * scale)
        }
    }
}

extension Comparable {
    fileprivate func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
