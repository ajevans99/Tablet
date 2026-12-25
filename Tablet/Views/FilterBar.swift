import Foundation
import Observation
import SQLiteCore
import SwiftUI

/// A filter shown as a token in the toolbar's search field.
struct FilterToken: Identifiable, Hashable {
    var id = UUID()
    var filter: Filter?
    /// Words that Apple Intelligence is turning into filters, which then replace this token.
    var phrase: String?
}

/// The filter field of a window: finished filters as tokens, plus the text being typed.
///
/// Typed text filters as you type (after a short pause); Return or a suggestion turns it into a
/// token. Text that reads as a filter (`amount > 10`, `note is null`) filters that column;
/// anything else matches rows where any column contains it.
@Observable
final class FilterBarModel {
    var text = "" {
        didSet { if text != oldValue, !isAttaching { schedule(delay: .milliseconds(250)) } }
    }
    var tokens: [FilterToken] = [] {
        didSet {
            guard tokens != oldValue, !isAttaching else { return }
            describeTokens()
            schedule(delay: .zero)
        }
    }
    private(set) var columns: [String] = []
    /// What the grid calls columns whose title isn't their name (a Core Data property's name),
    /// by column name. Typed filters may use either.
    private(set) var titles: [String: String] = [:]
    @ObservationIgnored private weak var grid: GridModel?
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private var isAttaching = false
    /// Called when typing or tokens change the grid's filters.
    @ObservationIgnored var onApply: (() -> Void)?
    /// Turns words into filters and a sort, with Apple Intelligence.
    @ObservationIgnored var describe: ((String) async throws -> FilterWriter.Result)?
    /// Called with why words couldn't be turned into filters.
    @ObservationIgnored var onFailure: ((String) -> Void)?
    @ObservationIgnored private var describing: (id: FilterToken.ID, task: Task<Void, Never>)?

    /// Shows `grid`'s filters, or an empty field when there's no grid.
    func attach(_ grid: GridModel?) {
        pending?.cancel()
        describing?.task.cancel()
        describing = nil
        isAttaching = true
        defer { isAttaching = false }
        self.grid = grid
        columns = grid?.columns.map(\.name) ?? []
        titles = Self.titles(of: grid?.columns ?? [])
        text = ""
        tokens = grid?.spec.filters.map { FilterToken(filter: $0) } ?? []
    }

    /// The filters in effect: the tokens, then whatever is typed.
    var filters: [Filter] {
        var filters = tokens.compactMap(\.filter)
        if let typed = filter(for: text) { filters.append(typed) }
        return filters
    }

    func filter(for text: String) -> Filter? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        return parse(trimmed) ?? .anyColumn(contains: trimmed)
    }

    /// Column titles that can stand for their column's name when typed: those no other column has
    /// as its title or name (ignoring case, as typing does). The rest are typed by name.
    static func titles(of columns: [GridColumn]) -> [String: String] {
        var uses: [String: Int] = [:]
        for column in columns {
            uses[column.name.lowercased(), default: 0] += 1
            if column.title.lowercased() != column.name.lowercased() { uses[column.title.lowercased(), default: 0] += 1 }
        }
        return Dictionary(
            columns.filter { $0.title != $0.name && uses[$0.title.lowercased()] == 1 }.map { ($0.name, $0.title) },
            uniquingKeysWith: { first, _ in first })
    }

    /// A filter typed with a column's name or its title, naming the column.
    private func parse(_ text: String) -> Filter? {
        let names = Dictionary(titles.map { ($0.value, $0.key) }, uniquingKeysWith: { first, _ in first })
        guard var filter = Filter(parsing: text, columns: columns + names.keys.filter { !columns.contains($0) }) else { return nil }
        if let column = filter.column, !columns.contains(column), let name = names[column] { filter.column = name }
        return filter
    }

    /// Turns the typed text into a token (Return in the field).
    func commitText() {
        guard let typed = filter(for: text) else { return }
        pending?.cancel()
        isAttaching = true
        tokens.append(FilterToken(filter: typed))
        text = ""
        isAttaching = false
        apply()
    }

    /// Starts on a token that's words, and stops when it's removed.
    private func describeTokens() {
        let token = tokens.first { $0.phrase != nil }
        guard token?.id != describing?.id else { return }
        describing?.task.cancel()
        describing = nil
        guard let token, let phrase = token.phrase, let describe else { return }
        let task = Task { [weak self] in
            do {
                let result = try await describe(phrase)
                guard !Task.isCancelled else { return }
                self?.replace(token, with: result)
            } catch {
                guard !Task.isCancelled else { return }
                self?.replace(token, with: .init())
                self?.onFailure?(IntelligenceError(error).localizedDescription)
            }
        }
        describing = (token.id, task)
    }

    private func replace(_ token: FilterToken, with result: FilterWriter.Result) {
        guard let index = tokens.firstIndex(of: token) else { return }
        describing = nil
        if let sort = result.sort { grid?.setSort(sort) }
        tokens.replaceSubrange(index...index, with: result.filters.map { FilterToken(filter: $0) })
    }

    func clear() {
        text = ""
        tokens = []
    }

    /// The typed text, if it could be a description for Apple Intelligence to turn into filters: two
    /// words or more that aren't a filter already.
    var phrase: String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains(" "), parse(trimmed) == nil, Intelligence.isAvailable else { return nil }
        return trimmed
    }

    /// Has Apple Intelligence turn the typed text into filters.
    func describeText() {
        guard let phrase else { return }
        pending?.cancel()
        tokens.append(FilterToken(phrase: phrase))
        text = ""
    }

    /// Completions for the typed text: column names while one is being typed, then filters.
    var suggestions: [Suggestion] {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return [] }
        if let parsed = parse(trimmed) {
            return [.filter(parsed), .filter(.anyColumn(contains: trimmed))]
        }
        let lowered = trimmed.lowercased()
        let labels = columns.map { titles[$0] ?? $0 }
        var result: [Suggestion] = labels.filter { $0.lowercased().hasPrefix(lowered) }.prefix(4).map { .column($0) }
        result.append(.filter(.anyColumn(contains: trimmed)))
        if let phrase { result.insert(.phrase(phrase), at: 0) }
        // More than two words are unlikely to be in one column.
        guard trimmed.split(separator: " ").count < 3 else { return result }
        result += columns.prefix(6).map { .filter(Filter(column: $0, .contains, trimmed)) }
        return result
    }

    enum Suggestion: Hashable, Identifiable {
        case column(String)
        case filter(Filter)
        case phrase(String)
        var id: Self { self }
    }

    private func schedule(delay: Duration) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
            }
            self?.apply()
        }
    }

    private func apply() {
        onApply?()
        grid?.setFilters(filters)
    }
}

