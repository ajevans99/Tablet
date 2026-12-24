#if !os(macOS)
import CoreText
import UIKit

/// Colors shared by the grid's cells, headers and row numbers.
enum GridColors {
    #if os(visionOS)
    static let background = UIColor.clear
    static let bar = UIColor.systemFill
    #else
    /// Resolved here because a glass sheet replaces the system color itself with a lighter fill,
    /// which made rows brighter than their header in dark mode.
    static let background = UIColor { UIColor.systemBackground.resolvedColor(with: $0) }
    static let bar = UIColor.secondarySystemBackground
    #endif
    static let stripe = UIColor.secondarySystemBackground.withAlphaComponent(0.6)
    static let separator = UIColor.separator

    static func selection(_ tint: UIColor) -> UIColor {
        #if os(visionOS)
        // A tint this faint doesn't show on glass.
        .white.withAlphaComponent(0.28)
        #else
        tint.withAlphaComponent(0.18)
        #endif
    }
}

/// Sizes the Mac grid uses, scaled with the text.
enum GridMetrics {
    static let inset = (8 * GridFonts.scale).rounded()
    static let glyph = (14 * GridFonts.scale).rounded()
    static let chipHeight = (16 * GridFonts.scale).rounded()
    static let arrow = (15 * GridFonts.scale).rounded()
    #if os(visionOS)
    static let headerHeight: CGFloat = 44
    #else
    static let headerHeight: CGFloat = 36
    #endif
}

/// One grid cell. Draws a line typeset off the main thread, with no subviews, so reuse while
/// scrolling costs little more than assigning a value.
final class GridCell: UICollectionViewCell {
    static let reuseIdentifier = "GridCell"

    /// How the cell draws around its value.
    struct Style: Equatable {
        var isRowSelected = false
        /// The cell the inspector shows, outlined.
        var isFocused = false
        var isStriped = false
        var drawsRowLine = true
        /// Shows the arrow that opens the row a foreign key refers to.
        var showsLinkArrow = false
    }

    private enum Glyphs {
        // Palette order follows the symbol's layers: the checkmark, then the disc.
        static let trueImage = symbol("checkmark.circle.fill", [.white, .tintColor])
        static let falseImage = symbol("circle", [.tertiaryLabel])
        static let blob = symbol("shippingbox.fill", [.secondaryLabel])
        static let link = symbol("arrow.right.circle.fill", [.white, .tintColor])

        static func symbol(_ name: String, _ colors: [UIColor]) -> UIImage? {
            let configuration = UIImage.SymbolConfiguration(pointSize: GridMetrics.glyph - 2, weight: .regular)
                .applying(UIImage.SymbolConfiguration(paletteColors: colors))
            return UIImage(systemName: name, withConfiguration: configuration)
        }
    }

    private static let nullLine = TextLine("NULL", font: GridFonts.chip)
    private static let emptyLine = TextLine("\u{201C}\u{201D}", font: GridFonts.text)
    /// Rows kept from the previous sort or filter while the new one loads.
    private static let staleAlpha: CGFloat = 0.4

