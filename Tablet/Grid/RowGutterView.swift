#if os(macOS)
import AppKit

/// The row numbers, pinned to the grid's leading edge while it scrolls sideways.
///
/// `NSTableView` has no frozen columns. The table keeps its row-number column as a spacer and
/// for accessibility, and this view floats over it: a floating subview of the scroll view on the
/// horizontal axis, which AppKit moves in step with vertical scrolling. Clicks pass through to
/// the table, which treats them as clicks on the row-number column.
///
/// The view is as tall as the table and draws nothing itself, for two reasons:
/// - AppKit doesn't reliably refresh a view millions of points tall: it drew the selection but
///   the screen kept the old pixels.
/// - The floating-subview container invalidates the strip each scroll exposes, every frame,
///   although nothing changed (four redraws a frame at 20,000 pt/s).
///
/// Instead a few layers of ``rowsPerTile`` rows each sit over the visible rows and one tile
/// either side, recycled as the grid scrolls, and redraw only when their rows, selection,
/// labels or appearance change. They draw what the table draws there: the alternating rows or
/// hairlines, the selection and the numbers. ``GridScrollView`` puts the background behind them.
final class RowGutterView: NSView {
    static let rowsPerTile = 32

    weak var tableView: NSTableView?
    /// The label for a row: its number, or "≈" and a number while the count is an estimate.
    var label: (Int) -> String = { String($0 + 1) }
    private var tiles: [RowGutterTile] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {}

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        setNeedsDisplayAllRows()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? 2
        for tile in tiles where tile.contentsScale != scale {
            tile.contentsScale = scale
            tile.setNeedsDisplay()
        }
    }

    /// Places tiles over the visible rows, after a scroll or a change of size or row count.
    func layoutTiles() {
        guard let tableView, let layer, tableView.rowHeight > 0 else { return }
        let tileHeight = CGFloat(Self.rowsPerTile) * tableView.rowHeight
        let visible = tableView.visibleRect
        let first = max(Int(visible.minY / tileHeight) - 1, 0)
        let last = max(Int(max(visible.maxY - 1, 0) / tileHeight) + 1, first)
        let needed = first...last
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var placed = Set<Int>()
        var spare: [RowGutterTile] = []
        for tile in tiles {
            if let index = tile.index, needed.contains(index), !placed.contains(index) {
                placed.insert(index)
                place(tile, index: index, height: tileHeight, in: layer)
            } else {
                spare.append(tile)
            }
        }
        for index in needed where !placed.contains(index) {
            let tile = spare.popLast() ?? makeTile(in: layer)
            tile.isHidden = false
            place(tile, index: index, height: tileHeight, in: layer)
        }
        for tile in spare {
            tile.index = nil
            tile.isHidden = true
        }
    }

    private func place(_ tile: RowGutterTile, index: Int, height: CGFloat, in layer: CALayer) {
        // Sublayers run top-down only if AppKit flipped the layer's geometry for this view.
        let top = CGFloat(index) * height
        let y = layer.contentsAreFlipped() ? top : bounds.height - top - height
        let frame = CGRect(x: 0, y: y, width: bounds.width, height: height)
        if tile.index != index || tile.frame != frame {
            tile.index = index
            tile.frame = frame
            tile.setNeedsDisplay()
        }
    }

    private func makeTile(in layer: CALayer) -> RowGutterTile {
        let tile = RowGutterTile()
        tile.gutter = self
        tile.contentsScale = window?.backingScaleFactor ?? 2
        tiles.append(tile)
        layer.addSublayer(tile)
        return tile
    }

    /// Redraws `rows`, after their selection, emphasis or label changed.
    func setNeedsDisplay(rows: Range<Int>) {
        guard !rows.isEmpty else { return }
        for tile in tiles {
            guard let index = tile.index else { continue }
            let tileRows = index * Self.rowsPerTile..<(index + 1) * Self.rowsPerTile
            if rows.overlaps(tileRows) { tile.setNeedsDisplay() }
        }
    }

    /// Redraws every tile, after the rows or their selection changed wholesale.
    func setNeedsDisplayAllRows() {
        for tile in tiles where tile.index != nil { tile.setNeedsDisplay() }
    }
}

