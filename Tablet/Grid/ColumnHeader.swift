import AppKit
import SQLiteCore

/// Column header titles: a type glyph, the name, a key for primary-key columns and an arrow
/// for foreign keys.
enum ColumnHeader {
    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    private static let measureFont = NSFont.systemFont(ofSize: 12)
    private static let measureNumberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    nonisolated static func symbolName(for presentation: ColumnPresentation) -> String {
        switch presentation {
        case .integer: "number"
        case .real, .numeric: "x.squareroot"
        case .text: "textformat"
        case .blob: "shippingbox"
        case .boolean: "checkmark.square"
        case .date: "calendar"
        case .json: "curlybraces"
        case .any: "circle.dashed"
        }
    }

    static func typeName(for column: GridColumn) -> String {
        column.declaredType.isEmpty ? "no declared type" : column.declaredType
    }

    static func title(for column: GridColumn) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let glyphColor = NSColor.secondaryLabelColor
        if column.isPrimaryKey {
            result.append(glyph("key.fill", color: .systemOrange))
            result.append(NSAttributedString(string: " "))
        }
        result.append(glyph(symbolName(for: column.presentation), color: glyphColor))
        result.append(
            NSAttributedString(
                string: " " + column.title,
                attributes: [
                    .font: font,
                    .foregroundColor: NSColor.headerTextColor,
                ]))
        if column.foreignKeyTarget != nil {
            result.append(NSAttributedString(string: " "))
            result.append(glyph("arrow.right.circle", color: .controlAccentColor))
        }
        return result
    }

    private static func glyph(_ name: String, color: NSColor) -> NSAttributedString {
        let configuration = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return NSAttributedString() }
        let attachment = NSTextAttachment()
        attachment.image = image
        attachment.bounds = CGRect(x: 0, y: -1, width: image.size.width, height: image.size.height)
        return NSAttributedString(attachment: attachment)
    }

    static func toolTip(for column: GridColumn, sortIsCheap: Bool) -> String {
        var lines = [column.title == column.name ? "\(column.name): \(typeName(for: column))" : "\(column.title) (\(column.name)): \(typeName(for: column))"]
        if let note = column.note { lines.append(note) }
        var facts: [String] = []
        if column.isPrimaryKey { facts.append("primary key") }
        if column.isNotNull { facts.append("not null") }
        if column.isIndexed { facts.append("indexed") }
        if !facts.isEmpty { lines.append(facts.joined(separator: ", ")) }
        if let target = column.foreignKeyTarget {
            lines.append("References \(target). To open the referenced row, click the arrow next to a value or Command-click the value.")
        }
        if !sortIsCheap { lines.append("Not indexed. Sorting by this column scans the whole table for each page.") }
        return lines.joined(separator: "\n")
    }

    static func initialWidth(for column: GridColumn) -> CGFloat {
        switch column.presentation {
        case .integer, .real, .numeric: 90
        case .boolean: 64
        case .date: 150
        case .blob: 120
        case .text, .json, .any: 160
        }
    }

    static func contentWidth(_ content: CellContent) -> CGFloat {
        switch content.kind {
        case .null: 54
        case .emptyText: 40
        case .boolean: 48
        case .blob: (content.line?.width ?? 60) + 40
        case .number, .text: min(content.line?.width ?? 60, 420) + 16
        }
    }
}
