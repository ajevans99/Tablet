import Foundation
import FoundationModels
import SQLiteCore

/// Turns a phrase such as “over 500 pages, newest first” into a table's filters and sort.
nonisolated struct FilterWriter {
    struct Result: Equatable {
        var filters: [Filter] = []
        var sort: SortSpec?
        var isEmpty: Bool { filters.isEmpty && sort == nil }
    }

    /// The comparisons the model chooses from, in words.
    private static let comparisons: [(words: String, comparison: Filter.Comparison)] = [
        ("is", .equals), ("is not", .notEquals), ("contains", .contains), ("doesn’t contain", .doesNotContain),
        ("starts with", .beginsWith), ("ends with", .endsWith), ("is under", .lessThan), ("is at most", .lessThanOrEqual),
        ("is over", .greaterThan), ("is at least", .greaterThanOrEqual), ("has no value", .isNull), ("has a value", .isNotNull),
    ]
    private static let ascending = "smallest or earliest first"
    private static let descending = "largest or latest first"

    let database: SQLiteDatabase
    let table: TableDescription
    /// What the grid calls each column whose title isn't its name, by name.
    let titles: [String: String]
    /// Columns to sort by but not filter: a Core Data date is a number no one would type.
    var unfilterable: Set<String> = []

    func result(for phrase: String) async throws -> Result {
        let columns = table.columns.filter { $0.hidden != 1 && $0.presentation != .blob }
        // ``FilterBarModel/titles(of:)`` leaves out titles that two columns share, so labels differ.
        let labels = columns.map { titles[$0.name] ?? $0.name }
        let names = Dictionary(zip(labels, columns.map(\.name)), uniquingKeysWith: { first, _ in first })
        let sample = await TableSample(of: table, in: database, coreDataDates: unfilterable)
        let lines = zip(labels, columns).map { label, column in
            let values = (sample.texts[column.name] ?? []).map { "“\($0)”" }.joined(separator: ", ")
            return "\(label) \(column.declaredType.lowercased())" + (values.isEmpty ? "" : ", such as " + values)
        }
        let described = "The table is \(table.ref.name). Its columns:\n" + lines.joined(separator: "\n")
        let known = sample.texts.values.flatMap(\.self)

        // Asked for both at once, the model adds a sort to every filter and forgets conditions
        // when there's a sort, so it's asked for one at a time.
        var result = Result()
        let filterable = labels.filter { !unfilterable.contains(names[$0] ?? "") }
        if !filterable.isEmpty {
            let form = try Self.filterForm(columns: filterable)
            let filterableNames = Set(filterable.compactMap { names[$0] })
            let examples = Self.filterExamples(columns.filter { filterableNames.contains($0.name) }, sample: sample, titles: titles)
            let content = try await Self.ask(phrase, Self.filterInstructions, described + "\n\nExamples:\n" + examples, form)
            result.filters = Self.filters(from: content, names: names).filter { Self.isGrounded($0, in: phrase, known: known) }
                .map { Self.withStrictness(of: phrase, $0) }
        }
        if Self.mentionsOrder(phrase) {
            let content = try await Self.ask(phrase, Self.sortInstructions, described, try Self.sortForm(columns: labels))
            result.sort = Self.sort(from: content, names: names)
        }
        return result
    }

    private static func ask(
        _ phrase: String, _ instructions: String, _ table: String, _ form: GenerationSchema
    ) async throws -> GeneratedContent {
        func respond(attempt: Int) async throws -> GeneratedContent {
            try await Intelligence.session(instructions: instructions + "\n\n" + table)
                .respond(to: phrase, schema: form, options: Intelligence.options(attempt: attempt, maximumTokens: 250)).content
        }
        do {
            return try await respond(attempt: 0)
        } catch  where IntelligenceError.isWorthRetrying(error) {
            return try await respond(attempt: 1)
        }
    }

    private static var filterInstructions: String {
        """
        You turn a phrase about the rows of a table into conditions on its columns. Include every \
        condition the phrase states, and nothing it doesn’t. Ignore anything about the order of the \
        rows. Write a value as the column does. Today is \(Date.now.formatted(.iso8601.year().month().day())).
        """
    }

    /// Phrases about this table, with the conditions they state. The model copies these better
    /// than it applies examples of another table.
    private static func filterExamples(_ columns: [ColumnInfo], sample: TableSample, titles: [String: String]) -> String {
        func title(_ column: ColumnInfo) -> String { titles[column.name] ?? column.name }
        func condition(_ column: ColumnInfo, _ comparison: Filter.Comparison, _ value: String) -> String {
            let words = comparisons.first { $0.comparison == comparison }?.words ?? ""
            let fields = [("column", title(column)), ("comparison", words), ("value", value)]
            let quoted = fields.map { "\"\($0)\": \"\($1.replacing("\"", with: "'"))\"" }
            return "{" + quoted.joined(separator: ", ") + "}"
        }
        var lines: [String] = []
        func add(_ phrase: String, _ conditions: String...) {
            lines.append("\(phrase) {\"filters\": [\(conditions.joined(separator: ", "))]}")
        }
        let category = columns.first { sample.categories.contains($0.name) }
        let number = columns.first { sample.numbers[$0.name] != nil }
        if let category, let value = sample.texts[category.name]?.first {
            add(value, condition(category, .equals, value))
            add("not \(value)", condition(category, .notEquals, value))
            if let number, let limit = sample.numbers[number.name] {
                add(
                    "\(value), \(title(number)) over \(limit), newest first", condition(category, .equals, value),
                    condition(number, .greaterThan, limit))
            }
        }
        if let number, let limit = sample.numbers[number.name] {
            add("\(title(number)) under \(limit)", condition(number, .lessThan, limit))
            add("\(title(number)) at least \(limit)", condition(number, .greaterThanOrEqual, limit))
        }
        if let optional = columns.first(where: { !$0.isNotNull && $0.primaryKeyPosition == 0 && sample.texts[$0.name] != nil }) {
            add("no \(title(optional)), highest first", condition(optional, .isNull, ""))
            add("unknown \(title(optional))", condition(optional, .isNull, ""))
            add("has a \(title(optional))", condition(optional, .isNotNull, ""))
        }
        if let dated = columns.first(where: { sample.years[$0.name] != nil }), let year = sample.years[dated.name] {
            add("\(title(dated)) in \(year)", condition(dated, .beginsWith, year))
            add("after \(year)", condition(dated, .greaterThan, "\(year)-12-31"))
        }
        if let text = columns.first(where: { sample.texts[$0.name] != nil && sample.years[$0.name] == nil && !sample.categories.contains($0.name) }) {
            add("\(title(text)) mentions river", condition(text, .contains, "river"))
        }
        add("newest first")
        return lines.joined(separator: "\n")
    }

    private static let sortInstructions = """
        You choose the column that a phrase sorts a table’s rows by, and which end comes first. Ignore \
        anything else in the phrase.

        Examples, for a different table of albums with the columns title, minutes, released and price:
        newest first {"column": "released", "order": "\(descending)"}
        youngest {"column": "released", "order": "\(descending)"}
        oldest rock albums {"column": "released", "order": "\(ascending)"}
        over 40 minutes, cheapest first {"column": "price", "order": "\(ascending)"}
        longest {"column": "minutes", "order": "\(descending)"}
        by title {"column": "title", "order": "\(ascending)"}
        """

    /// Forms for the model to fill in. They can only name columns the table has.
    private static func filterForm(columns: [String]) throws -> GenerationSchema {
        typealias Form = DynamicGenerationSchema
        let filter = Form(
            name: "Filter",
            properties: [
                .init(name: "column", schema: Form(name: "Column", anyOf: columns)),
                .init(name: "comparison", schema: Form(name: "Comparison", anyOf: comparisons.map(\.words))),
                .init(name: "value", description: "The value alone, without a unit.", schema: Form(type: String.self)),
            ])
        let filters = Form(
            name: "Filters", properties: [.init(name: "filters", schema: Form(arrayOf: filter, minimumElements: 0, maximumElements: 4))])
        return try GenerationSchema(root: filters, dependencies: [])
    }

    private static func sortForm(columns: [String]) throws -> GenerationSchema {
        typealias Form = DynamicGenerationSchema
        let sort = Form(
            name: "Sort",
            properties: [
                .init(name: "column", schema: Form(name: "Column", anyOf: columns)),
                .init(name: "order", schema: Form(name: "Order", anyOf: [ascending, descending])),
            ])
        return try GenerationSchema(root: sort, dependencies: [])
    }

    private static func text(_ property: String, of content: GeneratedContent) -> String? {
        try? content.value(String.self, forProperty: property)
    }

    private static func filters(from content: GeneratedContent, names: [String: String]) -> [Filter] {
        var filters: [Filter] = []
        for item in (try? content.value([GeneratedContent].self, forProperty: "filters")) ?? [] {
            guard let column = text("column", of: item).flatMap({ names[$0] }), let words = text("comparison", of: item),
                let comparison = comparisons.first(where: { $0.words == words })?.comparison
            else { continue }
            let value = text("value", of: item)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard comparison.isUnary || !value.isEmpty else { continue }
            let filter = Filter(column: column, comparison, comparison.isUnary ? "" : value)
            if !filters.contains(filter) { filters.append(filter) }
        }
        return filters
    }

    private static func sort(from content: GeneratedContent, names: [String: String]) -> SortSpec? {
        guard let column = text("column", of: content).flatMap({ names[$0] }), let order = text("order", of: content) else { return nil }
        return SortSpec(column: column, ascending: order == ascending)
    }

    /// Whether a phrase says how to order rows: “newest first”, “by price”, “most expensive”.
    static func mentionsOrder(_ phrase: String) -> Bool {
        phrase.contains(
            #/(?i)\b(?:(?:first|last)(?!\s+name)|sort(?:ed)?|order(?:ed)?|by|recent(?:ly)?|top|bottom|most|least|best|worst|alphabetical(?:ly)?|ascending|descending|[a-z]{2,}est)\b/#
        )
    }

    /// The filter, without its limit if the phrase leaves it out: “over 500” isn't “at least 500”,
    /// which the model mixes up.
    private static func withStrictness(of phrase: String, _ filter: Filter) -> Filter {
        let value = NSRegularExpression.escapedPattern(for: filter.value)
        func says(_ words: String) -> Bool {
            phrase.range(of: "\\b(?:\(words))\\s+\\W?\(value)(?!\\s+or\\b)", options: [.regularExpression, .caseInsensitive]) != nil
        }
        var filter = filter
        if filter.comparison == .greaterThanOrEqual, says("over|above|more than|greater than|longer than|after") {
            filter.comparison = .greaterThan
        } else if filter.comparison == .lessThanOrEqual, says("under|below|less than|fewer than|shorter than|before") {
            filter.comparison = .lessThan
        }
        return filter
    }

    /// Whether a filter's value comes from the phrase, or is one the table holds, rather than
    /// being made up. A number has to be in the phrase, but may be the end of a range it names
    /// (“the 1800s”).
    private static func isGrounded(_ filter: Filter, in phrase: String, known: [String]) -> Bool {
        let phrase = phrase.lowercased()
        switch filter.comparison {
        case .isNull: return phrase.contains(#/\b(?:no|not|none|without|missing|unknown|empty|blank|null|unset|lacks?|lacking|isn.t|hasn.t)\b/#)
        case .isNotNull: return phrase.contains(#/\b(?:has|have|having|with|known|any|not|set)\b/#)
        default: break
        }
        let value = filter.value.lowercased()
        if let number = Double(value.replacing(",", with: "")) {
            let mentioned = phrase.replacing(",", with: "").matches(of: #/\d+(?:\.\d+)?/#).compactMap { Double($0.output) }
            return mentioned.contains { abs($0 - number) <= ($0 >= 1_000 ? 100 : 0) }
                || phrase.contains(#/[a-z] (?:hundred|thousand|dozen)|one|two|three|four|five|six|seven|eight|nine|ten/#)
        }
        if value.contains(#/^\d{4}-\d{2}/#) { return phrase.contains(#/\d|today|yesterday|week|month|year/#) }
        if mentionsOrder(value), !known.contains(where: { $0.lowercased() == value }) { return false }
        return phrase.contains(value) || known.contains { $0.lowercased() == value }
    }
}
