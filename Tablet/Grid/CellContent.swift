@preconcurrency import CoreText
import GRDB
import SQLiteCore

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What one grid cell displays. Built off the main thread; the text is typeset on first draw
/// and cached, so a row that scrolls back into view only draws glyphs.
nonisolated struct CellContent: Sendable {
    enum Kind: Sendable, Hashable {
        case text
        case number
        case null
        case emptyText
        case boolean(Bool)
        case blob
    }

    var kind: Kind
    var text: String
    var accessibilityLabel: String
    private let cache: LineCache?

    init(kind: Kind, text: String, accessibilityLabel: String) {
        self.kind = kind
        self.text = text
        self.accessibilityLabel = accessibilityLabel
        switch kind {
        case .text, .number, .blob: cache = LineCache()
        case .null, .emptyText, .boolean: cache = nil
        }
    }

    /// The typeset text. Core Text serializes line creation across threads (measured: eight
    /// threads were no faster than one), so lines are made lazily for cells that are shown.
    @MainActor var line: TextLine? {
        guard let cache else { return nil }
        if let line = cache.line { return line }
        let font =
            switch kind {
            case .number: GridFonts.number
            case .blob: GridFonts.badge
            default: GridFonts.text
            }
        let line = TextLine(text, font: font)
        cache.line = line
        return line
    }

    static let null = CellContent(kind: .null, text: "NULL", accessibilityLabel: "NULL")
    static let emptyText = CellContent(kind: .emptyText, text: "", accessibilityLabel: "Empty text")
}

/// Holds a cell's typeset line. Created empty off the main thread; read and written only on
/// the main thread after the page is handed to the grid.
@MainActor
final class LineCache {
    var line: TextLine?

    nonisolated init() {}
}

