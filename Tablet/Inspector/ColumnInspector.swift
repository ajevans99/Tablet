import Charts
import SQLiteCore
import SwiftUI

/// Statistics of the focused cell's column, over the rows the grid's filters match.
struct ColumnInspector: View {
    var session: DatabaseSession
    /// The column last focused in a grid. Sorting or filtering clears the grid's focus, and the
    /// statistics should follow the new rows rather than disappear.
    @State private var remembered: Remembered?

    private struct Remembered: Equatable {
        var grid: ObjectIdentifier
        var column: String
    }

    var body: some View {
        let grid = session.grid
        let focused = grid.flatMap { grid in
            grid.focus.flatMap { grid.columns.indices.contains($0.column) ? grid.columns[$0.column] : nil }
        }
        let column =
            focused
            ?? grid.flatMap { grid in
                remembered.flatMap { remembered in
                    remembered.grid == ObjectIdentifier(grid) ? grid.columns.first { $0.name == remembered.column } : nil
                }
            }
        Group {
            if let grid, let column {
                ColumnStatisticsView(session: session, grid: grid, column: column)
            } else if grid?.rowCount == .exact(0) {
                ContentUnavailableView(
                    "No Rows", systemImage: "chart.bar.xaxis", description: Text("There aren’t any rows to show statistics for.")
                )
                .frame(maxHeight: .infinity)
            } else {
                ContentUnavailableView {
                    Label("No Column", systemImage: "chart.bar.xaxis")
                } description: {
                    Text("Select a cell to see statistics for its column.")
                }
                .frame(maxHeight: .infinity)
            }
        }
        .onChange(of: focused?.name, initial: true) {
            if let grid, let focused { remembered = Remembered(grid: ObjectIdentifier(grid), column: focused.name) }
        }
    }
}

private struct ColumnStatisticsView: View {
    var session: DatabaseSession
    var grid: GridModel
    var column: GridColumn
    @State private var statistics: ColumnStatistics?
    @State private var error: String?
    @State private var isLoading = false
    /// The grid and column ``statistics`` describe.
    @State private var shown: String?
    /// The grid and column Read All Rows was chosen for: every matching row rather than the
    /// first million, for that column only.
    @State private var allRowsSubject: String?

    /// The grid and column being shown, as one key.
    private var subject: String { "\(ObjectIdentifier(grid))#\(column.name)" }
    private var allRows: Bool { allRowsSubject == subject }

