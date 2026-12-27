import Foundation

/// A few words that say what a row is, such as the author a foreign key refers to.
public enum RowLabel {
    private static let names: Set = ["name", "fullname", "displayname"]
    private static let givenNames: Set = ["firstname", "givenname", "forename"]
    private static let familyNames: Set = ["lastname", "familyname", "surname"]
    private static let otherNames: Set = ["title", "label", "username", "email"]
    /// How the columns that name a row often end, best first: `CompanyName`, `region_description`.
    private static let endings = ["name", "title", "label", "description"]

    /// The row's name: its `name`, a person's first and last name, its `title` or similar, or a
    /// column that ends like one. Without any of those, its first other text as `column: value`.
    /// `nil` if it has no text. Columns in `key` are left out where they'd only repeat what
    /// refers to the row.
    public static func text(for row: [Cell], columns: [String], excluding key: [String]) -> String? {
        // `first_name`, `FirstName` and `First Name` are all `firstname`.
        let words = columns.map { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
        let key = Set(key.map { $0.lowercased() })
        let others = columns.indices.filter { !key.contains(columns[$0].lowercased()) }

        func text(at index: Int) -> String? {
            guard index < row.count, case .string(let string) = row[index].value.storage, !string.allSatisfy(\.isWhitespace)
            else { return nil }
            return string
        }
        func first(in indices: some Sequence<Int>, where matches: (String) -> Bool) -> String? {
            for index in indices where matches(words[index]) {
                if let text = text(at: index) { return text }
            }
            return nil
        }

        if let name = first(in: columns.indices, where: names.contains) { return name }
        let person = [givenNames, familyNames].compactMap { first(in: columns.indices, where: $0.contains) }
        if !person.isEmpty { return person.joined(separator: " ") }
        if let name = first(in: columns.indices, where: otherNames.contains) { return name }
        for ending in endings {
            if let name = first(in: others, where: { $0.hasSuffix(ending) }) { return name }
        }
        for index in others {
            if let text = text(at: index) { return "\(columns[index]): \(text)" }
        }
        return nil
    }
}
