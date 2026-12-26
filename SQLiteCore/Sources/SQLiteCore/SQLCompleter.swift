/// Where a statement's queries start and end, and what each one reads.
struct SQLOutline {
    typealias Table = SQLCompletionCatalog.Table

    /// Something in a `FROM` clause: a table, a subquery, or a table function.
    struct Source {
        /// The name that qualifies its columns: its alias, or else the table's name.
        var name: String?
        var table: Table?
        var columns: [String]
    }

    let words: [SQLWord]
    let catalog: SQLCompletionCatalog
    /// The `)` of each `(`. One that hasn't been typed is at the end.
    private var closes: [Int: Int] = [:]
    /// Those whose `)` hasn't been typed.
    private(set) var unclosed: Set<Int> = []

    init(_ words: [SQLWord], catalog: SQLCompletionCatalog) {
        self.words = words
        self.catalog = catalog
        var open: [Int] = []
        for (index, word) in words.enumerated() {
            if word.isSymbol("(") { open.append(index) }
            if word.isSymbol(")"), let start = open.popLast() { closes[start] = index }
        }
        for start in open { closes[start] = words.count }
        unclosed = Set(open)
    }

    /// The first word of each piece of `range`, taking parentheses as one piece.
    func pieces(_ range: Range<Int>) -> [Int] {
        var result: [Int] = []
        var index = range.lowerBound
        while index < range.upperBound {
            result.append(index)
            index = (closes[index] ?? index) + 1
        }
        return result
    }

    /// The parentheses around `index`, outermost first.
    func parentheses(around index: Int) -> [Int] {
        closes.filter { $0.key < index && $0.value >= index }.map(\.key).sorted()
    }

    /// What's between a parenthesis and its end.
    func contents(of open: Int) -> Range<Int> { open + 1..<max(closes[open] ?? words.count, open + 1) }

    func isQuery(_ range: Range<Int>) -> Bool {
        !range.isEmpty && ["SELECT", "WITH", "VALUES"].contains(words.keyword(at: range.lowerBound))
    }

    /// The `SELECT` around `index`, of those that `UNION` and the like join in `range`.
    func select(around index: Int, in range: Range<Int>) -> Range<Int> {
        let joints = pieces(range).filter { ["UNION", "INTERSECT", "EXCEPT"].contains(words.keyword(at: $0)) }
        let start = joints.last { $0 < index }.map { $0 + 1 } ?? range.lowerBound
        return start..<max(joints.first { $0 >= index } ?? range.upperBound, start)
    }

    // MARK: Sources

    /// What the `SELECT` in `range` reads.
    func sources(of select: Range<Int>, with tables: [Table], depth: Int = 0) -> [Source] {
        let pieces = pieces(select)
        guard let from = pieces.first(where: { words.keyword(at: $0) == "FROM" && !words.isDistinctFrom($0) }) else { return [] }
        let end = pieces.first { $0 > from && Self.clausesAfterFrom.contains(words.keyword(at: $0) ?? "") }
        return sources(in: from..<(end ?? select.upperBound), with: tables, depth: depth)
    }

    private static let clausesAfterFrom: Set<String> = ["WHERE", "GROUP", "HAVING", "WINDOW", "ORDER", "LIMIT"]