/// ``RowGutterView/rowsPerTile`` rows of the pinned row numbers.
final class RowGutterTile: CALayer {
    weak var gutter: RowGutterView?
    /// Which block of rows this tile shows, or `nil` while it's spare.
    var index: Int?

    nonisolated override init() {
        super.init()
        needsDisplayOnBoundsChange = false
    }

    nonisolated override init(layer: Any) {
        super.init(layer: layer)
    }

    @available(*, unavailable)
    nonisolated required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    nonisolated override func action(forKey event: String) -> (any CAAction)? { nil }

    /// Core Animation asks for content on the main thread, during the display pass.
    nonisolated override func draw(in context: CGContext) {
        nonisolated(unsafe) let context = context
        nonisolated(unsafe) let tile = self
        MainActor.assumeIsolated {
            tile.drawContent(in: context)
        }
    }

    private func drawContent(in context: CGContext) {
        guard let gutter else { return }
        // Draw top-down, like the table. Core Animation already flips the context of a layer in
        // a flipped view's geometry.
        if !contentsAreFlipped() {
            context.translateBy(x: 0, y: bounds.height)
            context.scaleBy(x: 1, y: -1)
        }
        gutter.effectiveAppearance.performAsCurrentDrawingAppearance {
            drawRows(in: context)
        }
    }

    private func drawRows(in context: CGContext) {
        guard let index, let gutter, let tableView = gutter.tableView else { return }
        let height = tableView.rowHeight
        guard height > 0 else { return }
        let rowCount = tableView.numberOfRows
        let tableHasFocus = tableView.window?.isKeyWindow == true && tableView.window?.firstResponder === tableView
        // Resolve the colors once, in the current appearance and the bitmap's color space:
        // filling with a system color converts it on every fill otherwise.
        func resolved(_ color: NSColor) -> CGColor { (color.usingColorSpace(.sRGB) ?? color).cgColor }
        let background = resolved(tableView.backgroundColor)
        let stripes =
            tableView.usesAlternatingRowBackgroundColors ? NSColor.alternatingContentBackgroundColors.map(resolved) : []
        let grid = resolved(tableView.gridColor)
        let rowLines = tableView.gridStyleMask.contains(.solidHorizontalGridLineMask)
        let selection = resolved(.selectedContentBackgroundColor)
        let unemphasizedSelection = resolved(.unemphasizedSelectedContentBackgroundColor)
        let number = resolved(.tertiaryLabelColor)
        let selectedNumber = resolved(NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.7))
        let glyphs = RowNumberGlyphs.shared
        let baseline = floor((height - (glyphs.ascent + glyphs.descent)) / 2 + glyphs.descent)
        let firstRow = index * RowGutterView.rowsPerTile
        let rows = firstRow..<firstRow + RowGutterView.rowsPerTile
        func rect(_ row: Int) -> CGRect {
            CGRect(x: 0, y: CGFloat(row - firstRow) * height, width: bounds.width, height: height)
        }
        // The alternating colors are translucent over the table's background.
        for (phase, stripe) in stripes.enumerated() where stripe != background {
            context.setFillColor(stripe)
            for row in rows where row % stripes.count == phase { context.fill(rect(row)) }
        }
        if rowLines {
            // The table's hairline under each row, which a selected row covers.
            context.setFillColor(grid)
            for row in rows.clamped(to: 0..<rowCount) {
                context.fill(CGRect(x: 0, y: rect(row).maxY - 1, width: bounds.width, height: 1))
            }
        }
        for row in rows.clamped(to: 0..<rowCount) {
            let selected = tableView.isRowSelected(row)
            let emphasized = selected && (tableView.rowView(atRow: row, makeIfNecessary: false)?.isEmphasized ?? tableHasFocus)
            if selected {
                context.setFillColor(emphasized ? selection : unemphasizedSelection)
                context.fill(rect(row))
            }
            context.setFillColor(selected && emphasized ? selectedNumber : number)
            glyphs.draw(gutter.label(row), trailingAt: bounds.width - 6, baseline: rect(row).maxY - baseline, in: context)
        }
        // The table's vertical grid line at the column's trailing edge.
        context.setFillColor(grid)
        context.fill(CGRect(x: bounds.width - 1, y: 0, width: 1, height: bounds.height))
    }
}

