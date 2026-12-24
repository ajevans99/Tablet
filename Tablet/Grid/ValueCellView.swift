#if os(macOS)
import AppKit
import CoreText
import QuartzCore

/// One grid cell. Draws a line typeset off the main thread; no subviews and no layers of its
/// own (``GridRowView`` flattens a row's cells into one layer), so reuse while scrolling costs
/// little more than assigning a value.
final class ValueCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ValueCell")
    private static let inset: CGFloat = 6

    private enum Glyphs {
        // Palette order follows the symbol's layers: the checkmark, then the disc.
        static let trueImage = symbol("checkmark.circle.fill", [.white, .controlAccentColor])
        static let falseImage = symbol("circle", [.tertiaryLabelColor])
        static let trueSelected = symbol("checkmark.circle.fill", [.controlAccentColor, .white])
        static let falseSelected = symbol("circle", [.alternateSelectedControlTextColor])
        static let blob = symbol("shippingbox.fill", [.secondaryLabelColor])
        static let blobSelected = symbol("shippingbox.fill", [.alternateSelectedControlTextColor])
        static let link = symbol("arrow.right.circle.fill", [.white, .controlAccentColor])
        static let linkSelected = symbol("arrow.right.circle.fill", [.controlAccentColor, .white])

        static func symbol(_ name: String, _ colors: [NSColor]) -> NSImage? {
            let configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .regular)
                .applying(.init(paletteColors: colors))
            return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        }
    }

    private static let nullLine = TextLine("NULL", font: GridFonts.chip)
    private static let emptyLine = TextLine("\u{201C}\u{201D}", font: GridFonts.text)

    private var state: GridModel.CellState = .missing
    private var alignsTrailing = false
    /// The cell the inspector shows, outlined within the selected row.
    var isFocusedCell = false {
        didSet {
            if isFocusedCell != oldValue {
                needsDisplay = true
                setAccessibilitySelected(isFocusedCell)
            }
        }
    }
    private var truncationCache: (width: CGFloat, line: CTLine)?

    /// How the cell shows that its value refers to a row elsewhere: not at all, with an arrow to
    /// click while the pointer is over it, or underlined like a link while ⌘ is held too.
    enum LinkHighlight {
        case none, arrow, link
    }

    var linkHighlight = LinkHighlight.none {
        didSet { if linkHighlight != oldValue { needsDisplay = true } }
    }
    /// The table the cell's foreign key refers to; `nil` when the column isn't a key, the value
    /// is NULL, or it isn't loaded.
    private(set) var linkTarget: String?
    /// Follows the cell's foreign key, for VoiceOver's action. Returns whether it could.
    var followLink: (() -> Bool)?
    private static let arrowSize: CGFloat = 13

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { false }
    override var isOpaque: Bool { false }

    /// `linkTarget` is the table the column's foreign key refers to, if it's part of one.
    func configure(_ state: GridModel.CellState, trailing: Bool, linkTarget: String? = nil) {
        self.state = state
        alignsTrailing = trailing
        truncationCache = nil
        self.linkTarget = nil
        switch state {
        case .loaded(let content):
            setAccessibilityValue(content.accessibilityLabel)
            if content.kind != .null { self.linkTarget = linkTarget }
        case .stale(let content, _): setAccessibilityValue(content.accessibilityLabel)
        case .loading: setAccessibilityValue("Loading")
        case .missing: setAccessibilityValue("")
        }
        needsDisplay = true
    }

    /// Where the arrow shows while the pointer is over a foreign-key value: at the end the
    /// value doesn't align to, so the value rarely has to move or shorten.
    var linkArrowRect: NSRect? {
        guard linkHighlight == .arrow, case .loaded(let content) = state else { return nil }
        let size = Self.arrowSize
        let x = alignsTrailing || content.kind == .number ? Self.inset : bounds.width - Self.inset - size
        return NSRect(x: x, y: floor((bounds.height - size) / 2), width: size, height: size)
    }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let linkTarget, let followLink else { return super.accessibilityCustomActions() }
        return [NSAccessibilityCustomAction(name: String(localized: "Open Referenced Row in \(linkTarget)"), handler: followLink)]
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    override func setFrameSize(_ newSize: NSSize) {
        if newSize.width != frame.width { truncationCache = nil }
        super.setFrameSize(newSize)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let selected = backgroundStyle == .emphasized
        if isFocusedCell {
            if selected {
                // A tint, not an outline: a white ring around a checkmark read as a control.
                let tint = NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 4, yRadius: 4)
                let increasedContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                NSColor.white.withAlphaComponent(increasedContrast ? 0.3 : 0.2).setFill()
                tint.fill()
                if increasedContrast {
                    tint.lineWidth = 1
                    NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.7).setStroke()
                    tint.stroke()
                }
            } else {
                let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
                ring.lineWidth = 2
                NSColor.controlAccentColor.setStroke()
                ring.stroke()
            }
        }

        switch state {
        case .missing, .loading:
            // A loading cell stays blank: it usually lasts one frame, and a flash of skeleton bars
            // (worst beside centered glyphs such as booleans) reads worse than a blank cell. The
            // status bar shows progress for longer loads such as a sort.
            return
        case .stale(let content, let dimmed):
            // Cells share their row's layer, so the alpha must not outlive this cell.
            context.saveGState()
            if dimmed { context.setAlpha(Self.staleAlpha) }
            draw(content, in: context, selected: selected)
            context.restoreGState()
        case .loaded(let content):
            draw(content, in: context, selected: selected)
        }
    }

    /// Rows kept from the previous sort or filter while the new one loads.
    private static let staleAlpha: CGFloat = 0.4

    private func draw(_ content: CellContent, in context: CGContext, selected: Bool) {
        let bounds = self.bounds
        let inset = Self.inset
        let primary: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
        let secondary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.75) : .secondaryLabelColor
        let tertiary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.6) : .tertiaryLabelColor
        let chipFill: NSColor = selected ? .white.withAlphaComponent(0.18) : .quaternarySystemFill
        let arrow = linkArrowRect
        if let arrow { (selected ? Glyphs.linkSelected : Glyphs.link)?.draw(in: arrow) }
        let arrowSpace = arrow.map { $0.width + 4 } ?? 0

        switch content.kind {
        case .text, .number:
            guard let line = content.line else { return }
            let trailing = alignsTrailing || content.kind == .number
            let isLink = linkHighlight == .link
            let color = isLink && !selected ? NSColor.linkColor : primary
            let drawn = drawLine(line, in: context, color: color, trailing: trailing, available: bounds.width - inset * 2 - arrowSpace)
            if isLink {
                color.setFill()
                NSRect(x: drawn.x, y: drawn.baseline - 2, width: drawn.width, height: 1).fill()
            }
        case .null:
            let width: CGFloat = 38
            let chip = CGRect(
                x: alignsTrailing ? bounds.maxX - inset - width : inset,
                y: floor((bounds.height - 16) / 2), width: width, height: 16
            )
            chipFill.setFill()
            NSBezierPath(roundedRect: chip, xRadius: 4, yRadius: 4).fill()
            drawLine(Self.nullLine, in: context, color: tertiary, x: chip.midX - Self.nullLine.width / 2)
        case .emptyText:
            drawLine(Self.emptyLine, in: context, color: tertiary, trailing: alignsTrailing, available: bounds.width - inset * 2)
        case .boolean(let value):
            let image =
                switch (value, selected) {
                case (true, false): Glyphs.trueImage
                case (false, false): Glyphs.falseImage
                case (true, true): Glyphs.trueSelected
                case (false, true): Glyphs.falseSelected
                }
            let size: CGFloat = 14
            image?.draw(in: CGRect(x: floor((bounds.width - size) / 2), y: floor((bounds.height - size) / 2), width: size, height: size))
        case .blob:
            guard let line = content.line else { return }
            let glyph: CGFloat = 12
            let width = min(bounds.width - inset * 2, line.width + glyph + 14)
            guard width > glyph + 10 else { return }
            let chip = CGRect(x: inset, y: floor((bounds.height - 16) / 2), width: width, height: 16)
            chipFill.setFill()
            NSBezierPath(roundedRect: chip, xRadius: 8, yRadius: 8).fill()
            (selected ? Glyphs.blobSelected : Glyphs.blob)?
                .draw(in: CGRect(x: inset + 5, y: floor((bounds.height - glyph) / 2), width: glyph, height: glyph))
            let textX = inset + 5 + glyph + 3
            drawLine(line, in: context, color: secondary, x: textX, available: chip.maxX - 5 - textX)
        }
    }

    /// Draws `text` at the leading or trailing inset; returns where it went.
    @discardableResult
    private func drawLine(
        _ text: TextLine, in context: CGContext, color: NSColor, trailing: Bool, available: CGFloat
    ) -> (x: CGFloat, width: CGFloat, baseline: CGFloat) {
        let width = min(text.width, available)
        let x = trailing ? bounds.width - Self.inset - width : Self.inset
        let baseline = drawLine(text, in: context, color: color, x: x, available: available)
        return (x, width, baseline)
    }

    /// Draws `text` starting at `x`, cut to `available`; returns its baseline.
    @discardableResult
    private func drawLine(
        _ text: TextLine, in context: CGContext, color: NSColor, x: CGFloat, available: CGFloat = .greatestFiniteMagnitude
    ) -> CGFloat {
        let line: CTLine
        if text.width <= available {
            line = text.line
        } else if let cache = truncationCache, cache.width == available {
            line = cache.line
        } else {
            line = text.truncated(toFit: available)
            truncationCache = (available, line)
        }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let baseline = floor((bounds.height - (ascent + descent)) / 2 + descent)
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
        return baseline
    }
}