    /// `range` starts with the `FROM` or `(` before the first one.
    private func sources(in range: Range<Int>, with tables: [Table], depth: Int) -> [Source] {
        var result: [Source] = []
        var index = range.lowerBound
        /// Just past the last source, for the alias after it.
        func readAlias() -> String? {
            if words.keyword(at: index) == "AS" { index += 1 }
            guard index < range.upperBound, let alias = words[index].name else { return nil }
            index += 1
            return alias
        }
        while index < range.upperBound {
            let word = words[index]
            let startsSource = index == range.lowerBound || word.keyword == "JOIN" || word.isSymbol(",")
            guard startsSource else {
                index = (closes[index] ?? index) + 1
                continue
            }
            index += 1
            guard index < range.upperBound else { break }
            if words[index].isSymbol("(") {
                let open = index
                let contents = contents(of: open)
                index = min(contents.upperBound + 1, range.upperBound)
                if isQuery(contents) {
                    let columns = columns(of: contents, with: tables, depth: depth + 1)
                    result.append(Source(name: readAlias(), columns: columns))
                } else {
                    result += sources(in: open..<contents.upperBound, with: tables, depth: depth)
                }
            } else if var name = words[index].name {
                index += 1
                if index + 1 < range.upperBound, words[index].isSymbol("."), let table = words[index + 1].name {
                    name = table
                    index += 2
                }
                if index < range.upperBound, words[index].isSymbol("(") {
                    index = min(contents(of: index).upperBound + 1, range.upperBound)
                    let columns = SQLCompletionCatalog.tableFunctions[name.lowercased()] ?? []
                    result.append(Source(name: readAlias() ?? name, columns: columns))
                } else {
                    let table = tables.last { $0.name.isSameSQLName(as: name) } ?? catalog.table(named: name)
                    result.append(Source(name: readAlias() ?? name, table: table, columns: table?.columns ?? []))
                }
            }
        }
        return result
    }

    /// The tables a `WITH` at the start of `range` defines, after `outer` ones.
    func withTables(of range: Range<Int>, outer: [Table] = [], depth: Int = 0) -> [Table] {
        var tables = outer
        guard words.keyword(at: range.lowerBound) == "WITH" else { return tables }
        var index = range.lowerBound + 1
        if words.keyword(at: index) == "RECURSIVE" { index += 1 }
        while index < range.upperBound, let name = words[index].name {
            index += 1
            var columns: [String]?
            if index < range.upperBound, words[index].isSymbol("(") {
                columns = words[contents(of: index)].compactMap(\.name)
                index = contents(of: index).upperBound + 1
            }
            while ["AS", "NOT", "MATERIALIZED"].contains(words.keyword(at: index)) { index += 1 }
            guard index < range.upperBound, words[index].isSymbol("(") else { break }
            let body = contents(of: index)
            let table = Table(
                name: name, columns: columns ?? self.columns(of: body, with: tables, depth: depth + 1), primaryKey: [], foreignKeys: [])
            tables.append(table)
            index = body.upperBound + 1
            guard index < range.upperBound, words[index].isSymbol(",") else { break }
            index += 1
        }
        return tables
    }

    /// The names of the columns that the query in `range` returns, as far as its text says.
    private func columns(of range: Range<Int>, with outer: [Table], depth: Int) -> [String] {
        guard depth < 8 else { return [] }
        let tables = withTables(of: range, outer: outer, depth: depth)
        guard let first = pieces(range).first(where: { words.keyword(at: $0) == "SELECT" }) else { return [] }
        let select = select(around: first, in: range)
        let list = first + 1..<(pieces(first..<select.upperBound).first { words.keyword(at: $0) == "FROM" && !words.isDistinctFrom($0) } ?? select.upperBound)
        let sources = sources(of: first..<select.upperBound, with: tables, depth: depth)
        let commas = pieces(list).filter { words[$0].isSymbol(",") }
        var result: [String] = []
        for (start, end) in zip([list.lowerBound] + commas.map { $0 + 1 }, commas + [list.upperBound]) where start < end {
            let last = words[end - 1]
            if last.isSymbol("*") {
                let qualifier = end - start >= 3 && words[end - 2].isSymbol(".") ? words[end - 3].name : nil
                result += sources.filter { qualifier == nil || $0.name.map { $0.isSameSQLName(as: qualifier ?? "") } == true }.flatMap(\.columns)
            } else if let name = last.name, end - start == 1 || !words[end - 2].isOperator {
                result.append(name)
            }
        }
        return result
    }
}

extension SQLWord {
    /// Whether an operand comes after this, as after `+` but not after the `.` of `books.title`.
    fileprivate var isOperator: Bool { token.kind == .symbol && ![".", ")"].contains(text) }
}

