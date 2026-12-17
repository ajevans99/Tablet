public import Foundation
public import GRDB

extension SQLiteDatabase {
    /// The rows at `locators`, every column in full, in the order given. Rows that are gone
    /// are left out. For copying a selection; positions next to each other are read together.
    public func fetchValues(_ query: BrowseQuery, at locators: [RowLocator]) async throws -> [[DatabaseValue]] {
        let width = query.columns.count
        return try await read { db in
            func values(_ row: Row) -> [DatabaseValue] {
                (0..<width).map { row[$0] as DatabaseValue }
            }
            var byPosition: [Int: [DatabaseValue]] = [:]
            let positions = locators.compactMap { locator -> Int? in
                if case .position(let position) = locator { position } else { nil }
            }
            for run in Self.runs(of: positions) {
                let (sql, arguments) = query.valuesSQL(range: run)
                for (offset, row) in try Row.fetchAll(db, sql: sql, arguments: arguments).enumerated() {
                    byPosition[run.lowerBound + offset] = values(row)
                }
            }
            let byKey = try query.valuesByKeySQL().map { try db.cachedStatement(sql: $0) }
            var result: [[DatabaseValue]] = []
            result.reserveCapacity(locators.count)
            for locator in locators {
                switch locator {
                case .position(let position):
                    if let row = byPosition[position] { result.append(row) }
                case .key(let key):
                    guard let byKey, key.count == query.rowKey.columns.count else { continue }
                    if let row = try Row.fetchOne(byKey, arguments: StatementArguments(key)) {
                        result.append(values(row))
                    }
                }
            }
            return result
        }
    }

    /// Sorted, merged ranges covering `positions`.
    static func runs(of positions: [Int]) -> [Range<Int>] {
        var runs: [Range<Int>] = []
        for position in Set(positions).sorted() where position >= 0 {
            if let last = runs.last, last.upperBound == position {
                runs[runs.count - 1] = last.lowerBound..<position + 1
            } else {
                runs.append(position..<position + 1)
            }
        }
        return runs
    }

    /// Writes every row of `query` (filtered, sorted and limited as it says, every column in
    /// full) to `url` as `format`, replacing the file. Returns the number of rows written.
    ///
    /// Rows stream from one read transaction, so the file is a consistent snapshot and memory
    /// stays flat however large the table. `progress` is called with the rows written so far,
    /// about ten times a second, on a background thread. The connection is busy until the
    /// export ends, so use one from ``makeBackgroundConnection()``. If the export fails or is
    /// cancelled, the partial file is removed.
    public func export(
        _ query: BrowseQuery,
        as format: RowFormat,
        to url: URL,
        progress: @escaping @Sendable (Int) -> Void = { _ in }
    ) async throws -> Int {
        guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
            throw SQLiteCoreError.cannotWrite(url: url, underlying: "The file couldn’t be created.")
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            throw SQLiteCoreError.cannotWrite(url: url, underlying: error.localizedDescription)
        }
        do {
            let count = try await read { db in
                let writer = RowWriter(format: format, columns: query.columns)
                let flushSize = 1 << 20
                var buffer: [UInt8] = []
                buffer.reserveCapacity(flushSize + 64 * 1024)
                func flush() throws {
                    do {
                        try handle.write(contentsOf: buffer)
                    } catch {
                        throw SQLiteCoreError.cannotWrite(url: url, underlying: error.localizedDescription)
                    }
                    buffer.removeAll(keepingCapacity: true)
                }
                writer.appendStart(to: &buffer)
                let (sql, arguments) = query.valuesSQL()
                let cursor = try Row.fetchCursor(db, sql: sql, arguments: arguments)
                let width = query.columns.count
                let clock = ContinuousClock()
                var lastReport = clock.now
                var values: [DatabaseValue] = []
                values.reserveCapacity(width)
                var count = 0
                while let row = try cursor.next() {
                    values.removeAll(keepingCapacity: true)
                    for column in 0..<width { values.append(row[column]) }
                    writer.appendRow(values, index: count, to: &buffer)
                    count += 1
                    if buffer.count >= flushSize { try flush() }
                    if count & 1023 == 0, clock.now - lastReport >= .milliseconds(100) {
                        progress(count)
                        lastReport = clock.now
                    }
                }
                writer.appendEnd(rowCount: count, to: &buffer)
                try flush()
                progress(count)
                return count
            }
            try handle.close()
            return count
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
            if error is CancellationError || error is SQLiteCoreError { throw error }
            throw SQLiteCoreError.cannotWrite(url: url, underlying: error.localizedDescription)
        }
    }
}
