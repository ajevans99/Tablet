public import CoreGraphics
import Foundation
import GRDB

/// A database's tables and the foreign keys between them, for an entity-relationship diagram.
public struct SchemaGraph: Sendable, Hashable {
    public struct Column: Sendable, Hashable {
        public var name: String
        public var type: String
        /// 1-based position in the primary key, or 0.
        public var primaryKeyPosition: Int
        public var isNotNull: Bool

        public init(name: String, type: String, primaryKeyPosition: Int = 0, isNotNull: Bool = false) {
            self.name = name
            self.type = type
            self.primaryKeyPosition = primaryKeyPosition
            self.isNotNull = isNotNull
        }
    }

    public struct Table: Sendable, Hashable, Identifiable {
        public var name: String
        public var columns: [Column]
        public var id: String { name }

        public init(name: String, columns: [Column]) {
            self.name = name
            self.columns = columns
        }
    }

    /// A foreign key from `from`'s `fromColumns` to `to`'s `toColumns`, both spelled as their
    /// tables spell them.
    public struct Edge: Sendable, Hashable, Identifiable {
        public var from: String
        public var fromColumns: [String]
        public var to: String
        public var toColumns: [String]
        /// The key's `id` in `pragma_foreign_key_list` of `from`.
        public var key: Int
        public var id: String { "\(from)#\(key)" }

        public init(from: String, fromColumns: [String], to: String, toColumns: [String], key: Int = 0) {
            self.from = from
            self.fromColumns = fromColumns
            self.to = to
            self.toColumns = toColumns
            self.key = key
        }
    }

    /// Ordinary tables of the main schema, by name; not views, virtual tables or SQLite's own.
    public var tables: [Table]
    /// Keys whose table and columns exist. A key to a missing table or column is left out.
    public var edges: [Edge]

    public init(tables: [Table], edges: [Edge]) {
        self.tables = tables
        self.edges = edges
    }
}