extension Filter {
    /// How the filter reads in a token or the status bar, for example `score ≥ 10`.
    var displayText: String { displayText(titles: [:]) }

    /// The same, calling columns by `titles` (by column name) where they have one.
    func displayText(titles: [String: String]) -> String {
        let subject = column.map { titles[$0] ?? $0 } ?? "Any column"
        let quoted = "“\(value)”"
        // A value from the database (a followed foreign key) shows what it is: text in quotes, so
        // `“00123”` doesn't read as a number, and a BLOB as hex.
        let shown =
            switch storageClass {
            case .text?: quoted
            case .blob?: "x'\(value.prefix(16))\(value.count > 16 ? "…" : "")'"
            default: value
            }
        let predicate =
            switch comparison {
            case .contains: "contains \(quoted)"
            case .doesNotContain: "doesn’t contain \(quoted)"
            case .beginsWith: "begins with \(quoted)"
            case .endsWith: "ends with \(quoted)"
            case .equals: "= \(shown)"
            case .notEquals: "≠ \(shown)"
            case .lessThan: "< \(shown)"
            case .lessThanOrEqual: "≤ \(shown)"
            case .greaterThan: "> \(shown)"
            case .greaterThanOrEqual: "≥ \(shown)"
            case .isNull: "is NULL"
            case .isNotNull: "isn’t NULL"
            case .isEmpty: "is empty"
            case .isNotEmpty: "isn’t empty"
            }
        return "\(subject) \(predicate)"
    }
}

/// Adds the filter field to the toolbar of the view it modifies.
struct FilterField: ViewModifier {
    @Bindable var model: FilterBarModel
    var isFocused: FocusState<Bool>.Binding
    /// Off on iPhone, where the list would cover the rows as they filter.
    var showsSuggestions = true

    func body(content: Content) -> some View {
        content
            .searchable(text: $model.text, tokens: $model.tokens, placement: .toolbar, prompt: Text("Filter rows")) { token in
                if let filter = token.filter {
                    Text(filter.displayText(titles: model.titles))
                } else {
                    Label(token.phrase ?? "", systemImage: "apple.intelligence")
                }
            }
            .searchFocused(isFocused)
            .searchSuggestions {
                ForEach(showsSuggestions ? model.suggestions : []) { suggestion in
                    switch suggestion {
                    case .column(let name):
                        Label("\(name) …", systemImage: "tablecells")
                            .searchCompletion(name + " ")
                    case .phrase(let phrase):
                        Label("Filter by “\(phrase)”", systemImage: "apple.intelligence")
                            .searchCompletion(FilterToken(phrase: phrase))
                    case .filter(let filter):
                        Label(
                            filter.displayText(titles: model.titles),
                            systemImage: filter.column == nil ? "magnifyingglass" : "line.3.horizontal.decrease"
                        )
                        .searchCompletion(FilterToken(filter: filter))
                    }
                }
            }
            .onSubmit(of: .search) { model.commitText() }
    }
}

/// Offers, over the rows on iPhone, to turn the typed words into filters. Elsewhere it's the first
/// of the field's suggestions.
struct DescribedFilterButton: View {
    var model: FilterBarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let phrase = model.phrase {
                Button {
                    model.describeText()
                } label: {
                    Label("Filter by “\(phrase)”", systemImage: "apple.intelligence")
                        .lineLimit(1)
                        .padding(.horizontal, 16)
                        .frame(minHeight: 44)
                        .panelGlass(in: .capsule)
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.bottom, 36)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 12)))
            }
        }
        .animation(.snappy(duration: 0.25), value: model.phrase == nil)
    }
}
