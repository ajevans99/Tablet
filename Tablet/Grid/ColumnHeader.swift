import SQLiteCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Column header titles: a type glyph, the name, a key for primary-key columns and an arrow
/// for foreign keys.
enum ColumnHeader {
    #if os(macOS)
    private static let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
    private static let textColor = NSColor.headerTextColor
    private static let glyphColor = NSColor.secondaryLabelColor
    private static let keyColor = NSColor.systemOrange
    private static let linkColor = NSColor.controlAccentColor
    private static let glyphSize: CGFloat = 9
    #else
    static let font = UIFont.systemFont(ofSize: GridFonts.textSize - 2, weight: .semibold)
    private static let textColor = UIColor.label
    private static let glyphColor = UIColor.secondaryLabel
    private static let keyColor = UIColor.systemOrange
    private static let linkColor = UIColor.tintColor
    private static let glyphSize: CGFloat = GridFonts.textSize - 4
    #endif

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
        if column.isPrimaryKey {
            result.append(glyph("key.fill", color: keyColor))
            result.append(NSAttributedString(string: " "))
        }
        result.append(glyph(symbolName(for: column.presentation), color: glyphColor))
        result.append(
            NSAttributedString(
                string: " " + column.title,
                attributes: [
                    .font: font,
                    .foregroundColor: textColor,
                ]))
        if column.foreignKeyTarget != nil {
            result.append(NSAttributedString(string: " "))
            result.append(glyph("arrow.right.circle", color: linkColor))
        }
        return result
    }

    private static func glyph(_ name: String, color: PlatformColor) -> NSAttributedString {
        #if os(macOS)
        let configuration = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
            .applying(.init(paletteColors: [color]))
        guard
            let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                .withSymbolConfiguration(configuration)
        else { return NSAttributedString() }
        #else
        let configuration = UIImage.SymbolConfiguration(pointSize: glyphSize, weight: .semibold)
            .applying(UIImage.SymbolConfiguration(paletteColors: [color]))
        guard let image = UIImage(systemName: name, withConfiguration: configuration) else { return NSAttributedString() }
        #endif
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
        let width: CGFloat =
            switch column.presentation {
            case .integer, .real, .numeric: 90
            case .boolean: 64
            case .date: 150
            case .blob: 120
            case .text, .json, .any: 160
            }
        return width * GridFonts.scale
    }

    static func contentWidth(_ content: CellContent) -> CGFloat {
        let scale = GridFonts.scale
        return switch content.kind {
        case .null: 54 * scale
        case .emptyText: 40 * scale
        case .boolean: 48 * scale
        case .blob: (content.line?.width ?? 60 * scale) + 40 * scale
        case .number, .text: min(content.line?.width ?? 60 * scale, 420 * scale) + 16
        }
    }
}