extension SQLiteDatabase {
    /// Every table's columns and foreign keys, in two statements however many tables there are.
    public func schemaGraph() async throws -> SchemaGraph {
        try await read { db in
            var tables: [SchemaGraph.Table] = []
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT t.name AS tbl, c.name, c.type, c."notnull", c.pk
                    FROM pragma_table_list AS t, pragma_table_info(t.name, t.schema) AS c
                    WHERE t.schema = 'main' AND t.type = 'table' AND t.name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
                    ORDER BY t.name COLLATE NOCASE, c.cid
                    """)
            {
                let table: String = row["tbl"]
                if tables.last?.name != table { tables.append(SchemaGraph.Table(name: table, columns: [])) }
                tables[tables.count - 1].columns.append(
                    SchemaGraph.Column(name: row["name"], type: row["type"], primaryKeyPosition: row["pk"], isNotNull: row["notnull"]))
            }
            let exact = Dictionary(tables.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            let folded = Dictionary(tables.map { ($0.name.sqliteFolded, $0) }, uniquingKeysWith: { first, _ in first })

            var keys: [(from: String, id: Int, to: String, fromColumns: [String], toColumns: [String?])] = []
            for row in try Row.fetchAll(
                db,
                sql: """
                    SELECT t.name AS source, f.id, f."table", f."from", f."to"
                    FROM pragma_table_list AS t, pragma_foreign_key_list(t.name, t.schema) AS f
                    WHERE t.schema = 'main' AND t.type = 'table' AND t.name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
                    ORDER BY t.name COLLATE NOCASE, f.id, f.seq
                    """)
            {
                let source: String = row["source"]
                let id: Int = row["id"]
                if keys.last?.from != source || keys.last?.id != id {
                    keys.append((source, id, row["table"], [], []))
                }
                keys[keys.count - 1].fromColumns.append(row["from"])
                keys[keys.count - 1].toColumns.append(row["to"])
            }
            if let coreData = try schemaCache.coreDataStore(db) {
                for (table, tableKeys) in coreData.foreignKeys.sorted(by: { $0.key < $1.key }) {
                    for key in tableKeys {
                        keys.append((table, key.id, key.destinationTable, key.originColumns, key.destinationColumns))
                    }
                }
            }

            var edges: [SchemaGraph.Edge] = []
            for key in keys {
                guard let destination = exact[key.to] ?? folded[key.to.sqliteFolded] else { continue }
                var primaryKey = destination.columns.filter { $0.primaryKeyPosition > 0 }
                    .sorted { $0.primaryKeyPosition < $1.primaryKeyPosition }
                    .map(\.name)
                    .makeIterator()
                var resolved: [String] = []
                for column in key.toColumns {
                    guard let name = column ?? primaryKey.next(),
                        let match = destination.columns.first(where: { $0.name == name })
                            ?? destination.columns.first(where: { $0.name.isSameSQLName(as: name) })
                    else { break }
                    resolved.append(match.name)
                }
                guard resolved.count == key.fromColumns.count else { continue }
                edges.append(
                    SchemaGraph.Edge(from: key.from, fromColumns: key.fromColumns, to: destination.name, toColumns: resolved, key: key.id))
            }
            return SchemaGraph(tables: tables, edges: edges)
        }
    }
}

// MARK: - Layout

/// Where each table of a ``SchemaGraph`` goes in a diagram, in columns from left to right: a
/// table is placed to the right of the tables it refers to, so keys point left. Tables that
/// are connected are laid out together, largest group first, one group below another; tables
/// with no keys either way go last, in rows.
public struct DiagramLayout: Sendable, Hashable {
    /// Each table's frame, by name.
    public var frames: [String: CGRect]
    /// The size that holds every frame.
    public var size: CGSize

    /// - Parameters:
    ///   - size: The size of a table's box.
    ///   - spacing: The gap between columns (`width`) and between boxes in a column (`height`).
    public init(graph: SchemaGraph, size: (SchemaGraph.Table) -> CGSize, spacing: CGSize = CGSize(width: 96, height: 28)) {
        let names = graph.tables.map(\.name)
        let index = Dictionary(names.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        let sizes = graph.tables.map(size)
        // Child → parents and parent → children, without keys to the same table.
        var parents = Array(repeating: [Int](), count: names.count)
        var children = Array(repeating: [Int](), count: names.count)
        for edge in graph.edges {
            guard let child = index[edge.from], let parent = index[edge.to], child != parent else { continue }
            if !parents[child].contains(parent) {
                parents[child].append(parent)
                children[parent].append(child)
            }
        }

        var frames: [String: CGRect] = [:]
        var top: CGFloat = 0
        var width: CGFloat = 0
        var isolated: [Int] = []
        for component in Self.components(count: names.count, parents: parents, children: children) {
            guard component.count > 1 else {
                isolated.append(component[0])
                continue
            }
            let layers = Self.layers(of: component, parents: parents, children: children)
            var x: CGFloat = 0
            let heights = layers.map { layer in
                layer.reduce(0) { $0 + sizes[$1].height } + spacing.height * CGFloat(max(layer.count - 1, 0))
            }
            let tallest = heights.max() ?? 0
            for (layer, height) in zip(layers, heights) {
                let columnWidth = layer.map { sizes[$0].width }.max() ?? 0
                var y = top + (tallest - height) / 2
                for node in layer {
                    frames[names[node]] = CGRect(origin: CGPoint(x: x, y: y), size: sizes[node])
                    y += sizes[node].height + spacing.height
                }
                x += columnWidth + spacing.width
            }
            width = max(width, x - spacing.width)
            top += tallest + spacing.height * 3
        }

        if !isolated.isEmpty {
            // Rows as wide as the groups above, or about four boxes when there are none.
            let widest = isolated.map { sizes[$0].width }.max() ?? 0
            let limit = max(width, widest * 4 + spacing.width * 3)
            var x: CGFloat = 0
            var rowHeight: CGFloat = 0
            for node in isolated.sorted(by: { names[$0].localizedStandardCompare(names[$1]) == .orderedAscending }) {
                if x > 0, x + sizes[node].width > limit {
                    x = 0
                    top += rowHeight + spacing.height
                    rowHeight = 0
                }
                frames[names[node]] = CGRect(origin: CGPoint(x: x, y: top), size: sizes[node])
                x += sizes[node].width + spacing.width
                rowHeight = max(rowHeight, sizes[node].height)
                width = max(width, x - spacing.width)
            }
            top += rowHeight + spacing.height * 3
        }

        self.frames = frames
        self.size = CGSize(width: width, height: max(top - spacing.height * 3, 0))
    }

    /// Groups of tables connected by keys either way, largest first, then by first name.
    static func components(count: Int, parents: [[Int]], children: [[Int]]) -> [[Int]] {
        var seen = Array(repeating: false, count: count)
        var components: [[Int]] = []
        for start in 0..<count where !seen[start] {
            var component: [Int] = []
            var stack = [start]
            seen[start] = true
            while let node = stack.popLast() {
                component.append(node)
                for next in parents[node] + children[node] where !seen[next] {
                    seen[next] = true
                    stack.append(next)
                }
            }
            components.append(component.sorted())
        }
        return components.sorted { $0.count != $1.count ? $0.count > $1.count : $0[0] < $1[0] }
    }

    /// The component's tables in columns: a table's column is one more than the furthest of the
    /// tables it refers to (keys that close a cycle don't count), and each column is ordered to
    /// keep keys short and uncrossed, by the average position of the tables a table connects to.
    static func layers(of component: [Int], parents: [[Int]], children: [[Int]]) -> [[Int]] {
        // Drop keys that close a cycle, found by a depth-first walk in name order.
        let members = Set(component)
        var state: [Int: Int] = [:]  // 1 visiting, 2 done
        var acyclicParents: [Int: [Int]] = [:]
        func visit(_ node: Int) {
            state[node] = 1
            for parent in parents[node] where members.contains(parent) {
                switch state[parent] {
                case 1: continue
                case 2: acyclicParents[node, default: []].append(parent)
                default:
                    acyclicParents[node, default: []].append(parent)
                    visit(parent)
                }
            }
            state[node] = 2
        }
        for node in component where state[node] == nil { visit(node) }

        var depth: [Int: Int] = [:]
        func depthOf(_ node: Int) -> Int {
            if let known = depth[node] { return known }
            let value = (acyclicParents[node] ?? []).map { depthOf($0) + 1 }.max() ?? 0
            depth[node] = value
            return value
        }
        var layers = Array(repeating: [Int](), count: (component.map(depthOf).max() ?? 0) + 1)
        for node in component { layers[depthOf(node)].append(node) }

        // A few sweeps each way of the barycenter heuristic.
        var position: [Int: Double] = [:]
        func number(_ layer: [Int]) { for (i, node) in layer.enumerated() { position[node] = Double(i) } }
        layers.forEach(number)
        func reorder(_ layer: inout [Int], by neighbors: (Int) -> [Int]) {
            let keyed = layer.map { node -> (Int, Double) in
                let placed = neighbors(node).compactMap { position[$0] }
                return (node, placed.isEmpty ? position[node] ?? 0 : placed.reduce(0, +) / Double(placed.count))
            }
            layer = keyed.enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
            number(layer)
        }
        for _ in 0..<4 {
            for i in layers.indices.dropFirst() { reorder(&layers[i], by: { parents[$0] }) }
            for i in layers.indices.reversed().dropFirst() { reorder(&layers[i], by: { children[$0] }) }
        }
        return layers
    }
}
