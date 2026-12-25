import Foundation
import SQLiteCore

/// Questions about a database with the statements that answer them, made from its own tables,
/// values and foreign keys. A small model copies names and joins better than it works them out.
nonisolated struct QueryExamples {
    struct Table {
        var description: TableDescription
        var sample: TableSample
        var name: String { SchemaPrompt.identifier(description.ref.name) }
        /// The table's name in a sentence. A Core Data table has its entity's name.
        var words: String
        /// The Core Data model's names for columns, by name.
        var titles: [String: String] = [:]
        var coreDataDates: Set<String> = []
        var label: String? { sample.label(of: description) }
        var firstNumber: String? { description.columns.map(\.name).first { sample.numbers[$0] != nil } }
        /// What to add up for a total, in words and in SQL: a quantity times a price if the table
        /// has both, or else a real number, which is more often an amount than a whole one is.
        var amount: (words: String, sql: String)? {
            let numbers = description.columns.filter { sample.numbers[$0.name] != nil }
            func named(_ parts: String...) -> String? {
                description.columns.map(\.name).first { name in parts.contains { name.localizedCaseInsensitiveContains($0) } }
            }
            if let price = named("price", "cost", "rate"), let quantity = named("quantity", "qty", "copies", "units"), price != quantity {
                return ("amount", "\(column(quantity)) * \(column(price))")
            }
            return (numbers.first { $0.affinity == .real } ?? numbers.first).map { (title($0.name), column($0.name)) }
        }

        func title(_ column: String) -> String { titles[column] ?? column }

        /// A column of dates, as text that SQLite's date functions read.
        func date(_ name: String) -> String {
            coreDataDates.contains(name) ? "\(column(name)) + 978307200, 'unixepoch'" : column(name)
        }

        func column(_ column: String) -> String { "\(name).\(SchemaPrompt.identifier(column))" }
    }

    /// A foreign key of one column, from one described table to another.
    private struct Link {
        var from: Table
        var to: Table
        var condition: String
        var fromColumn: String
        var toColumn: String
    }

    private let tables: [Table]
    private let links: [Link]

    /// `tables` has the most relevant first.
    init(_ tables: [Table]) {
        self.tables = tables
        links = tables.flatMap { table in
            table.description.foreignKeys.compactMap { key in
                guard key.originColumns.count == 1,
                    let other = tables.first(where: { $0.description.ref.name.isSameSQLName(as: key.destinationTable) }),
                    other.name != table.name,
                    let target = key.destinationColumns[0] ?? other.description.columns.first(where: { $0.primaryKeyPosition == 1 })?.name
                else { return nil }
                let (from, to) = (table.column(key.originColumns[0]), other.column(target))
                return Link(from: table, to: other, condition: "\(to) = \(from)", fromColumn: from, toColumn: to)
            }
        }
    }

    var text: String {
        var lines: [String] = []
        func add(_ question: String, _ sql: String) {
            let line = "\(question) \(sql)"
            if !lines.contains(line) { lines.append(line) }
        }
        for table in tables.prefix(3) {
            add("How many \(table.words) are there?", "SELECT count(*) AS number FROM \(table.name)")
            for column in table.description.columns.map(\.name) where table.sample.categories.contains(column) {
                guard let value = table.sample.texts[column]?.first else { continue }
                add("\(table.words) that are \(value).", "SELECT \(table.name).* FROM \(table.name) WHERE \(table.column(column)) = \(Self.quoted(value))")
                break
            }
            if let number = table.firstNumber, let value = table.sample.numbers[number] {
                add(
                    "\(table.words) with \(table.title(number)) over \(value).",
                    "SELECT \(table.name).* FROM \(table.name) WHERE \(table.column(number)) > \(value)")
                add(
                    "The three \(table.words) with the highest \(table.title(number)).",
                    "SELECT \(table.name).* FROM \(table.name) ORDER BY \(table.column(number)) DESC LIMIT 3")
            }
            if let empty = table.description.columns.first(where: { !$0.isNotNull && $0.primaryKeyPosition == 0 && table.sample.texts[$0.name] != nil }) {
                add("\(table.words) with no \(table.title(empty.name)).", "SELECT \(table.name).* FROM \(table.name) WHERE \(table.column(empty.name)) IS NULL")
            }
        }
        if let table = tables.first(where: { $0.amount != nil }), let amount = table.amount {
            add("The total \(amount.words) of all \(table.words).", "SELECT sum(\(amount.sql)) AS total FROM \(table.name)")
            if let column = table.description.columns.map(\.name).first(where: table.sample.categories.contains),
                let value = table.sample.texts[column]?.first
            {
                add(
                    "The average and total \(amount.words) of \(table.words) that are \(value).",
                    "SELECT avg(\(amount.sql)) AS average, sum(\(amount.sql)) AS total FROM \(table.name) "
                        + "WHERE \(table.column(column)) = \(Self.quoted(value))")
                add(
                    "The number of \(table.words) for each \(table.title(column)).",
                    "SELECT \(table.column(column)), count(*) AS number FROM \(table.name) GROUP BY \(table.column(column)) ORDER BY number DESC")
            }
        }
        if let table = tables.first(where: { !$0.sample.years.isEmpty }),
            let date = table.description.columns.map(\.name).first(where: { table.sample.years[$0] != nil }), let year = table.sample.years[date]
        {
            add("How many \(table.words) in \(year)?", "SELECT count(*) AS number FROM \(table.name) WHERE strftime('%Y', \(table.date(date))) = '\(year)'")
            add("\(table.words) in March \(year).", "SELECT \(table.name).* FROM \(table.name) WHERE strftime('%Y-%m', \(table.date(date))) = '\(year)-03'")
            add(
                "\(table.words) each month in \(year).",
                "SELECT strftime('%Y-%m', \(table.date(date))) AS month, count(*) AS number FROM \(table.name) "
                    + "WHERE strftime('%Y', \(table.date(date))) = '\(year)' GROUP BY month ORDER BY month")
        }
        for link in links.prefix(4) {
            guard let label = link.to.label else { continue }
            let join = "FROM \(link.from.name) JOIN \(link.to.name) ON \(link.condition)"
            if let value = link.to.sample.texts[label]?.first {
                add("\(link.from.words) of \(value).", "SELECT \(link.from.name).* \(join) WHERE \(link.to.column(label)) = \(Self.quoted(value))")
            }
            add(
                "The number of \(link.from.words) for each of the \(link.to.words).",
                "SELECT \(link.to.column(label)), count(*) AS number \(join) GROUP BY \(link.toColumn) ORDER BY number DESC")
            add(
                "\(link.to.words) with no \(link.from.words).",
                "SELECT \(link.to.name).* FROM \(link.to.name) WHERE \(link.toColumn) NOT IN (SELECT \(link.fromColumn) FROM \(link.from.name))")
        }
        if let link = links.first(where: { $0.from.amount != nil && $0.to.label != nil }), let amount = link.from.amount, let label = link.to.label {
            add(
                "The total \(amount.words) of \(link.from.words) for each of the \(link.to.words).",
                "SELECT \(link.to.column(label)), sum(\(amount.sql)) AS total FROM \(link.from.name) JOIN \(link.to.name) ON \(link.condition) "
                    + "GROUP BY \(link.toColumn) ORDER BY total DESC")
        }
        // A total across two joins, such as what each owner's pets have cost.
        for first in links {
            guard let amount = first.from.amount,
                let second = links.first(where: { $0.from.name == first.to.name && $0.to.name != first.from.name }), let label = second.to.label,
                // A direct link is the one to use.
                !links.contains(where: { $0.from.name == first.from.name && $0.to.name == second.to.name })
            else { continue }
            add(
                "The total \(amount.words) of \(first.from.words) for each of the \(second.to.words).",
                "SELECT \(second.to.column(label)), sum(\(amount.sql)) AS total FROM \(first.from.name) "
                    + "JOIN \(first.to.name) ON \(first.condition) JOIN \(second.to.name) ON \(second.condition) "
                    + "GROUP BY \(second.toColumn) ORDER BY total DESC")
            break
        }
        return lines.joined(separator: "\n")
    }

    private static func quoted(_ text: String) -> String { "'" + text.replacing("'", with: "''") + "'" }
}