/// Draws row numbers straight from the font's glyphs. The row-number font has tabular digits,
/// so laying out a number needs no typesetting; creating a `CTLine` per label took about
/// 15 µs a row, most of a tile's render time. Immutable once made; `@unchecked` only because
/// `CTFont` isn't marked `Sendable`.
nonisolated final class RowNumberGlyphs: @unchecked Sendable {
    static let shared = RowNumberGlyphs(font: GridFonts.rowNumber)

    let font: CTFont
    let ascent: CGFloat
    let descent: CGFloat
    private let table: [Character: (glyph: CGGlyph, advance: CGFloat)]

    init(font: NSFont) {
        self.font = font as CTFont
        ascent = CTFontGetAscent(self.font)
        descent = CTFontGetDescent(self.font)
        var table: [Character: (glyph: CGGlyph, advance: CGFloat)] = [:]
        for character in "0123456789≈-" {
            var units = Array(String(character).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: units.count)
            guard units.count == 1, CTFontGetGlyphsForCharacters(self.font, &units, &glyphs, 1) else { continue }
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(self.font, .horizontal, &glyphs, &advance, 1)
            table[character] = (glyphs[0], advance.width)
        }
        self.table = table
    }

    /// Draws `label` ending at `trailing`, on `baseline` measured from the top of a flipped
    /// context, in the context's fill color.
    func draw(_ label: String, trailingAt trailing: CGFloat, baseline: CGFloat, in context: CGContext) {
        var glyphs: [CGGlyph] = []
        var advances: [CGFloat] = []
        for character in label {
            guard let entry = table[character] else {
                return drawTypeset(label, trailingAt: trailing, baseline: baseline, in: context)
            }
            glyphs.append(entry.glyph)
            advances.append(entry.advance)
        }
        var x = trailing - advances.reduce(0, +)
        var positions: [CGPoint] = []
        positions.reserveCapacity(glyphs.count)
        for advance in advances {
            positions.append(CGPoint(x: x, y: 0))
            x += advance
        }
        context.saveGState()
        // Glyphs draw upwards; the context is flipped.
        context.translateBy(x: 0, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        CTFontDrawGlyphs(font, glyphs, positions, glyphs.count, context)
        context.restoreGState()
    }

    private func drawTypeset(_ label: String, trailingAt trailing: CGFloat, baseline: CGFloat, in context: CGContext) {
        let line = TextLine(label, font: font as NSFont)
        context.saveGState()
        context.translateBy(x: 0, y: baseline)
        context.scaleBy(x: 1, y: -1)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: trailing - line.width, y: 0)
        CTLineDraw(line.line, context)
        context.restoreGState()
    }
}

/// The header's background: the rows' background, which macOS tints with the desktop picture in dark
/// mode, under a wash that sets the header apart. It hides the rows that scroll under the header.
final class GridHeaderBackground: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [NSVisualEffectView.contentBackground(), GridHeaderWash()] {
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            addSubview(view)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class GridHeaderWash: NSView {
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = isDark ? CGColor(gray: 1, alpha: 0.09) : CGColor(gray: 0, alpha: 0.035)
    }
}