/// A typeset single line of text. `CTLine` is immutable and safe to share across threads.
nonisolated struct TextLine: @unchecked Sendable {
    let line: CTLine
    let width: CGFloat

    init(_ string: String, font: PlatformFont) {
        let attributed = NSAttributedString(
            string: string,
            attributes: [
                .font: font,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        line = CTLineCreateWithAttributedString(attributed)
        width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The line shortened with "…" to fit `width`, or itself if it already fits.
    func truncated(toFit width: CGFloat) -> CTLine {
        guard self.width > width else { return line }
        return CTLineCreateTruncatedLine(line, Double(max(width, 0)), .end, GridFonts.ellipsis) ?? line
    }
}

/// Core Text documents fonts and lines as safe to use from multiple threads at once; `NSFont`
/// and `UIFont` are toll-free bridged to `CTFont`. These are immutable, hence `nonisolated(unsafe)`.
nonisolated enum GridFonts {
    /// The text size: the Mac's small grid text, and larger where it's read at arm's length.
    #if os(macOS)
    static let textSize: CGFloat = 12
    #elseif os(visionOS)
    static let textSize: CGFloat = 17
    #else
    static let textSize: CGFloat = 15
    #endif
    /// How much larger the text is than on the Mac, to scale widths measured there.
    static let scale = textSize / 12

    #if os(macOS)
    nonisolated(unsafe) static let text = PlatformFont.systemFont(ofSize: textSize)
    nonisolated(unsafe) static let number = PlatformFont.monospacedDigitSystemFont(ofSize: textSize, weight: .regular)
    nonisolated(unsafe) static let badge = PlatformFont.systemFont(ofSize: textSize - 1, weight: .medium)
    nonisolated(unsafe) static let chip: PlatformFont = {
        let size = textSize - 2
        let base = PlatformFont.systemFont(ofSize: size, weight: .medium)
        #if os(macOS)
        let descriptor = base.fontDescriptor.withSymbolicTraits(.italic)
        return NSFont(descriptor: descriptor, size: size) ?? base
        #else
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) else { return base }
        return UIFont(descriptor: descriptor, size: size)
        #endif
    }()
    nonisolated(unsafe) static let rowNumber = PlatformFont.monospacedDigitSystemFont(ofSize: textSize - 2, weight: .regular)
    #else
    // UIFont is Sendable; NSFont isn't marked so.
    static let text = PlatformFont.systemFont(ofSize: textSize)
    static let number = PlatformFont.monospacedDigitSystemFont(ofSize: textSize, weight: .regular)
    static let badge = PlatformFont.systemFont(ofSize: textSize - 1, weight: .medium)
    static let chip: PlatformFont = {
        let size = textSize - 2
        let base = PlatformFont.systemFont(ofSize: size, weight: .medium)
        #if os(macOS)
        let descriptor = base.fontDescriptor.withSymbolicTraits(.italic)
        return NSFont(descriptor: descriptor, size: size) ?? base
        #else
        guard let descriptor = base.fontDescriptor.withSymbolicTraits(.traitItalic) else { return base }
        return UIFont(descriptor: descriptor, size: size)
        #endif
    }()
    static let rowNumber = PlatformFont.monospacedDigitSystemFont(ofSize: textSize - 2, weight: .regular)
    #endif
    nonisolated(unsafe) static let ellipsis: CTLine = {
        let attributed = NSAttributedString(
            string: "…",
            attributes: [
                .font: text,
                NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
            ])
        return CTLineCreateWithAttributedString(attributed)
    }()
}

/// Column facts the grid needs for layout and formatting.
nonisolated struct GridColumn: Sendable, Hashable, Identifiable {
    var name: String
    /// What the header and inspector call it: the name, or a Core Data property's name.
    var title: String
    var declaredType: String
    var presentation: ColumnPresentation
    var isPrimaryKey: Bool
    var isNotNull: Bool
    var isIndexed: Bool
    var foreignKeyTarget: String?
    var display = CellDisplay.value
    /// More about the column for its header's tooltip, such as what a Core Data column holds.
    var note: String?

    var id: String { name }

    /// Numbers align right; everything else aligns left.
    var prefersTrailingAlignment: Bool {
        switch presentation {
        case .integer, .real, .numeric: true
        default: false
        }
    }

    static func columns(for description: TableDescription, coreData: CoreDataStore? = nil) -> [GridColumn] {
        let foreignKeys = Dictionary(
            description.foreignKeys.flatMap { fk in fk.originColumns.map { ($0, fk.destinationTable) } },
            uniquingKeysWith: { first, _ in first }
        )
        let coreDataTable = coreData?.table(for: description.summary)
        var columns = description.columns.filter { $0.hidden != 1 }.map { column in
            var result = GridColumn(
                name: column.name,
                title: column.name,
                declaredType: column.declaredType,
                presentation: column.presentation,
                isPrimaryKey: column.primaryKeyPosition > 0,
                isNotNull: column.isNotNull,
                isIndexed: description.isIndexedLeading(column.name),
                foreignKeyTarget: foreignKeys[column.name]
            )
            if let coreData, let property = coreDataTable?.columns[column.name] {
                result.adopt(property, of: coreData)
            }
            return result
        }
        // Sub-entities sharing a table can each have a property of one name (`ZEDITION`,
        // `ZEDITION1`): those are titled by entity, `Book.edition`.
        if let coreDataTable {
            let counts = Dictionary(columns.map { ($0.title.lowercased(), 1) }, uniquingKeysWith: +)
            for index in columns.indices where counts[columns[index].title.lowercased(), default: 0] > 1 {
                if let entity = coreDataTable.columns[columns[index].name]?.entity {
                    columns[index].title = "\(entity).\(columns[index].title)"
                }
            }
        }
        return columns
    }
}

/// How a column's values show, beyond their storage class.
nonisolated enum CellDisplay: Sendable, Hashable {
    case value
    /// Numbers are seconds since 1 January 2001, as Core Data stores dates.
    case referenceDate
    /// Numbers are Core Data entity numbers, shown by name.
    case entityName([Int64: String])
    /// 16-byte BLOBs are UUIDs.
    case uuid
}

nonisolated enum CellFormatter {
    /// Longest text typeset for a cell (about 960 points at 12 pt); longer values are cut and
    /// marked with "…". Typesetting cost grows with length, and Core Text serializes line
    /// creation across threads, so this bounds the cost of every page.
    static let displayLimit = 160
    private static let byteCount = ByteCountFormatStyle(style: .file)

    static func format(_ rows: [[Cell]], columns: [GridColumn]) -> [[CellContent]] {
        rows.map { row in
            zip(row, columns).map { cell, column in content(for: cell, column: column) }
        }
    }

    /// `2026-12-22 19:33:11`, in the local time zone.
    static let dateStyle = Date.ISO8601FormatStyle(timeZone: .current).year().month().day().dateSeparator(.dash)
        .dateTimeSeparator(.space).time(includingFractionalSeconds: false).timeSeparator(.colon)

    static func content(for cell: Cell, column: GridColumn) -> CellContent {
        if column.display != .value, let shown = displayed(cell, as: column.display) { return shown }
        switch cell.value.storage {
        case .null:
            return .null
        case .int64(let value):
            if column.presentation == .boolean, value == 0 || value == 1 {
                return CellContent(kind: .boolean(value == 1), text: "", accessibilityLabel: value == 1 ? "True" : "False")
            }
            let text = String(value)
            return CellContent(kind: .number, text: text, accessibilityLabel: text)
        case .double(let value):
            let text = value.description
            return CellContent(kind: .number, text: text, accessibilityLabel: text)
        case .string(let string):
            if string.isEmpty, !cell.isTruncated {
                return .emptyText
            }
            let display = singleLine(string, truncated: cell.isTruncated)
            return CellContent(kind: .text, text: display, accessibilityLabel: display)
        case .blob(let data):
            let size = byteCount.format(Int64(cell.length ?? data.count))
            let label = cell.isTruncated ? nil : sniff(data)
            let text = [label, size].compactMap(\.self).joined(separator: " · ")
            return CellContent(kind: .blob, text: text, accessibilityLabel: "Binary data, \(text)")
        }
    }

    /// The cell as `display` shows it, or `nil` for a value it doesn't apply to (text in a
    /// date column), which shows as it's stored.
    private static func displayed(_ cell: Cell, as display: CellDisplay) -> CellContent? {
        switch (display, cell.value.storage) {
        case (.referenceDate, .int64(let seconds)):
            return referenceDate(Double(seconds))
        case (.referenceDate, .double(let seconds)):
            return referenceDate(seconds)
        case (.entityName(let names), .int64(let number)):
            guard let name = names[number] else { return nil }
            return CellContent(kind: .text, text: name, accessibilityLabel: "\(name), entity \(number)")
        case (.uuid, .blob(let data)) where data.count == 16 && !cell.isTruncated:
            let uuid = data.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }.uuidString
            return CellContent(kind: .text, text: uuid, accessibilityLabel: "UUID \(uuid)")
        default:
            return nil
        }
    }

    private static func referenceDate(_ seconds: Double) -> CellContent? {
        // Beyond about 3,000 years either way it's not a date.
        guard seconds.isFinite, abs(seconds) < 1e11 else { return nil }
        let date = Date(timeIntervalSinceReferenceDate: seconds)
        return CellContent(kind: .text, text: dateStyle.format(date), accessibilityLabel: date.formatted(date: .long, time: .standard))
    }

    /// One line of text: control characters become visible symbols, long values are cut.
    static func singleLine(_ string: String, truncated: Bool) -> String {
        var result = ""
        result.reserveCapacity(min(string.utf8.count, displayLimit + 1))
        var count = 0
        var cut = truncated
        for character in string {
            if count == displayLimit {
                cut = true
                break
            }
            switch character {
            case "\r\n", "\n", "\r": result.append("⏎")
            case "\t": result.append("⇥")
            default: result.append(character)
            }
            count += 1
        }
        if cut { result.append("…") }
        return result
    }

    /// Recognizes common payloads by their magic numbers.
    static func sniff(_ data: Data) -> String? {
        let bytes = [UInt8](data.prefix(16))
        func starts(_ prefix: [UInt8], at offset: Int = 0) -> Bool {
            bytes.count >= offset + prefix.count && Array(bytes[offset..<offset + prefix.count]) == prefix
        }
        if starts([0x89, 0x50, 0x4E, 0x47]) { return "PNG" }
        if starts([0xFF, 0xD8, 0xFF]) { return "JPEG" }
        if starts(Array("GIF8".utf8)) { return "GIF" }
        if starts(Array("%PDF".utf8)) { return "PDF" }
        if starts([0x50, 0x4B, 0x03, 0x04]) { return "ZIP" }
        if starts([0x1F, 0x8B]) { return "GZIP" }
        if starts(Array("bplist".utf8)) { return "Property List" }
        if starts(Array("SQLite format 3".utf8)) { return "SQLite" }
        if starts(Array("ftypheic".utf8), at: 4) || starts(Array("ftypheix".utf8), at: 4) { return "HEIC" }
        if starts(Array("RIFF".utf8)), starts(Array("WEBP".utf8), at: 8) { return "WebP" }
        return nil
    }
}
