import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Colors SQL for display: keywords, type names, strings, numbers, comments and quoted names.
///
/// A small tokenizer, not a parser: it only has to make `CREATE` statements from `sqlite_schema`
/// easy to read, so unknown input is left plain rather than rejected.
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

    static func tokens(in sql: String) -> [Token] {
        var tokens: [Token] = []
        var index = sql.startIndex
        func emit(_ kind: Kind, to end: String.Index) {
            tokens.append(Token(kind: kind, text: sql[index..<end]))
            index = end
        }
        /// The index just past the closing `close`, treating a doubled `close` as an escape.
        func endOfQuoted(from start: String.Index, close: Character, doubles: Bool) -> String.Index {
            var i = sql.index(after: start)
            while i < sql.endIndex {
                if sql[i] == close {
                    let next = sql.index(after: i)
                    if doubles, next < sql.endIndex, sql[next] == close {
                        i = sql.index(after: next)
                        continue
                    }
                    return next
                }
                i = sql.index(after: i)
            }
            return sql.endIndex
        }
        while index < sql.endIndex {
            let character = sql[index]
            let rest = sql[index...]
            if character.isWhitespace {
                emit(.whitespace, to: rest.firstIndex { !$0.isWhitespace } ?? sql.endIndex)
            } else if rest.hasPrefix("--") {
                emit(.comment, to: rest.firstIndex(of: "\n") ?? sql.endIndex)
            } else if rest.hasPrefix("/*") {
                emit(.comment, to: rest.firstRange(of: "*/")?.upperBound ?? sql.endIndex)
            } else if character == "'" {
                emit(.string, to: endOfQuoted(from: index, close: "'", doubles: true))
            } else if character == "\"" || character == "`" {
                emit(.quotedIdentifier, to: endOfQuoted(from: index, close: character, doubles: true))
            } else if character == "[" {
                emit(.quotedIdentifier, to: endOfQuoted(from: index, close: "]", doubles: false))
            } else if character == "x" || character == "X", rest.dropFirst().first == "'" {
                emit(.string, to: endOfQuoted(from: sql.index(after: index), close: "'", doubles: false))
            } else if character.isNumber || (character == "." && rest.dropFirst().first?.isNumber == true) {
                emit(.number, to: rest.firstIndex { !($0.isLetter || $0.isNumber || $0 == ".") } ?? sql.endIndex)
            } else if character.isLetter || character == "_" {
                let end = rest.firstIndex { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "$") } ?? sql.endIndex
                let word = sql[index..<end].uppercased()
                emit(keywords.contains(word) ? .keyword : types.contains(word) ? .type : .identifier, to: end)
            } else {
                emit(.punctuation, to: sql.index(after: index))
            }
        }
        return tokens
    }

    /// SQLite's keywords (https://sqlite.org/lang_keywords.html).
    nonisolated static let keywords: Set<String> = [
        "ABORT", "ACTION", "ADD", "AFTER", "ALL", "ALTER", "ALWAYS", "ANALYZE", "AND", "AS", "ASC", "ATTACH",
        "AUTOINCREMENT", "BEFORE", "BEGIN", "BETWEEN", "BY", "CASCADE", "CASE", "CAST", "CHECK", "COLLATE",
        "COLUMN", "COMMIT", "CONFLICT", "CONSTRAINT", "CREATE", "CROSS", "CURRENT", "CURRENT_DATE",
        "CURRENT_TIME", "CURRENT_TIMESTAMP", "DATABASE", "DEFAULT", "DEFERRABLE", "DEFERRED", "DELETE", "DESC",
        "DETACH", "DISTINCT", "DO", "DROP", "EACH", "ELSE", "END", "ESCAPE", "EXCEPT", "EXCLUDE", "EXCLUSIVE",
        "EXISTS", "EXPLAIN", "FAIL", "FILTER", "FIRST", "FOLLOWING", "FOR", "FOREIGN", "FROM", "FULL",
        "GENERATED", "GLOB", "GROUP", "GROUPS", "HAVING", "IF", "IGNORE", "IMMEDIATE", "IN", "INDEX", "INDEXED",
        "INITIALLY", "INNER", "INSERT", "INSTEAD", "INTERSECT", "INTO", "IS", "ISNULL", "JOIN", "KEY", "LAST",
        "LEFT", "LIKE", "LIMIT", "MATCH", "MATERIALIZED", "NATURAL", "NO", "NOT", "NOTHING", "NOTNULL", "NULL",
        "NULLS", "OF", "OFFSET", "ON", "OR", "ORDER", "OTHERS", "OUTER", "OVER", "PARTITION", "PLAN", "PRAGMA",
        "PRECEDING", "PRIMARY", "QUERY", "RAISE", "RANGE", "RECURSIVE", "REFERENCES", "REGEXP", "REINDEX",
        "RELEASE", "RENAME", "REPLACE", "RESTRICT", "RETURNING", "RIGHT", "ROLLBACK", "ROW", "ROWS", "SAVEPOINT",
        "SELECT", "SET", "TABLE", "TEMP", "TEMPORARY", "THEN", "TIES", "TO", "TRANSACTION", "TRIGGER", "UNBOUNDED",
        "UNION", "UNIQUE", "UPDATE", "USING", "VACUUM", "VALUES", "VIEW", "VIRTUAL", "WHEN", "WHERE", "WINDOW",
        "WITH", "WITHOUT", "STRICT", "STORED",
    ]

    /// Type names people declare; SQLite doesn't reserve them.
    static let types: Set<String> = [
        "INTEGER", "INT", "TINYINT", "SMALLINT", "MEDIUMINT", "BIGINT", "TEXT", "VARCHAR", "CHAR", "NCHAR",
        "NVARCHAR", "CLOB", "REAL", "DOUBLE", "FLOAT", "NUMERIC", "DECIMAL", "BOOLEAN", "BOOL", "DATE",
        "DATETIME", "TIMESTAMP", "BLOB", "ANY", "JSON", "UUID",
    ]
}

extension SQLHighlighter {
    /// Colors an editor's `storage` by token, in `font`.
    static func color(_ storage: NSTextStorage, font: PlatformFont) {
        let text = storage.string
        let length = (text as NSString).length
        storage.setAttributes([.font: font, .foregroundColor: textColor], range: NSRange(location: 0, length: length))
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
