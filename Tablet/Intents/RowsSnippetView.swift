import SwiftUI

/// The first rows of a result, as Shortcuts and Siri show them.
struct RowsSnippetView: View {
    var result: RowsResult
    /// The statement that produced the rows, shown when Tablet wrote it.
    var sql: String?

    private static let maxColumns = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let sql {
                Text(sql)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(4)
            }
            if result.columns.isEmpty || result.rows.isEmpty {
                Text("No rows")
                    .foregroundStyle(.secondary)
            } else {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    GridRow {
                        ForEach(columns, id: \.self) { index in
                            Text(result.columns[index])
                                .fontWeight(.semibold)
                        }
                    }
                    .foregroundStyle(.secondary)
                    Divider()
                    ForEach(result.rows.indices, id: \.self) { row in
                        GridRow {
                            ForEach(columns, id: \.self) { index in
                                Text(result.rows[row][index])
                            }
                        }
                    }
                }
                .font(.caption)
                .lineLimit(1)
            }
            Text(footer)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private var columns: Range<Int> {
        0..<min(result.columns.count, Self.maxColumns)
    }

    private var footer: String {
        var parts = [
            result.rows.count < result.rowCount
                ? String(localized: "First \(result.rows.count) of \(RowsResult.rows(result.rowCount))")
                : RowsResult.rows(result.rowCount)
        ]
        let hidden = result.columns.count - columns.count
        if hidden > 0 {
            parts.append(hidden == 1 ? String(localized: "1 more column in the file") : String(localized: "\(hidden.formatted()) more columns in the file"))
        }
        return parts.joined(separator: " · ")
    }
}
