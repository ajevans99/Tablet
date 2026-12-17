import AppKit
import CoreText

/// One grid cell. Draws a line typeset off the main thread; no subviews and no layers of its
/// own (``GridRowView`` flattens a row's cells into one layer), so reuse while scrolling costs
/// little more than assigning a value.
final class ValueCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("ValueCell")
    static let rowHeight: CGFloat = 22
    private static let inset: CGFloat = 6

    private enum Glyphs {
        // Palette order follows the symbol's layers: the checkmark, then the disc.
        static let trueImage = symbol("checkmark.circle.fill", [.white, .controlAccentColor])
        static let falseImage = symbol("circle", [.tertiaryLabelColor])
        static let trueSelected = symbol("checkmark.circle.fill", [.controlAccentColor, .white])
        static let falseSelected = symbol("circle", [.alternateSelectedControlTextColor])
        static let blob = symbol("shippingbox.fill", [.secondaryLabelColor])
        static let blobSelected = symbol("shippingbox.fill", [.alternateSelectedControlTextColor])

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

    func configure(_ state: GridModel.CellState, trailing: Bool) {
        self.state = state
        alignsTrailing = trailing
        truncationCache = nil
        switch state {
        case .loaded(let content): setAccessibilityValue(content.accessibilityLabel)
        case .loading: setAccessibilityValue("Loading")
        case .missing: setAccessibilityValue("")
        }
        needsDisplay = true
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
        let bounds = self.bounds
        let inset = Self.inset
        if isFocusedCell {
            let ring = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 4, yRadius: 4)
            ring.lineWidth = 2
            (selected ? NSColor.alternateSelectedControlTextColor.withAlphaComponent(0.85) : NSColor.controlAccentColor).setStroke()
            ring.stroke()
        }

        switch state {
        case .missing:
            return
        case .loading:
            let width = min(bounds.width - inset * 2, max(24, bounds.width * 0.55))
            let x = alignsTrailing ? bounds.maxX - inset - width : inset
            let bar = CGRect(x: x, y: floor((bounds.height - 8) / 2), width: max(0, width), height: 8)
            NSColor.quaternaryLabelColor.withAlphaComponent(0.35).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 4, yRadius: 4).fill()
        case .loaded(let content):
            let primary: NSColor = selected ? .alternateSelectedControlTextColor : .labelColor
            let secondary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.75) : .secondaryLabelColor
            let tertiary: NSColor = selected ? .alternateSelectedControlTextColor.withAlphaComponent(0.6) : .tertiaryLabelColor
            let chipFill: NSColor = selected ? .white.withAlphaComponent(0.18) : .quaternarySystemFill

            switch content.kind {
            case .text, .number:
                guard let line = content.line else { return }
                let trailing = alignsTrailing || content.kind == .number
                drawLine(line, in: context, color: primary, trailing: trailing, available: bounds.width - inset * 2)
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
    }

    private func drawLine(_ text: TextLine, in context: CGContext, color: NSColor, trailing: Bool, available: CGFloat) {
        let width = min(text.width, available)
        let x = trailing ? bounds.width - Self.inset - width : Self.inset
        drawLine(text, in: context, color: color, x: x, available: available)
    }

    private func drawLine(_ text: TextLine, in context: CGContext, color: NSColor, x: CGFloat, available: CGFloat = .greatestFiniteMagnitude) {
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
    }
}

/// The leading row-number column.
final class RowNumberCellView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("RowNumberCell")
    private var line: TextLine?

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
        let text = approximate ? "≈\(row + 1)" : String(row + 1)
        line = TextLine(text, font: GridFonts.rowNumber)
        setAccessibilityValue("Row \(row + 1)")
        needsDisplay = true
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if backgroundStyle != oldValue { needsDisplay = true } }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let line, let context = NSGraphicsContext.current?.cgContext else { return }
        let color: NSColor =
            backgroundStyle == .emphasized
            ? .alternateSelectedControlTextColor.withAlphaComponent(0.7)
            : .tertiaryLabelColor
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line.line, &ascent, &descent, nil)
        context.saveGState()
        context.setFillColor(color.cgColor)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: bounds.width - 6 - line.width, y: floor((bounds.height - (ascent + descent)) / 2 + descent))
        CTLineDraw(line.line, context)
        context.restoreGState()
    }
}

/// Draws all of a row's cells into the row's single layer.
final class GridRowView: NSTableRowView {
    static let identifier = NSUserInterfaceItemIdentifier("GridRow")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.identifier
        canDrawSubviewsIntoLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}
