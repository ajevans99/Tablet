import SQLiteCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Colors SQL for display: keywords, type names, strings, numbers, comments and quoted names.
enum SQLHighlighter {
    enum Kind: Equatable {
        case keyword, type, string, number, comment, identifier, quotedIdentifier, punctuation, whitespace
    }

    struct Token: Equatable {
        var kind: Kind
        var text: Substring
    }

    private enum Palette {
        #if os(visionOS)
        // Paler than the system colors, which are hard to read on glass.
        static let keyword = PlatformColor(red: 1, green: 0.68, blue: 0.84, alpha: 1)
        static let type = PlatformColor(red: 0.60, green: 0.93, blue: 0.93, alpha: 1)
        static let string = PlatformColor(red: 1, green: 0.79, blue: 0.62, alpha: 1)
        static let number = PlatformColor(red: 0.72, green: 0.85, blue: 1, alpha: 1)
        #else
        static let keyword = PlatformColor.systemPink
        static let type = PlatformColor.systemTeal
        static let string = PlatformColor.systemRed
        static let number = PlatformColor.systemBlue
        #endif
    }

    static func highlight(_ sql: String) -> AttributedString {
        var result = AttributedString()
        for token in tokens(in: sql) {
            var piece = AttributedString(token.text)
            switch token.kind {
            case .keyword:
                piece.foregroundColor = Color(Palette.keyword)
                piece.inlinePresentationIntent = .stronglyEmphasized
            case .type: piece.foregroundColor = Color(Palette.type)
            case .string: piece.foregroundColor = Color(Palette.string)
            case .number: piece.foregroundColor = Color(Palette.number)
            case .comment: piece.foregroundColor = .secondary
            case .quotedIdentifier: piece.foregroundColor = .primary
            case .identifier, .punctuation, .whitespace: break
            }
            result += piece
        }
        return result
    }

    private static func tokens(in sql: String) -> [Token] {
        SQLToken.tokens(in: sql).map { token in
            let kind: Kind =
                switch token.kind {
                case .keyword: .keyword
                case .name: types.contains(token.text.uppercased()) ? .type : .identifier
                case .quotedName: .quotedIdentifier
                case .string: .string
                case .number: .number
                case .comment: .comment
                case .parameter, .symbol: .punctuation
                case .whitespace: .whitespace
                }
            return Token(kind: kind, text: token.text)
        }
    }

    /// Type names people declare; SQLite doesn't reserve them.
    private static let types: Set<String> = [
        "INTEGER", "INT", "TINYINT", "SMALLINT", "MEDIUMINT", "BIGINT", "TEXT", "VARCHAR", "CHAR", "NCHAR",
        "NVARCHAR", "CLOB", "REAL", "DOUBLE", "FLOAT", "NUMERIC", "DECIMAL", "BOOLEAN", "BOOL", "DATE",
        "DATETIME", "TIMESTAMP", "BLOB", "ANY", "JSON", "UUID",
    ]
}

extension SQLHighlighter {
    /// Colors an editor's `storage` by token, in `font`.
    static func color(_ storage: NSTextStorage, font: PlatformFont) {
        var text = storage.string
        text.makeContiguousUTF8()
        let length = (text as NSString).length
        // A line too long for the editor continues further in, so it doesn't look like a new one.
        let paragraph = NSMutableParagraphStyle()
        paragraph.headIndent = 4 * ("0" as NSString).size(withAttributes: [.font: font]).width
        storage.setAttributes([.font: font, .foregroundColor: textColor, .paragraphStyle: paragraph], range: NSRange(location: 0, length: length))
        // A huge paste stays plain rather than slowing every keystroke.
        guard length < 200_000 else { return }
        var location = 0
        for token in tokens(in: text) {
            let count = token.text.utf16.count
            if let color = color(for: token.kind) {
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: location, length: count))
            }
            location += count
        }
    }

    #if os(macOS)
    static let textColor = NSColor.textColor
    private static let commentColor = NSColor.secondaryLabelColor
    #else
    static let textColor = UIColor.label
    private static let commentColor = UIColor.secondaryLabel
    #endif

    private static func color(for kind: Kind) -> PlatformColor? {
        switch kind {
        case .keyword: Palette.keyword
        case .type: Palette.type
        case .string: Palette.string
        case .number: Palette.number
        case .comment: commentColor
        case .identifier, .quotedIdentifier, .punctuation, .whitespace: nil
        }
    }
}