/// Chooses what fits at a cursor.
struct SQLCompleter {
    private struct Candidate {
        var kind: SQLCompletion.Kind
        var label: String
        var text: String
        /// What typing has to match, if not the label.
        var matches: [String] = []
        var addsSpace = true
        /// Whether it goes right after the word before it, as a comma does.
        var isTight = false
    }

    private let position: SQLCursor
    private let style: SQLCompletionCatalog.Style
    private let catalog: SQLCompletionCatalog
    private let outline: SQLOutline
    /// The part of the statement at the cursor's level: all of it, or what's in the parentheses.
    private let level: Range<Int>
    /// The `(` around the cursor.
    private let open: Int?
    /// The last clause keyword before the cursor at its level.
    private let clause: String?
    private let usesLowercase: Bool

    private var words: [SQLWord] { position.words }
    private var index: Int { position.index }

    init(catalog: SQLCompletionCatalog, position: SQLCursor, style: SQLCompletionCatalog.Style) {
        self.catalog = catalog
        self.position = position
        self.style = style
        outline = SQLOutline(position.words, catalog: catalog)
        open = outline.parentheses(around: position.index).last
        level = open.map(outline.contents) ?? 0..<position.words.count
        let outline = outline
        let words = position.words
        clause = outline.pieces(level.lowerBound..<position.index)
            .last { Self.clauses.contains(words.keyword(at: $0) ?? "") && !words.isDistinctFrom($0) }.flatMap { words[$0].keyword }
        // Follows how the statement is written, and before that, how this word is.
        let keyword = words[..<position.index].last { $0.keyword != nil }?.text ?? words[position.index...].first { $0.keyword != nil }?.text
        let sample = keyword.map(String.init) ?? position.partial
        usesLowercase = !sample.isEmpty && sample == sample.lowercased()
    }

    private static let clauses: Set<String> = [
        "WITH", "SELECT", "VALUES", "FROM", "JOIN", "ON", "USING", "WHERE", "GROUP", "HAVING", "WINDOW", "ORDER", "LIMIT", "PARTITION",
        "UNION", "INTERSECT", "EXCEPT",
    ]

    func completions() -> [SQLCompletion] {
        if position.isInString { return style == .taps ? [completion(symbol("'"))] : [] }
        let typed = position.partial.lowercased()
        var candidates = candidates()
        if style == .menu { candidates.removeAll { $0.kind == .symbol } }
        if position.isQuoted { candidates.removeAll { ![.column, .table, .source].contains($0.kind) } }
        guard !typed.isEmpty else { return unique(candidates).map(completion) }

        candidates.removeAll { $0.kind == .symbol }
        var ranked: [[Candidate]] = [[], [], []]
        for candidate in candidates {
            if let rank = rank(candidate, typed: typed) { ranked[rank].append(candidate) }
        }
        if ranked.allSatisfy(\.isEmpty), expectsOperand {
            for candidate in anything() {
                if let rank = rank(candidate, typed: typed) { ranked[rank].append(candidate) }
            }
        }
        let isTyped = { (candidate: Candidate) in (candidate.matches.first ?? candidate.label).lowercased() == typed }
        let isComplete = ranked[0].contains(where: isTyped) || namesSource
        // The Mac's menu puts its first item in the text while it's open, so a word that's complete
        // stays first, unless there's nothing else.
        let typedWord = style == .menu && ranked.joined().count > 1 ? ranked[0].filter(isTyped) : []
        ranked[0] = typedWord + ranked[0].filter { !isTyped($0) }
        let next: [SQLCompletion] =
            if style == .taps, isComplete, let after = position.afterWord {
                SQLCompleter(catalog: catalog, position: after, style: style).completions()
            } else {
                []
            }
        return unique(ranked[0]).map(completion) + next + unique(ranked[1] + ranked[2]).map(completion)
    }