    private struct Load: Hashable {
        var grid: ObjectIdentifier
        var column: String
        var filters: [Filter]
        var dataVersion: Int
        var allRows: Bool
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("Column") {
                    HStack(spacing: 6) {
                        if isLoading && statistics != nil {
                            ProgressView().controlSize(.mini)
                        }
                        Text(column.title)
                            .help(column.title == column.name ? "" : column.name)
                    }
                }
                if !column.declaredType.isEmpty {
                    LabeledContent("Declared type", value: column.declaredType)
                }
            }
            if let statistics {
                summary(statistics)
                if !statistics.histogram.isEmpty {
                    Section("Distribution") {
                        histogram(statistics)
                    }
                }
                if !statistics.frequent.isEmpty {
                    Section("Most Common") {
                        ForEach(statistics.frequent, id: \.self) { frequent in
                            FrequentRow(
                                frequent: frequent, statistics: statistics,
                                filter: isWhole(frequent, in: statistics) ? { session.filter(column.name, to: frequent) } : nil)
                        }
                    }
                }
            } else if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .overlay {
            if isLoading && statistics == nil {
                ProgressView("Reading values…")
                    .controlSize(.small)
            }
        }
        .task(
            id: Load(
                grid: ObjectIdentifier(grid), column: column.name, filters: grid.spec.filters, dataVersion: session.dataVersion,
                allRows: allRows)
        ) {
            await load()
        }
    }

    private func load() async {
        // The same column read again (a refresh, a filter, Read All Rows) keeps its statistics
        // on screen until the new ones arrive; another column starts empty.
        let subject = subject
        if subject != shown {
            statistics = nil
            error = nil
            shown = subject
        }
        isLoading = true
        do {
            let result = try await session.columnStatistics(grid: grid, column: column.name, allRows: allRows)
            guard !Task.isCancelled else { return }
            statistics = result
            error = nil
        } catch {
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            statistics = nil
            self.error = error.localizedDescription
        }
        isLoading = false
    }

    @ViewBuilder private func summary(_ statistics: ColumnStatistics) -> some View {
        Section {
            LabeledContent("Rows") {
                if statistics.isComplete {
                    Text(statistics.rows.formatted())
                } else {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("First \(statistics.rows.formatted())")
                        Button("Read All Rows") { allRowsSubject = subject }
                            .controlSize(.small)
                            .disabled(isLoading)
                            .help("Read every matching row, which can take a while in a large table")
                    }
                }
            }
            LabeledContent("NULL", value: share(statistics.nulls, of: statistics.rows))
            LabeledContent("Distinct", value: statistics.distinct.formatted())
            let storageClasses = StorageClass.allCases.filter { statistics.storageClasses[$0] != nil }
            if storageClasses.count == 1, let storageClass = storageClasses.first {
                LabeledContent("Stored as", value: storageClass.rawValue)
            } else if !storageClasses.isEmpty {
                LabeledContent("Stored as") {
                    VStack(alignment: .trailing, spacing: 2) {
                        ForEach(storageClasses, id: \.self) { storageClass in
                            Text("\(storageClass.rawValue) \(share(statistics.storageClasses[storageClass] ?? 0, of: statistics.rows - statistics.nulls))")
                        }
                    }
                    .monospacedDigit()
                }
            }
            if let minimum = statistics.minimum {
                LabeledContent("Minimum") { ValueText(text: minimum.plainText) }
            }
            if let maximum = statistics.maximum {
                LabeledContent("Maximum") { ValueText(text: maximum.plainText) }
            }
            if let mean = statistics.mean, statistics.numbers > 1 {
                LabeledContent("Mean", value: mean.formatted(.number.precision(.significantDigits(1...6))))
            }
            if let shortest = statistics.shortest, let longest = statistics.longest, let average = statistics.averageLength {
                LabeledContent("Length") {
                    Text(
                        shortest == longest
                            ? shortest.formatted()
                            : "\(shortest.formatted())–\(longest.formatted()), average \(average.formatted(.number.precision(.fractionLength(0...1))))"
                    )
                    .monospacedDigit()
                }
                .help("Characters of text, bytes of BLOBs")
            }
        }
    }

    private func histogram(_ statistics: ColumnStatistics) -> some View {
        let integers = statistics.histogram.allSatisfy { $0.lower == $0.upper }
        // A bar per value for integers, else per range, each from zero up to its count.
        return Chart(statistics.histogram, id: \.lower) { bin in
            RectangleMark(
                xStart: .value("From", integers ? bin.lower - 0.42 : bin.lower),
                xEnd: .value("To", integers ? bin.upper + 0.42 : bin.upper),
                yStart: .value("Rows", 0),
                yEnd: .value("Rows", bin.count)
            )
            .foregroundStyle(.tint)
        }
        .chartXScale(domain: (statistics.histogram.first?.lower ?? 0) - (integers ? 0.5 : 0)...(statistics.histogram.last?.upper ?? 0) + (integers ? 0.5 : 0))
        .chartYAxis {
            AxisMarks(position: .leading) { _ in
                AxisGridLine()
                AxisValueLabel()
            }
        }
        .frame(height: 140)
        .accessibilityLabel("Histogram of \(statistics.numbers.formatted()) numbers")
    }

    private func share(_ count: Int, of total: Int) -> String {
        guard total > 0, count > 0 else { return count.formatted() }
        let fraction = Double(count) / Double(total)
        return "\(count.formatted()) (\(fraction.formatted(.percent.precision(.significantDigits(1...3)))))"
    }

    /// Whether a common value was read in full, so filtering on it finds its rows.
    private func isWhole(_ frequent: ColumnStatistics.Frequent, in statistics: ColumnStatistics) -> Bool {
        switch frequent.value.storageClass {
        case .integer, .real: true
        case .text: frequent.value.plainText.unicodeScalars.count < 200
        case .blob: (statistics.longest ?? .max) < 64
        case .null: false
        }
    }
}

/// A value that's long or has several lines, shown on one line and in full when hovered.
private struct ValueText: View {
    var text: String

    var body: some View {
        Text(text)
            .lineLimit(1)
            .truncationMode(.tail)
            .monospaced()
            .help(text)
    }
}

private struct FrequentRow: View {
    var frequent: ColumnStatistics.Frequent
    var statistics: ColumnStatistics
    var filter: (() -> Void)?

    var body: some View {
        let total = max(statistics.rows - statistics.nulls, 1)
        let fraction = Double(frequent.count) / Double(total)
        HStack(spacing: 8) {
            ValueText(text: frequent.value.plainText)
            Spacer(minLength: 8)
            Text(frequent.count.formatted())
                .monospacedDigit()
                .foregroundStyle(.secondary)
            if let filter {
                Button("Filter to This Value", systemImage: "line.3.horizontal.decrease.circle", action: filter)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Show only the rows with this value")
            }
        }
        .padding(.vertical, 1)
        .background(alignment: .leading) {
            GeometryReader { proxy in
                RoundedRectangle(cornerRadius: 3)
                    .fill(.tint.opacity(0.14))
                    .frame(width: proxy.size.width * fraction)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue("\(frequent.count.formatted()) rows, \(fraction.formatted(.percent.precision(.fractionLength(0))))")
    }
}