/// The header's pinned corner: clicking it restores the table's natural order, like clicking the
/// row-number column's header. Once the grid scrolls sideways it also covers the column titles
/// that pass under it, so the pinned row numbers have a blank header like the column they cover.
final class RowGutterHeaderView: NSView {
    weak var tableView: NSTableView?
    private let cover = GridHeaderBackground()

    /// Whether column titles are under the corner.
    var coversTitles: Bool {
        get { !cover.isHidden }
        set { if cover.isHidden == newValue { cover.isHidden = !newValue } }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        toolTip = String(localized: "Row number. Click to clear the sort.")
        let line = NSBox(frame: NSRect(x: 0, y: 0, width: bounds.width, height: 1))
        line.boxType = .custom
        line.borderWidth = 0
        line.fillColor = .separatorColor
        line.autoresizingMask = [.width, .maxYMargin]
        cover.frame = bounds
        cover.autoresizingMask = [.width, .height]
        cover.isHidden = true
        cover.addSubview(line)
        addSubview(cover)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    override func mouseDown(with event: NSEvent) {
        guard let tableView, !tableView.sortDescriptors.isEmpty else { return }
        tableView.sortDescriptors = []
    }
}

extension NSVisualEffectView {
    /// The background a scroll view gives its content, desktop tint included. Painting
    /// `controlBackgroundColor` instead leaves the tint out, which looks brown beside it.
    static func contentBackground() -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .contentBackground
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
}

/// The grid's scroll view: pins ``RowGutterHeaderView`` over the leading end of the table's
/// header, which scrolls sideways with the rows, and puts a background behind the row numbers,
/// over the cells that scroll under them.
///
/// The header has to be a plain `NSTableHeaderView`. When a subclass overrides `draw(_:)`, AppKit
/// paints the header a flat gray instead of blending it with the background.
final class GridScrollView: NSScrollView {
    let gutterHeader = RowGutterHeaderView()
    private let gutterBackground = NSVisualEffectView.contentBackground()
    private let headerBackground = GridHeaderBackground()
    /// Called after the scroll view lays out its parts, which can move the floating subviews.
    var didTile: (() -> Void)?

    override func tile() {
        super.tile()
        layoutGutterHeader()
        didTile?()
    }

    func layoutGutterHeader() {
        guard let tableView = documentView as? NSTableView, let headerView = tableView.headerView,
            let headerClip = headerView.superview, headerClip.superview === self, tableView.numberOfColumns > 0
        else {
            gutterHeader.isHidden = true
            gutterBackground.isHidden = true
            return
        }
        if headerBackground.superview !== headerClip {
            headerClip.addSubview(headerBackground, positioned: .below, relativeTo: headerView)
        }
        if headerBackground.frame != headerView.frame { headerBackground.frame = headerView.frame }
        if let clipIndex = subviews.firstIndex(of: headerClip),
            (subviews.firstIndex(of: gutterHeader) ?? -1) < clipIndex
        {
            addSubview(gutterHeader, positioned: .above, relativeTo: headerClip)
        }
        gutterHeader.tableView = tableView
        gutterHeader.isHidden = false
        // The column's rect, not its width: the full-width style pads the first column.
        let width = tableView.rect(ofColumn: 0).maxX
        let frame = NSRect(x: headerClip.frame.minX, y: headerClip.frame.minY, width: width, height: headerClip.frame.height)
        if gutterHeader.frame != frame { gutterHeader.frame = frame }
        gutterHeader.coversTitles = tableView.visibleRect.minX > 0

        // Just above the rows, so below the floating row numbers and the header.
        if let rowsIndex = subviews.firstIndex(of: contentView), subviews.firstIndex(of: gutterBackground) != rowsIndex + 1 {
            addSubview(gutterBackground, positioned: .above, relativeTo: contentView)
        }
        gutterBackground.isHidden = false
        let background = NSRect(x: contentView.frame.minX, y: contentView.frame.minY, width: width, height: contentView.frame.height)
        if gutterBackground.frame != background { gutterBackground.frame = background }
    }
}
#endif
