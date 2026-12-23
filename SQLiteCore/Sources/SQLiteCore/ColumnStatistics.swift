import Foundation
public import GRDB

/// What the values of one column look like, over the rows a ``BrowseQuery`` matches.
public struct ColumnStatistics: Sendable, Hashable {
    /// A range of numbers and how many values fall in it: `lower ..< upper`, or up to and
    /// including `upper` for the last bin.
    public struct Bin: Sendable, Hashable {
        public var lower: Double
        public var upper: Double
        public var count: Int
    }

    /// A value and how many rows have it. Long text is cut to 200 characters and BLOBs to 64
    /// bytes, but counted in full.
    public struct Frequent: Sendable, Hashable {
        public var value: DatabaseValue
        public var count: Int
    }

    /// The rows read: all that match, or the first `limit` when ``isComplete`` is `false`.
    public var rows: Int
    public var isComplete: Bool
    public var nulls: Int
    /// Distinct non-NULL values, compared with the column's collating sequence.
    public var distinct: Int
    /// How many values are stored as each class; NULL isn't included.
    public var storageClasses: [StorageClass: Int]
    /// The smallest and largest values in SQLite's order (numbers, then text, then BLOBs).
    public var minimum: DatabaseValue?
    public var maximum: DatabaseValue?
    /// Over the INTEGER and REAL values.
    public var mean: Double?
    /// Characters of TEXT values and bytes of BLOBs.
    public var shortest: Int?
    public var longest: Int?
    public var averageLength: Double?
    /// The INTEGER and REAL values in up to 20 equal ranges, or one bin per integer when they
    /// span 30 or fewer. Empty when there are no numbers or they're all equal.
    public var histogram: [Bin]
    /// Up to 10 of the commonest values, commonest first; empty when every value is different.
    public var frequent: [Frequent]

    public var numbers: Int { (storageClasses[.integer] ?? 0) + (storageClasses[.real] ?? 0) }
}

extension SQLiteDatabase {
    /// Statistics of `column` over the rows `query` matches, reading at most `limit` of them
    /// (`nil` for all). Three passes over the rows; cancelling interrupts the one running.
    public func columnStatistics(_ query: BrowseQuery, column: String, limit: Int?) async throws -> ColumnStatistics {
        let (source, sourceArguments) = query.columnSQL(column, limit: limit ?? -1)
        return try await read { db in
            let with = "WITH s(v) AS (\(source))"
            // Numbers a histogram can place: not the infinities a REAL column can hold.
            let finite = "typeof(v) IN ('integer', 'real') AND v BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308"
            let summary = try Row.fetchOne(
                db,
                sql: """
                    \(with)
                    SELECT count(*) AS rows, count(v) AS values_, count(DISTINCT v) AS distinct_, min(v) AS minimum, max(v) AS maximum,
                        total(typeof(v) = 'integer') AS integers, total(typeof(v) = 'real') AS reals,
                        total(typeof(v) = 'text') AS texts, total(typeof(v) = 'blob') AS blobs,
                        min(CASE WHEN \(finite) THEN v END) AS low,
                        max(CASE WHEN \(finite) THEN v END) AS high,
                        avg(CASE WHEN typeof(v) IN ('integer', 'real') THEN v END) AS mean,
                        min(CASE WHEN typeof(v) IN ('text', 'blob') THEN length(v) END) AS shortest,
                        max(CASE WHEN typeof(v) IN ('text', 'blob') THEN length(v) END) AS longest,
                        avg(CASE WHEN typeof(v) IN ('text', 'blob') THEN length(v) END) AS average_length
                    FROM s
                    """,
                arguments: sourceArguments)
            // An aggregate without GROUP BY always returns one row.
            guard let summary else { throw SQLiteCoreError.sqlite(code: 1, message: "Column statistics returned no row.") }
            let rows: Int = summary["rows"]
            let values: Int = summary["values_"]
            let distinct: Int = summary["distinct_"]
            var classes: [StorageClass: Int] = [:]
            for (key, storageClass) in [("integers", StorageClass.integer), ("reals", .real), ("texts", .text), ("blobs", .blob)] {
                let count = Int(summary[key] as Double)
                if count > 0 { classes[storageClass] = count }
            }
            var statistics = ColumnStatistics(
                rows: rows, isComplete: limit.map { rows < $0 } ?? true, nulls: rows - values, distinct: distinct,
                storageClasses: classes, minimum: values > 0 ? summary["minimum"] : nil, maximum: values > 0 ? summary["maximum"] : nil,
                mean: summary["mean"],
                shortest: summary["shortest"], longest: summary["longest"], averageLength: summary["average_length"],
                histogram: [], frequent: [])

            // Integers spanning fewer than 30 values get a bin each, worked out exactly so values
            // near the ends of the 64-bit range don't round together; other numbers get 20 ranges.
            if (classes[.real] ?? 0) == 0, let low: Int64 = summary["low"], let high: Int64 = summary["high"],
                case (let span, let overflow) = high.subtractingReportingOverflow(low), !overflow, span > 0, span < 30
            {
                var bins = (0...Int(span)).map { ColumnStatistics.Bin(lower: Double(low + Int64($0)), upper: Double(low + Int64($0)), count: 0) }
                for row in try Row.fetchAll(
                    db,
                    sql: "\(with) SELECT v - ? AS bin, count(*) AS n FROM s WHERE typeof(v) = 'integer' GROUP BY bin",
                    arguments: sourceArguments + [low])
                {
                    if let bin: Int = row["bin"], bins.indices.contains(bin) { bins[bin].count = row["n"] }
                }
                statistics.histogram = bins
            } else if let low: Double = summary["low"], let high: Double = summary["high"], high > low, (high - low).isFinite,
                case let width = (high - low) / 20, width > 0, (1 / width).isFinite
            {
                var bins = (0..<20).map { ColumnStatistics.Bin(lower: low + Double($0) * width, upper: low + Double($0 + 1) * width, count: 0) }
                for row in try Row.fetchAll(
                    db,
                    sql: """
                        \(with)
                        SELECT min(CAST((v - ?) * ? AS INTEGER), 19) AS bin, count(*) AS n
                        FROM s WHERE \(finite) GROUP BY bin
                        """,
                    arguments: sourceArguments + [low, 1 / width])
                {
                    if let bin: Int = row["bin"], bins.indices.contains(bin) { bins[bin].count = row["n"] }
                }
                statistics.histogram = bins
            }

            if distinct < values {
                statistics.frequent = try Row.fetchAll(
                    db,
                    sql: """
                        \(with)
                        SELECT CASE typeof(v) WHEN 'text' THEN substr(v, 1, 200) WHEN 'blob' THEN substr(v, 1, 64) ELSE v END AS value,
                            count(*) AS n
                        FROM s WHERE v IS NOT NULL GROUP BY v ORDER BY n DESC, v LIMIT 10
                        """,
                    arguments: sourceArguments
                ).map { ColumnStatistics.Frequent(value: $0["value"], count: $0["n"]) }
            }
            return statistics
        }
    }
}
