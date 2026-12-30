import CoreGraphics
import Foundation
import GRDB
import ImageIO
import SQLiteCore

/// The ways the inspector can show a value.
enum ValueMode: String, Identifiable, Hashable {
    case null, number, text, json, propertyList, image, hex

    var id: Self { self }

    var title: String {
        switch self {
        case .null: "NULL"
        case .number: String(localized: "Number")
        case .text: String(localized: "Text")
        case .json: "JSON"
        case .propertyList: String(localized: "Property List")
        case .image: String(localized: "Image")
        case .hex: String(localized: "Hex")
        }
    }
}

extension ValueMode? {
    /// The mode picked if it's one of `modes`, or else the first, which suits the value best.
    subscript(in modes: [ValueMode]) -> ValueMode? {
        get { flatMap { modes.contains($0) ? $0 : nil } ?? modes.first }
        set { self = newValue }
    }
}

/// Another reading of a value: a hex integer, a Unix timestamp, an ISO date, a link.
struct Interpretation: Identifiable, Hashable, Sendable {
    var label: String
    var value: String
    var detail: String?
    var url: URL?

    var id: String { label }
}

/// A fetched cell, analyzed off the main thread into everything the inspector can show.
nonisolated struct InspectedValue: Sendable {
    /// TEXT characters or BLOB bytes fetched at first. Longer values offer Show All.
    static let initialLimit = 1_000_000
    /// Images and property lists up to this size are fetched whole so they can be decoded.
    static let decodeLimit = 32 * 1024 * 1024
    /// BLOB bytes shown in the hex view.
    static let hexLimit = 64 * 1024

    var cell: Cell
    var modes: [ValueMode] = []
    var interpretations: [Interpretation] = []
    var text: String?
    var json: (root: TreeNode, isTruncated: Bool)?
    var propertyList: (root: TreeNode, isTruncated: Bool)?
    var image: CGImage?
    var imageDescription: String?
    /// The bytes of a BLOB the hex view shows.
    var bytes: Data?
    var blobKind: String?
    var affinityNote: String?

    /// Whether a partly fetched BLOB is worth fetching whole to decode it.
    static func wantsWholeBlob(_ cell: Cell) -> Bool {
        guard cell.isTruncated, let data = cell.value.dataValue, (cell.length ?? .max) <= decodeLimit else { return false }
        switch CellFormatter.sniff(data) {
        case "PNG", "JPEG", "GIF", "HEIC", "WebP", "Property List": return true
        default: return data.starts(with: Array("<?xml".utf8))
        }
    }

    @concurrent static func analyze(_ cell: Cell, column: GridColumn) async -> InspectedValue {
        var result = InspectedValue(cell: cell)
        result.affinityNote = affinityNote(column: column, storage: cell.storageClass)
        let dateLike = isDateLike(column)
        switch cell.value.storage {
        case .null:
            result.modes = [.null]
        case .int64(let value):
            result.modes = [.number]
            // A Core Data date isn't Unix time, so only it is offered.
            result.interpretations =
                coreDataInterpretations(Double(value), display: column.display, entity: value)
                + integerInterpretations(value, dateLike: dateLike && column.display == .value)
        case .double(let value):
            result.modes = [.number]
            result.interpretations = coreDataInterpretations(value, display: column.display, entity: nil)
            if column.display == .value { result.interpretations += realInterpretations(value, dateLike: dateLike) }
        case .string(let string):
            result.text = string
            if let json = JSONTreeParser.parse(string) {
                result.json = json
                result.modes = [.json, .text]
            } else {
                result.modes = [.text]
            }
            result.interpretations = textInterpretations(string)
        case .blob(let data):
            result.blobKind = CellFormatter.sniff(data)
            if !cell.isTruncated, let (image, description) = decodeImage(data) {
                result.image = image
                result.imageDescription = description
                result.modes.append(.image)
            }
            if !cell.isTruncated, let tree = PropertyListTree.make(data) {
                result.propertyList = tree
                result.modes.append(.propertyList)
            }
            if result.modes.isEmpty, let text = String(data: data.prefix(InspectedValue.hexLimit), encoding: .utf8),
                !text.isEmpty, !text.unicodeScalars.contains(where: { $0.value < 0x20 && !"\t\n\r".unicodeScalars.contains($0) })
            {
                result.text = text
                result.modes.append(.text)
            }
            result.bytes = data.prefix(hexLimit)
            result.modes.append(.hex)
        }
        return result
    }

    // MARK: Interpretations

    private static func affinityNote(column: GridColumn, storage: StorageClass) -> String? {
        // Dates and JSON are conventionally stored as text in columns SQLite gives NUMERIC affinity.
        guard !column.declaredType.isEmpty, storage != .null, column.presentation != .date, column.presentation != .json
        else { return nil }
        let affinity = Affinity(declaredType: column.declaredType)
        let fits =
            switch affinity {
            case .integer, .real, .numeric: storage == .integer || storage == .real
            case .text: storage == .text
            case .blob: true
            }
        return fits ? nil : "Stored as \(storage.rawValue) in a column with \(affinity.rawValue) affinity."
    }

    private static func isDateLike(_ column: GridColumn) -> Bool {
        if column.presentation == .date { return true }
        let name = column.name.lowercased()
        return ["date", "time", "julian", "created", "updated", "modified", "expires", "deleted"].contains { name.contains($0) }
            || name.hasSuffix("_at") || (column.name.count > 2 && column.name.hasSuffix("At"))
    }

    /// What a Core Data column's number means: a date counted from 2001, or an entity.
    private static func coreDataInterpretations(_ value: Double, display: CellDisplay, entity: Int64?) -> [Interpretation] {
        switch display {
        case .referenceDate where value.isFinite && abs(value) < 1e11:
            return [dateInterpretation("Core Data date", Date(timeIntervalSinceReferenceDate: value))]
        case .entityName(let names):
            guard let entity, let name = names[entity] else { return [] }
            return [Interpretation(label: "Entity", value: name)]
        default:
            return []
        }
    }

    private static func integerInterpretations(_ value: Int64, dateLike: Bool) -> [Interpretation] {
        var result = [Interpretation(label: "Hexadecimal", value: "0x" + String(UInt64(bitPattern: value), radix: 16, uppercase: true))]
        guard dateLike else { return result }
        let magnitude = abs(Double(value))
        if (1e8..<5e9).contains(magnitude) {
            result.append(dateInterpretation("Unix time", Date(timeIntervalSince1970: Double(value))))
        } else if (1e11..<5e12).contains(magnitude) {
            result.append(dateInterpretation("Unix time (ms)", Date(timeIntervalSince1970: Double(value) / 1000)))
        } else if (1e14..<5e15).contains(magnitude) {
            result.append(dateInterpretation("Unix time (µs)", Date(timeIntervalSince1970: Double(value) / 1_000_000)))
        }
        return result
    }

    private static func realInterpretations(_ value: Double, dateLike: Bool) -> [Interpretation] {
        guard dateLike, value.isFinite else { return [] }
        if (2_400_000..<2_600_000).contains(value) {
            return [dateInterpretation("Julian day", Date(timeIntervalSince1970: (value - 2_440_587.5) * 86_400))]
        }
        if (1e8..<5e9).contains(abs(value)) {
            return [dateInterpretation("Unix time", Date(timeIntervalSince1970: value))]
        }
        return []
    }

    private static func textInterpretations(_ text: String) -> [Interpretation] {
        if let (date, hasZone) = parseDate(text) {
            var interpretation = dateInterpretation("Date", date)
            // SQLite's date functions write UTC without saying so.
            if !hasZone { interpretation.detail = (interpretation.detail ?? "") + " · read as UTC" }
            return [interpretation]
        }
        if text.count < 2048, !text.contains(where: \.isWhitespace), let url = URL(string: text),
            let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "ftp"].contains(scheme)
        {
            return [Interpretation(label: "Link", value: text, url: url)]
        }
        return []
    }

    private static func dateInterpretation(_ label: String, _ date: Date) -> Interpretation {
        Interpretation(
            label: label,
            value: date.formatted(date: .long, time: .standard),
            detail: date.formatted(.relative(presentation: .named))
        )
    }

    /// ISO 8601 and SQLite's `YYYY-MM-DD HH:MM:SS[.SSS]` (UTC unless a zone is given), and
    /// whether the text gave a zone.
    static func parseDate(_ text: String) -> (Date, hasZone: Bool)? {
        guard (10...35).contains(text.count), text.first?.isNumber == true,
            text.wholeMatch(of: /\d{4}-\d{2}-\d{2}([T ]\d{2}:\d{2}(:\d{2}(\.\d+)?)?)?(Z|[+-]\d{2}:?\d{2})?/) != nil
        else { return nil }
        var iso = text.replacingOccurrences(of: " ", with: "T")
        if iso.count == 10 { iso += "T00:00:00" }
        if iso.count == 16 { iso += ":00" }
        let time = iso.dropFirst(19)
        let hasZone = time.contains("Z") || time.contains("+") || time.contains("-")
        if !hasZone { iso += "Z" }
        let style = Date.ISO8601FormatStyle(includingFractionalSeconds: iso.contains("."))
        return (try? Date(iso, strategy: style)).map { ($0, hasZone) }
    }

    // MARK: Images

    private static func decodeImage(_ data: Data) -> (CGImage, String)? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0,
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? image.width
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? image.height
        let type = CellFormatter.sniff(data) ?? (CGImageSourceGetType(source) as String?)?.components(separatedBy: ".").last?.uppercased() ?? "Image"
        return (image, "\(type) · \(width) × \(height) pixels")
    }
}