    private var state: GridModel.CellState = .missing
    private var alignsTrailing = false
    private var truncationCache: (width: CGFloat, line: CTLine)?
    /// The table the cell's foreign key refers to; `nil` when the column isn't a key, the value
    /// is NULL, or it isn't loaded.
    private(set) var linkTarget: String?
    var style = Style() {
        didSet {
            guard style != oldValue else { return }
            setNeedsDisplay()
            accessibilityTraits = style.isRowSelected ? [.staticText, .selected] : .staticText
        }
    }
    /// Selects the cell for VoiceOver's activate gesture.
    var activate: (() -> Void)?
    var followLink: (() -> Void)?
    var showInInspector: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .staticText
        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) { (cell: GridCell, _) in
            cell.setNeedsDisplay()
        }
        #if os(visionOS)
        hoverStyle = UIHoverStyle(shape: .rect)
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var bounds: CGRect {
        didSet { if bounds.width != oldValue.width { truncationCache = nil } }
    }

    /// `title` names the cell for VoiceOver: its column and row.
    func configure(_ state: GridModel.CellState, trailing: Bool, linkTarget: String?, title: String) {
        self.state = state
        alignsTrailing = trailing
        truncationCache = nil
        self.linkTarget = nil
        accessibilityLabel = title
        switch state {
        case .loaded(let content):
            accessibilityValue = content.accessibilityLabel
            if content.kind != .null { self.linkTarget = linkTarget }
        case .stale(let content, _): accessibilityValue = content.accessibilityLabel
        case .loading: accessibilityValue = String(localized: "Loading")
        case .missing: accessibilityValue = ""
        }
        setNeedsDisplay()
    }

    /// Where the arrow that follows the cell's foreign key is drawn, if it is.
    var linkArrowRect: CGRect? {
        guard style.showsLinkArrow, linkTarget != nil, case .loaded(let content) = state else { return nil }
        let size = GridMetrics.arrow
        let x = alignsTrailing || content.kind == .number ? GridMetrics.inset : bounds.width - GridMetrics.inset - size
        return CGRect(x: x, y: floor((bounds.height - size) / 2), width: size, height: size)
    }

    // MARK: Accessibility

    override func accessibilityActivate() -> Bool {
        activate?()
        return activate != nil
    }

    override var accessibilityCustomActions: [UIAccessibilityCustomAction]? {
        get {
            var actions: [UIAccessibilityCustomAction] = []
            if let linkTarget, let followLink {
                actions.append(
                    UIAccessibilityCustomAction(name: String(localized: "Open Referenced Row in \(linkTarget)")) { _ in
                        followLink()
                        return true
                    })
            }
            if let showInInspector {
                actions.append(
                    UIAccessibilityCustomAction(name: String(localized: "Show in Inspector")) { _ in
                        showInInspector()
                        return true
                    })
            }
            return actions
        }
        set {}
    }

    // MARK: Drawing

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let bounds = self.bounds
        if style.isRowSelected {
            GridColors.selection(tintColor).setFill()
            context.fill(bounds)
        } else if style.isStriped {
            GridColors.stripe.setFill()
            context.fill(bounds)
        }
        let hairline = 1 / max(traitCollection.displayScale, 1)
        GridColors.separator.setFill()
        context.fill(CGRect(x: bounds.maxX - hairline, y: 0, width: hairline, height: bounds.height))
        if style.drawsRowLine {
            context.fill(CGRect(x: 0, y: bounds.maxY - hairline, width: bounds.width, height: hairline))
        }
        if style.isFocused {
            let ring = UIBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), cornerRadius: 5)
            ring.lineWidth = 2
            tintColor.setStroke()
            ring.stroke()
        }

        switch state {
        case .missing, .loading:
            // Blank, as on the Mac: a loading cell usually lasts one frame.
            return
        case .stale(let content, let dimmed):
            context.saveGState()
            if dimmed { context.setAlpha(Self.staleAlpha) }
            draw(content, in: context)
            context.restoreGState()
        case .loaded(let content):
            draw(content, in: context)
        }
    }

    private func draw(_ content: CellContent, in context: CGContext) {
        let bounds = self.bounds
        let inset = GridMetrics.inset
        let arrow = linkArrowRect
        if let arrow { Glyphs.link?.draw(in: arrow) }
        let arrowSpace = arrow.map { $0.width + 4 } ?? 0
        let chipHeight = GridMetrics.chipHeight

        switch content.kind {
        case .text, .number:
            guard let line = content.line else { return }
            let trailing = alignsTrailing || content.kind == .number
            let available = bounds.width - inset * 2 - arrowSpace
            let width = min(line.width, available)
            var x = trailing ? bounds.width - inset - width : inset
            if trailing, arrow != nil { x = max(x, inset + arrowSpace) }
            drawLine(line, in: context, color: .label, x: x, available: available)
        case .null:
            let width = (38 * GridFonts.scale).rounded()
            let chip = CGRect(
                x: alignsTrailing ? bounds.maxX - inset - width : inset,
                y: floor((bounds.height - chipHeight) / 2), width: width, height: chipHeight)
            UIColor.quaternarySystemFill.setFill()
            UIBezierPath(roundedRect: chip, cornerRadius: 4).fill()
            drawLine(Self.nullLine, in: context, color: .tertiaryLabel, x: chip.midX - Self.nullLine.width / 2)
        case .emptyText:
            let line = Self.emptyLine
            let x = alignsTrailing ? bounds.width - inset - line.width : inset
            drawLine(line, in: context, color: .tertiaryLabel, x: x, available: bounds.width - inset * 2)
        case .boolean(let value):
            let size = GridMetrics.glyph
            (value ? Glyphs.trueImage : Glyphs.falseImage)?
                .draw(in: CGRect(x: floor((bounds.width - size) / 2), y: floor((bounds.height - size) / 2), width: size, height: size))
        case .blob:
            guard let line = content.line else { return }
            let glyph = GridMetrics.glyph - 2
            let width = min(bounds.width - inset * 2, line.width + glyph + 14)
            guard width > glyph + 10 else { return }
            let chip = CGRect(x: inset, y: floor((bounds.height - chipHeight) / 2), width: width, height: chipHeight)
            UIColor.quaternarySystemFill.setFill()
            UIBezierPath(roundedRect: chip, cornerRadius: chipHeight / 2).fill()
            Glyphs.blob?.draw(in: CGRect(x: inset + 5, y: floor((bounds.height - glyph) / 2), width: glyph, height: glyph))
            let textX = inset + 5 + glyph + 3
            drawLine(line, in: context, color: .secondaryLabel, x: textX, available: chip.maxX - 5 - textX)
        }
    }

    /// Draws `text` starting at `x`, cut to `available`, centered vertically.
    private func drawLine(
        _ text: TextLine, in context: CGContext, color: UIColor, x: CGFloat, available: CGFloat = .greatestFiniteMagnitude
    ) {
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
        // UIKit's origin is at the top left; Core Text draws upright with a flipped text matrix.
        let baseline = floor((bounds.height + ascent - descent) / 2)
        context.saveGState()
        context.setFillColor(color.resolvedColor(with: traitCollection).cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// A row's number, pinned to the leading edge. Shows the row's selection too.
final class GridRowNumberView: UICollectionReusableView {
    static let reuseIdentifier = "GridRowNumber"

    private var line: TextLine?
    var isRowSelected = false {
        didSet { if isRowSelected != oldValue { setNeedsDisplay() } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = false
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GridRowNumberView, _) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(row: Int, approximate: Bool) {
        line = TextLine(approximate ? "≈\(row + 1)" : String(row + 1), font: GridFonts.rowNumber)
        setNeedsDisplay()
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        let bounds = self.bounds
        GridColors.bar.setFill()
        context.fill(bounds)
        if isRowSelected {
            GridColors.selection(tintColor).setFill()
            context.fill(bounds)
        }
        let hairline = 1 / max(traitCollection.displayScale, 1)
        GridColors.separator.setFill()
        context.fill(CGRect(x: bounds.maxX - hairline, y: 0, width: hairline, height: bounds.height))
        guard let line else { return }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        _ = CTLineGetTypographicBounds(line.line, &ascent, &descent, nil)
        let color: UIColor = isRowSelected ? tintColor : .secondaryLabel
        context.setFillColor(color.resolvedColor(with: traitCollection).cgColor)
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: bounds.width - 8 - line.width, y: floor((bounds.height + ascent - descent) / 2))
        CTLineDraw(line.line, context)
    }
}

/// A column's title, pinned to the top: its type, name and keys, and the sort arrow.
final class GridHeaderView: UICollectionReusableView {
    static let reuseIdentifier = "GridHeader"

    private let label = UILabel()
    private let sortImage = UIImageView()
    private(set) var column = 0
    /// Builds the header's menu: sorting, and copying the name.
    var menuProvider: ((Int) -> UIMenu?)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        sortImage.translatesAutoresizingMaskIntoConstraints = false
        sortImage.tintColor = .secondaryLabel
        sortImage.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: GridFonts.textSize - 4, weight: .bold)
        sortImage.setContentHuggingPriority(.required, for: .horizontal)
        sortImage.setContentCompressionResistancePriority(.required, for: .horizontal)
        addSubview(label)
        addSubview(sortImage)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: GridMetrics.inset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            sortImage.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: 4),
            sortImage.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -GridMetrics.inset),
            sortImage.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        isAccessibilityElement = true
        accessibilityTraits = [.header, .button]
        addInteraction(UIContextMenuInteraction(delegate: self))
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GridHeaderView, _) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// `ascending` is the column's sort direction, or `nil` if the rows aren't sorted by it.
    func configure(column: Int, title: NSAttributedString, name: String, ascending: Bool?, hint: String) {
        self.column = column
        label.attributedText = title
        sortImage.image = ascending.map { UIImage(systemName: $0 ? "chevron.up" : "chevron.down") } ?? nil
        accessibilityLabel = name
        accessibilityValue =
            switch ascending {
            case true?: String(localized: "Sorted ascending")
            case false?: String(localized: "Sorted descending")
            case nil: nil
            }
        accessibilityHint = hint
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        GridColors.bar.setFill()
        context.fill(bounds)
        let hairline = 1 / max(traitCollection.displayScale, 1)
        GridColors.separator.setFill()
        context.fill(CGRect(x: bounds.maxX - hairline, y: 0, width: hairline, height: bounds.height))
        context.fill(CGRect(x: 0, y: bounds.maxY - hairline, width: bounds.width, height: hairline))
    }
}

extension GridHeaderView: UIContextMenuInteractionDelegate {
    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction, configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let menu = menuProvider?(column) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu }
    }
}

/// Where the headers and row numbers meet. Tapping it clears the sort, as on the Mac.
final class GridCornerView: UICollectionReusableView {
    static let reuseIdentifier = "GridCorner"

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = String(localized: "Clear Sort")
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: GridCornerView, _) in view.setNeedsDisplay() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    var clearSort: (() -> Void)?

    override func accessibilityActivate() -> Bool {
        clearSort?()
        return clearSort != nil
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        GridColors.bar.setFill()
        context.fill(bounds)
        let hairline = 1 / max(traitCollection.displayScale, 1)
        GridColors.separator.setFill()
        context.fill(CGRect(x: bounds.maxX - hairline, y: 0, width: hairline, height: bounds.height))
        context.fill(CGRect(x: 0, y: bounds.maxY - hairline, width: bounds.width, height: hairline))
    }
}
#endif