    /// 0 when it starts with what's typed, 1 when one of its words does, 2 when it has it anywhere.
    private func rank(_ candidate: Candidate, typed: String) -> Int? {
        let names = candidate.matches.isEmpty ? [candidate.label] : candidate.matches
        if names.contains(where: { $0.lowercased().hasPrefix(typed) }) { return 0 }
        guard candidate.kind != .keyword else { return nil }
        for name in names {
            for range in name.lowercased().ranges(of: typed) {
                let offset = name.lowercased().distance(from: name.lowercased().startIndex, to: range.lowerBound)
                let start = name.index(name.startIndex, offsetBy: offset)
                let before = name[name.index(before: start)]
                if !before.isLetter || (before.isLowercase && name[start].isUppercase) { return 1 }
            }
        }
        return typed.count > 1 && names.contains { $0.lowercased().contains(typed) } ? 2 : nil
    }

    private func unique(_ candidates: [Candidate]) -> [Candidate] {
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.text.lowercased()).inserted }
    }

    private func completion(_ candidate: Candidate) -> SQLCompletion {
        var text = candidate.text
        var replacing = position.replacing
        if candidate.isTight {
            replacing = position.spaceStart..<replacing.upperBound
        } else if !position.followsSpace, position.partial.isEmpty, !position.isQuoted, !position.isInString, index > 0,
            !words[index - 1].isSymbol("("), !words[index - 1].isSymbol(".")
        {
            text = " " + text
        }
        if style == .taps, candidate.addsSpace, !position.precedesSpace { text += " " }
        return SQLCompletion(kind: candidate.kind, label: candidate.label, text: text, replacing: replacing)
    }

    // MARK: What fits

    /// Whether the word at the cursor is a value or a table, rather than what follows one.
    private var expectsOperand: Bool { !words.followsOperand(index) && words.keyword(at: index - 1) != "AS" }

    /// Whether the word at the cursor can only be a new name for a source.
    private var namesSource: Bool {
        ["FROM", "JOIN"].contains(clause) && position.partialWord?.token.kind == .name
            && (words.followsOperand(index) || words.keyword(at: index - 1) == "AS")
    }

    private func candidates() -> [Candidate] {
        guard index > level.lowerBound else { return atStart() }
        let previous = words[index - 1]
        if previous.isSymbol(".") { return qualified() }
        if words.followsOperand(index) { return afterOperand() }
        guard let keyword = previous.keyword else {
            guard previous.isSymbol(",") else { return expression(isValue: true) }
            switch clause {
            case "FROM", "JOIN": return sources()
            case "WITH": return []
            default: return expression()
            }
        }
        switch keyword {
        case "SELECT": return [star] + expression() + keywords("DISTINCT")
        case "ALL" where words.keyword(at: index - 2) == "UNION": return keywords("SELECT", "VALUES")
        case "DISTINCT" where open.map { index == $0 + 2 } != true: return [star] + expression()
        case "FROM" where words.isDistinctFrom(index - 1): return expression(isValue: true)
        case "FROM": return sources()
        case "JOIN": return joins(startingWith: "") + sources()
        case "ON": return conditions() + expression()
        case "IS": return keywords("NULL", "NOT NULL", "DISTINCT FROM", "NOT DISTINCT FROM")
        case "NOT" where words.keyword(at: index - 2) == "IS": return keywords("NULL", "DISTINCT FROM")
        case "NOT" where words.followsOperand(index - 1): return keywords("NULL", "LIKE", "IN", "BETWEEN", "GLOB")
        case "IN", "EXISTS", "USING", "VALUES": return [parenthesis]
        case "GROUP", "ORDER", "PARTITION": return keywords("BY")
        case "LEFT", "RIGHT", "FULL": return keywords("JOIN", "OUTER JOIN")
        case "INNER", "CROSS", "NATURAL", "OUTER": return keywords("JOIN")
        case "UNION": return keywords("ALL", "SELECT")
        case "INTERSECT", "EXCEPT": return keywords("SELECT")
        case "EXPLAIN": return keywords("QUERY PLAN", "SELECT")
        case "PLAN": return keywords("SELECT", "WITH")
        case "AS" where clause == "WITH": return [parenthesis]
        case "OVER", "FILTER": return [parenthesis]
        case "AS", "WITH", "RECURSIVE", "LIMIT", "OFFSET", "COLLATE", "NULLS", "WINDOW": return []
        case "LIKE", "GLOB", "REGEXP", "MATCH", "ESCAPE": return [quote] + expression()
        default: return expression()
        }
    }

    private func atStart() -> [Candidate] {
        guard let open else { return keywords("SELECT", "WITH", "EXPLAIN", "PRAGMA", "VALUES") }
        let before = words.keyword(at: open - 1)
        switch before {
        case "AS", "MATERIALIZED", "EXISTS": return keywords("SELECT", "WITH", "VALUES")
        case "FROM", "JOIN": return keywords("SELECT") + sources()
        case "IN": return keywords("SELECT") + [quote] + expression()
        case "OVER": return keywords("PARTITION BY", "ORDER BY")
        case "FILTER": return keywords("WHERE")
        case "USING": return sharedColumns()
        default:
            let function = open > 0 ? words[open - 1].name?.lowercased() : nil
            return (function == "count" ? [star] : []) + expression() + keywords("DISTINCT", "SELECT")
        }
    }

    /// After `books.`.
    private func qualified() -> [Candidate] {
        guard index > 1, let qualifier = words[index - 2].name else { return [] }
        if let source = visibleSources.joined().first(where: { $0.name?.isSameSQLName(as: qualifier) == true }) {
            return source.columns.map { column($0) }
        }
        if let table = catalog.table(named: qualifier) { return table.columns.map { column($0) } }
        return ["main", "temp"].contains(qualifier.lowercased()) ? catalog.tables.map { table($0.name) } : []
    }

    private func afterOperand() -> [Candidate] {
        let pieces = outline.pieces(level.lowerBound..<index)
        // Clauses the query already has, or that come before the ones it has.
        let select = outline.select(around: index, in: level)
        let present = Set(outline.pieces(select).compactMap { words.keyword(at: $0) })
        func clauses(_ names: String...) -> [Candidate] {
            keywords(names.filter { !present.contains(String($0.prefix { $0 != " " })) })
        }
        let compounds = open == nil || outline.isQuery(level) ? keywords("UNION ALL", "UNION", "INTERSECT", "EXCEPT") : []
        let ends = open.map { outline.unclosed.contains($0) ? [close] : [] } ?? []
        let last = words.keyword(at: index - 1)

        if let part = openCase(pieces) {
            let branches =
                part == "WHEN" ? keywords("THEN") : part == "THEN" ? keywords("WHEN", "ELSE", "END") : part == "ELSE" ? keywords("END") : keywords("WHEN")
            return part == "WHEN" ? operators(pieces, or: branches) : branches + arithmetic
        }
        switch clause {
        case "SELECT":
            return [comma] + clauses("FROM") + keywords("AS") + ends + operatorKeywords + arithmetic
        case "FROM", "JOIN":
            let needsCondition =
                clause == "JOIN" && !["NATURAL", "CROSS"].contains(words.keyword(at: (pieces.last { words.keyword(at: $0) == "JOIN" } ?? 1) - 1))
            let joins = needsCondition ? keywords("ON", "USING") : joins(startingWith: "JOIN ")
            return (needsCondition ? joins + clauses("WHERE") : clauses("WHERE") + joins) + keywords("JOIN", "LEFT JOIN")
                + clauses("ORDER BY", "GROUP BY", "LIMIT") + [comma] + ends
                + keywords("AS") + compounds
        case "ON", "USING", "WHERE", "HAVING":
            let isJoin = clause == "ON" || clause == "USING"
            let next =
                ends + (isJoin ? clauses("WHERE") + joins(startingWith: "JOIN ") : []) + keywords("AND", "OR") + clauses("GROUP BY", "ORDER BY", "LIMIT")
                + (isJoin ? keywords("JOIN", "LEFT JOIN") : []) + compounds
            return clause == "USING" ? next : operators(pieces, or: next)
        case "GROUP": return [comma] + clauses("HAVING", "ORDER BY", "LIMIT") + ends + compounds
        case "ORDER":
            let direction = ["ASC", "DESC"].contains(last) ? keywords("NULLS LAST", "NULLS FIRST") : keywords("DESC", "ASC")
            return
                (["ASC", "DESC", "LAST", "FIRST"].contains(last)
                ? [comma] + clauses("LIMIT") + ends + (last == "LAST" || last == "FIRST" ? [] : direction)
                : direction + [comma] + clauses("LIMIT") + ends)
        case "PARTITION": return [comma] + keywords("ORDER BY") + ends
        case "LIMIT": return keywords("OFFSET") + ends
        case "WITH":
            return words[index - 1].isSymbol(")") && words.keyword(at: index - 1) == nil
                && pieces.last.map { ["AS", "MATERIALIZED"].contains(words.keyword(at: $0 - 1)) } == true
                ? keywords("SELECT") + [comma] : keywords("AS")
        case "VALUES": return [comma] + ends
        default:
            let isCast = open.map { words.keyword(at: $0 - 1) == "CAST" } == true
            let isWindowed = open == nil && words[index - 1].isSymbol(")")
            return (isCast ? keywords("AS") : []) + ends + (isCast ? [] : [comma]) + (isWindowed ? keywords("OVER") : []) + operatorKeywords + arithmetic
                + keywords("ORDER BY")
        }
    }

    /// The last of `CASE`, `WHEN`, `THEN` and `ELSE`, in a `CASE` that hasn't ended.
    private func openCase(_ pieces: [Int]) -> String? {
        var open: [String] = []
        for piece in pieces {
            switch words.keyword(at: piece) {
            case "CASE": open.append("CASE")
            case "END": _ = open.popLast()
            case let keyword? where ["WHEN", "THEN", "ELSE"].contains(keyword) && !open.isEmpty: open[open.count - 1] = keyword
            default: break
            }
        }
        return open.last
    }

    /// Comparisons first if the condition at the cursor doesn't have one yet, otherwise `next` first.
    private func operators(_ pieces: [Int], or next: [Candidate]) -> [Candidate] {
        var isCompared = false
        var isBetween = false
        for piece in pieces {
            switch words.keyword(at: piece) {
            case "AND" where isBetween: isBetween = false
            case "AND", "OR", "ON", "WHERE", "HAVING", "WHEN": isCompared = false
            case "BETWEEN": (isCompared, isBetween) = (true, true)
            case "LIKE", "GLOB", "REGEXP", "MATCH", "IN", "IS", "ISNULL", "NOTNULL", "EXISTS": isCompared = true
            default:
                let symbols: Set<Substring> = ["=", "==", "<", ">", "<=", ">=", "<>", "!="]
                if words[piece].token.kind == .symbol, symbols.contains(words[piece].text) { isCompared = true }
            }
        }
        if isBetween { return keywords("AND") }
        let comparisons = ["=", ">", "<", ">=", "<=", "!="].map { symbol($0, isWord: true) } + operatorKeywords
        return isCompared ? next + arithmetic : comparisons + next
    }

    // MARK: Names

    /// What the queries around the cursor read, the innermost first.
    private var visibleSources: [[SQLOutline.Source]] {
        var tables: [SQLOutline.Table] = []
        var result: [[SQLOutline.Source]] = []
        for range in [0..<words.count] + outline.parentheses(around: index).map(outline.contents) {
            guard range.lowerBound == 0 || outline.isQuery(range) else { continue }
            tables = outline.withTables(of: range, outer: tables)
            result.append(outline.sources(of: outline.select(around: index, in: range), with: tables))
        }
        return result.reversed()
    }

    private func expression(isValue: Bool = false) -> [Candidate] {
        let sources = visibleSources
        let inner = sources.first { !$0.isEmpty } ?? []
        var columns: [Candidate] = []
        for source in inner {
            for name in source.columns {
                let isShared = inner.count { $0.columns.contains { $0.isSameSQLName(as: name) } } > 1
                columns.append(isShared ? column(name, of: source.name) : column(name))
            }
        }
        for source in sources.drop(while: \.isEmpty).dropFirst().joined() {
            columns += source.columns.map { column($0, of: source.name) }
        }
        // Before there's a FROM, any column could be the one.
        let others = inner.isEmpty ? catalog.tables.flatMap(\.columns).map { column($0) } : []
        if !position.partial.isEmpty { columns += others }
        let all = sources.joined()
        let names = all.count > 1 || !position.partial.isEmpty ? all.compactMap(\.name).map(source) : []
        let functions = SQLCompletionCatalog.functions.prefix(position.partial.isEmpty ? 6 : .max).map(function)
        return (isValue ? [quote] : []) + columns + names + functions + keywords("CASE", "NOT", "NULL", "EXISTS") + [cast]
            + (position.partial.isEmpty ? others : [])
    }

    /// Tables, views and what `WITH` defines.
    private func sources() -> [Candidate] {
        var tables: [SQLOutline.Table] = []
        for range in [0..<words.count] + outline.parentheses(around: index).map(outline.contents) where outline.isQuery(range) {
            tables = outline.withTables(of: range, outer: tables)
        }
        let functions = position.partial.isEmpty ? [] : SQLCompletionCatalog.tableFunctions.keys.sorted().map(function)
        return tables.map { table($0.name) } + catalog.tables.map { table($0.name) } + functions
    }

    /// Every name, for a word that fits nowhere it's known to.
    private func anything() -> [Candidate] {
        catalog.tables.map { table($0.name) } + catalog.tables.flatMap(\.columns).map { column($0) }
            + SQLCompletionCatalog.functions.map(function) + keywords(SQLToken.keywords.sorted())
    }

    // MARK: Joins

    /// Joins with the tables that foreign keys link to those the query reads.
    private func joins(startingWith start: String) -> [Candidate] {
        // After JOIN, the table being typed isn't one to join with yet.
        let sources = visibleSources.first ?? []
        var result: [Candidate] = []
        func add(_ table: SQLOutline.Table, _ key: ForeignKeyInfo, _ condition: String) {
            guard !sources.contains(where: { $0.table?.name == table.name }) else { return }
            let name = SQLCompletionCatalog.identifier(table.name)
            let text = "\(cased(start))\(name) \(cased("ON")) \(condition)"
            // The whole join would fill the bar. Two with the same table differ by their columns.
            var label = style == .menu ? text : cased(start) + name
            if result.contains(where: { $0.label == label }) { label += " · " + key.originColumns.joined(separator: ", ") }
            result.append(Candidate(kind: .join, label: label, text: text, matches: start.isEmpty ? [table.name] : [start + table.name, table.name]))
        }
        for source in sources {
            guard let name = source.name, let table = source.table else { continue }
            for key in table.foreignKeys {
                guard let destination = catalog.table(named: key.destinationTable) else { continue }
                add(destination, key, condition(key, from: name, to: destination.name))
            }
            for other in catalog.tables {
                for key in other.foreignKeys where key.destinationTable.isSameSQLName(as: table.name) {
                    add(other, key, condition(key, from: other.name, to: name, writesOriginFirst: true))
                }
            }
        }
        return result
    }

    /// Conditions for the last table joined, from the foreign keys between it and the others.
    private func conditions() -> [Candidate] {
        let sources = (visibleSources.first ?? []).filter { $0.name != nil && $0.table != nil }
        // The one before the cursor's ON, by counting the sources up to there.
        let count = outline.sources(of: outline.select(around: index, in: level).lowerBound..<index, with: []).count
        guard count > 1, count <= sources.count, let joined = sources[count - 1].name, let table = sources[count - 1].table else { return [] }
        var result: [String] = []
        for other in sources[..<(count - 1)] {
            guard let name = other.name, let otherTable = other.table else { continue }
            for key in table.foreignKeys where key.destinationTable.isSameSQLName(as: otherTable.name) {
                result.append(condition(key, from: joined, to: name, writesOriginFirst: true))
            }
            for key in otherTable.foreignKeys where key.destinationTable.isSameSQLName(as: table.name) {
                result.append(condition(key, from: name, to: joined))
            }
        }
        return result.map { Candidate(kind: .join, label: $0, text: $0) }
    }

    private func condition(_ key: ForeignKeyInfo, from origin: String, to destination: String, writesOriginFirst: Bool = false) -> String {
        let primaryKey = catalog.table(named: key.destinationTable)?.primaryKey ?? []
        return key.originColumns.enumerated().map { index, column in
            let target =
                (key.destinationColumns.indices.contains(index) ? key.destinationColumns[index] : nil)
                ?? (primaryKey.indices.contains(index) ? primaryKey[index] : "rowid")
            let from = SQLCompletionCatalog.identifier(origin) + "." + SQLCompletionCatalog.identifier(column)
            let to = SQLCompletionCatalog.identifier(destination) + "." + SQLCompletionCatalog.identifier(target)
            return writesOriginFirst ? "\(from) = \(to)" : "\(to) = \(from)"
        }.joined(separator: " \(cased("AND")) ")
    }

    /// Columns that the last two tables both have, for `USING`.
    private func sharedColumns() -> [Candidate] {
        guard let last = visibleSources.first?.last else { return [] }
        let others = (visibleSources.first ?? []).dropLast().flatMap(\.columns)
        return last.columns.filter { name in others.contains { $0.isSameSQLName(as: name) } }.map { column($0) }
    }

    // MARK: Candidates

    private func cased(_ keyword: String) -> String { usesLowercase ? keyword.lowercased() : keyword }

    private func quoted(_ name: String) -> String { position.isQuoted ? name.sqlIdentifier : SQLCompletionCatalog.identifier(name) }

    private func column(_ name: String, of source: String? = nil) -> Candidate {
        guard let source, !position.isQuoted else { return Candidate(kind: .column, label: name, text: quoted(name)) }
        let text = SQLCompletionCatalog.identifier(source) + "." + quoted(name)
        return Candidate(kind: .column, label: text, text: text, matches: [name, text])
    }

    private func table(_ name: String) -> Candidate { Candidate(kind: .table, label: name, text: quoted(name)) }

    private func source(_ name: String) -> Candidate {
        Candidate(kind: .source, label: name + ".", text: quoted(name) + ".", matches: [name], addsSpace: false)
    }

    private func function(_ name: String) -> Candidate {
        let hasParenthesis = index < words.count && words[index].isSymbol("(")
        return Candidate(kind: .function, label: name, text: hasParenthesis ? name : name + "(", addsSpace: false)
    }

    private func keywords(_ names: String...) -> [Candidate] { keywords(names) }

    private func keywords(_ names: [String]) -> [Candidate] {
        names.map { Candidate(kind: .keyword, label: cased($0), text: cased($0)) }
    }

    /// Operators that are words.
    private var operatorKeywords: [Candidate] { keywords("LIKE", "IN", "IS NULL", "IS NOT NULL", "BETWEEN", "NOT LIKE", "NOT IN", "GLOB") }

    /// Symbols are only for taps. A keyboard has them.
    private func symbol(_ text: String, isWord: Bool = false) -> Candidate {
        Candidate(kind: .symbol, label: text, text: text, addsSpace: isWord || text == "'" && position.isInString)
    }

    private var star: Candidate { Candidate(kind: .symbol, label: "*", text: "*") }
    private var comma: Candidate { Candidate(kind: .symbol, label: ",", text: ",", isTight: true) }
    private var close: Candidate { Candidate(kind: .symbol, label: ")", text: ")", isTight: true) }
    private var parenthesis: Candidate { Candidate(kind: .symbol, label: "(", text: "(", addsSpace: false) }
    private var quote: Candidate { symbol("'") }
    private var cast: Candidate { Candidate(kind: .function, label: "cast", text: "cast(", addsSpace: false) }
    private var arithmetic: [Candidate] { ["+", "-", "*", "/", "||"].map { symbol($0, isWord: true) } }
}