/// The leading row-number column. ``RowGutterView`` draws the numbers, pinned over this column,
/// so the cell only carries the row's accessibility value.
final class RowNumberCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RowNumberCell")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(row: Int, approximate: Bool) {
        setAccessibilityValue(approximate ? "About row \(row + 1)" : "Row \(row + 1)")
    }

    /// Draws nothing, but must exist: ``GridRowView`` flattens its cells into one layer only while
    /// every cell draws, and without this override AppKit gives every cell in the row its own
    /// layer, which made each long jump about 5 ms slower.
    override func draw(_ dirtyRect: NSRect) {}
}

/// Draws all of a row's cells into the row's single layer.
final class GridRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("GridRow")
    /// Lights the row for a moment; see ``flash()``. A layer rather than a view, so the row's
    /// cells still draw into the row's one layer.
    private var flashLayer: CALayer?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        canDrawSubviewsIntoLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        flashLayer?.removeAllAnimations()
    }

    /// Lights the row and lets it fade, to show where a jump landed, such as the row a foreign
    /// key refers to.
    func flash() {
        guard let layer else { return }
        let flash = flashLayer ?? CALayer()
        flashLayer = flash
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // AppKit can replace the row's layer.
        if flash.superlayer !== layer {
            flash.opacity = 0
            layer.addSublayer(flash)
        }
        flash.frame = layer.bounds
        // Over the selection's accent color, a glint of white; elsewhere, the accent color.
        let color = isSelected ? NSColor.white.withAlphaComponent(0.4) : NSColor.controlAccentColor.withAlphaComponent(0.3)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            flash.backgroundColor = color.cgColor
        }
        CATransaction.commit()
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [0, 1, 1, 0]
        animation.keyTimes = [0, 0.12, 0.35, 1]
        animation.duration = 0.9
        animation.timingFunctions = [
            CAMediaTimingFunction(name: .easeOut), CAMediaTimingFunction(name: .linear), CAMediaTimingFunction(name: .easeIn),
        ]
        flash.add(animation, forKey: "flash")
    }

    override var isSelected: Bool {
        didSet { if isSelected != oldValue { redrawGutter() } }
    }

    override var isEmphasized: Bool {
        didSet { if isEmphasized != oldValue { redrawGutter() } }
    }

    /// The pinned row number draws this row's selection too.
    private func redrawGutter() {
        guard let tableView = superview as? GridTableView, let gutter = tableView.gutter else { return }
        let row = tableView.row(for: self)
        if row >= 0 { gutter.setNeedsDisplay(rows: row..<row + 1) }
    }
}
#endif
