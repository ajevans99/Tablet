internal import Compression
internal import CoreData
import Foundation
import GRDB
import Synchronization
import os

/// How the tables of a Core Data store (SwiftData's too) map onto its managed object model:
/// the entity whose rows a table holds, the attribute or relationship each column stores, and
/// the relationships as foreign keys, which Core Data never declares to SQLite.
///
/// The names come from the model Core Data keeps in the store (`Z_MODELCACHE`). A store
/// without one still gets entity names from `Z_PRIMARYKEY`, its join tables and its dates.
public struct CoreDataStore: Sendable, Hashable {
    public struct Entity: Sendable, Hashable, Identifiable {
        /// Its number, `Z_ENT`.
        public var id: Int
        public var name: String
        /// The number of the entity it inherits from.
        public var superentity: Int?
        /// The table its rows are in: its root entity's.
        public var table: String?
    }

    public enum AttributeType: String, Sendable, Hashable {
        case string, integer, decimal, double, boolean, date, binary, uuid, uri, transformable, objectID, composite, other
    }

    public enum Role: Sendable, Hashable {
        /// `Z_PK`: the row's key, unique within its table.
        case primaryKey
        /// `Z_ENT`: the number of the row's entity. A history change's `ZENTITY` too.
        case entity
        /// `Z_OPT`: how many times the row was saved, for optimistic locking.
        case version
        case attribute(AttributeType)
        /// A to-one relationship: the `Z_PK` of the row it refers to, in `table`.
        case toOne(table: String)
        /// Beside a to-one relationship whose destination has sub-entities: the `Z_ENT` of
        /// the row it refers to.
        case toOneEntity
        /// The row's position in an ordered to-many relationship (`Z_FOK_…`).
        case order
        /// A column of a many-to-many join table: the `Z_PK` of a row in `table`.
        case joinKey(table: String)
    }

    public struct Column: Sendable, Hashable {
        /// The model's name for it, such as `firstName`; the column's name when the model has
        /// none, as for `Z_PK`.
        public var name: String
        public var role: Role
        /// The entity that declares it, when it's an attribute or relationship.
        public var entity: String?
    }

    public enum TableKind: Sendable, Hashable {
        /// The rows of an entity and its sub-entities.
        case entity
        /// The pairs of a many-to-many relationship.
        case join
        /// Core Data's own: entity numbers, metadata, the model, persistent history, CloudKit.
        case system
    }

    public struct Table: Sendable, Hashable {
        public var name: String
        /// The entity's name, or `Author.books` for a join table.
        public var title: String
        public var kind: TableKind
        /// The entities whose rows it holds, root first.
        public var entities: [Int]
        /// The columns Core Data made that are understood, by column name.
        public var columns: [String: Column]
    }

    public var entities: [Int: Entity]
    /// By table name.
    public var tables: [String: Table]
    /// The relationships as foreign keys, by the name of the table they're in.
    public var foreignKeys: [String: [ForeignKeyInfo]]
    /// Names come from the model saved in the store, not only from table names.
    public var hasModel: Bool

    public func table(named name: String) -> Table? {
        tables[name] ?? tables.first { $0.key.isSameSQLName(as: name) }?.value
    }

    /// The entity numbered `number`, as `Z_ENT` stores it.
    public func entity(_ number: Int64) -> Entity? {
        Int(exactly: number).flatMap { entities[$0] }
    }
}

extension SQLiteDatabase {
    /// The Core Data model of this store, or `nil` for a database Core Data didn't make.
    /// Read once for each version of the schema.
    public func coreDataStore() async throws -> CoreDataStore? {
        try await read { db in try coreData.store(db) }
    }
}

/// The ``CoreDataStore`` of a database, shared by its connections and read again when the
/// schema changes.
final class CoreDataCache: Sendable {
    private let state = Mutex<(schemaVersion: Int, store: CoreDataStore?)?>(nil)
    private static let logger = Logger(subsystem: "io.github.ajevans99.Tablet", category: "CoreData")

    func store(_ db: Database) throws -> CoreDataStore? {
        let version = try Int.fetchOne(db, sql: "PRAGMA main.schema_version") ?? 0
        if let cached = state.withLock({ $0 }), cached.schemaVersion == version { return cached.store }
        let store: CoreDataStore?
        do {
            store = try CoreDataStore.read(db)
        } catch let error as DatabaseError where error.resultCode == .SQLITE_INTERRUPT {
            throw error
        } catch {
            // A store Core Data's own conventions don't describe is shown as plain SQLite.
            Self.logger.error("Couldn't read the Core Data model: \(error.localizedDescription, privacy: .public)")
            store = nil
        }
        state.withLock { $0 = (version, store) }
        return store
    }
}

// MARK: - Reading

extension CoreDataStore {
    /// Entity numbers from here up are Core Data's own (persistent history, CloudKit), in
    /// tables named `A` and the entity's name.
    static let firstInternalEntity = 16_000
    static let systemTables: Set<String> = ["Z_PRIMARYKEY", "Z_METADATA", "Z_MODELCACHE"]

    static func read(_ db: Database) throws -> CoreDataStore? {
        let markers = try Int.fetchOne(
            db, sql: "SELECT count(*) FROM pragma_table_list WHERE schema = 'main' AND type = 'table' AND name IN ('Z_PRIMARYKEY', 'Z_METADATA')")
        guard markers == 2 else { return nil }

        var columns: [String: [(name: String, type: String)]] = [:]
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT t.name AS tbl, c.name, c.type
                FROM pragma_table_list AS t, pragma_table_info(t.name, t.schema) AS c
                WHERE t.schema = 'main' AND t.type = 'table' AND t.name NOT LIKE 'sqlite\\_%' ESCAPE '\\'
                ORDER BY t.name, c.cid
                """)
        {
            columns[row["tbl"], default: []].append((row["name"], (row["type"] as String?)?.uppercased() ?? ""))
        }
        guard let primaryKeyColumns = columns["Z_PRIMARYKEY"]?.map(\.name),
            Set(primaryKeyColumns).isSuperset(of: ["Z_ENT", "Z_NAME", "Z_SUPER"])
        else { return nil }

        var entities: [Int: Entity] = [:]
        // Rows whose values aren't what Core Data writes are skipped, not decoded: GRDB traps on a
        // value it can't convert.
        for row in try Row.fetchAll(
            db,
            sql: """
                SELECT Z_ENT, Z_NAME, CASE WHEN typeof(Z_SUPER) = 'integer' THEN Z_SUPER END AS Z_SUPER
                FROM Z_PRIMARYKEY WHERE typeof(Z_ENT) = 'integer' AND typeof(Z_NAME) = 'text'
                """)
        {
            guard let id: Int = row["Z_ENT"], let name: String = row["Z_NAME"] else { continue }
            let superentity: Int? = row["Z_SUPER"]
            entities[id] = Entity(id: id, name: name, superentity: superentity.flatMap { $0 == 0 ? nil : $0 }, table: nil)
        }
        let model = columns["Z_MODELCACHE"]?.contains { $0.name == "Z_CONTENT" } == true ? try cachedModel(db) : nil

        var builder = Builder(entities: entities, columns: columns, model: model)
        builder.mapEntityTables()
        builder.mapJoinTables()
        builder.mapSystemTables()
        return CoreDataStore(entities: builder.entities, tables: builder.tables, foreignKeys: builder.foreignKeys, hasModel: model != nil)
    }

    /// The model Core Data saved in the store: a keyed archive, compressed with zlib.
    private static func cachedModel(_ db: Database) throws -> NSManagedObjectModel? {
        guard let data = try Data.fetchOne(db, sql: "SELECT Z_CONTENT FROM Z_MODELCACHE WHERE Z_CONTENT IS NOT NULL LIMIT 1") else {
            return nil
        }
        for archive in [inflate(data), data].compactMap(\.self) {
            if let model = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSManagedObjectModel.self, from: archive) {
                return model
            }
        }
        return nil
    }

    /// Raw DEFLATE data inflated, up to 64 MB; `nil` when it isn't DEFLATE or is larger.
    static func inflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        let ceiling = 64 << 20
        var capacity = min(max(data.count * 8, 1 << 20), ceiling)
        while true {
            var output = Data(count: capacity)
            let written = output.withUnsafeMutableBytes { destination in
                data.withUnsafeBytes { source in
                    compression_decode_buffer(
                        destination.bindMemory(to: UInt8.self).baseAddress!, capacity,
                        source.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
                }
            }
            if written == 0 { return nil }
            if written < capacity {
                output.count = written
                return output
            }
            // Filled the buffer: it may have been cut short.
            guard capacity < ceiling else { return nil }
            capacity = min(capacity * 4, ceiling)
        }
    }

    private struct Builder {
        var entities: [Int: Entity]
        let columns: [String: [(name: String, type: String)]]
        let model: NSManagedObjectModel?
        var tables: [String: Table] = [:]
        var foreignKeys: [String: [ForeignKeyInfo]] = [:]

        init(entities: [Int: Entity], columns: [String: [(name: String, type: String)]], model: NSManagedObjectModel?) {
            self.entities = entities
            self.columns = columns
            self.model = model
        }

        func root(of id: Int) -> Int {
            var current = id
            var seen: Set<Int> = []
            while let parent = entities[current]?.superentity, entities[parent] != nil, seen.insert(current).inserted {
                current = parent
            }
            return current
        }

        /// The table named `name`, as the store spells it.
        func existingTable(_ name: String) -> String? {
            columns[name] != nil ? name : columns.keys.first { $0.isSameSQLName(as: name) }
        }

        mutating func addKey(_ table: String, column: String, to destination: String) {
            var keys = foreignKeys[table, default: []]
            keys.append(
                ForeignKeyInfo(
                    id: 1_000 + keys.count, destinationTable: destination, originColumns: [column], destinationColumns: ["Z_PK"],
                    onUpdate: "NO ACTION", onDelete: "NO ACTION", isFromCoreDataModel: true))
            foreignKeys[table] = keys
        }

        mutating func mapEntityTables() {
            let roots = entities.keys.filter { entities[$0]?.superentity == nil || root(of: $0) == $0 }
            for rootID in roots.sorted() {
                guard let rootEntity = entities[rootID] else { continue }
                let prefix = rootID >= CoreDataStore.firstInternalEntity ? "A" : "Z"
                guard let table = existingTable(prefix + rootEntity.name.uppercased()) else { continue }
                let members = entities.keys.filter { root(of: $0) == rootID }.sorted()
                for member in members { entities[member]?.table = table }
                let isInternal = rootID >= CoreDataStore.firstInternalEntity
                tables[table] = Table(
                    name: table, title: isInternal ? CoreDataStore.internalTitle(rootEntity.name) : rootEntity.name,
                    kind: isInternal ? .system : .entity, entities: members, columns: [:])
            }
            for table in tables.keys.sorted() {
                mapColumns(of: table)
            }
        }

        private struct Candidate {
            var property: String
            var entity: String
            var role: Role
            var base: String
            var declaredType: String?
        }

        mutating func mapColumns(of table: String) {
            guard let tableColumns = columns[table], var mapped = tables[table] else { return }
            let names = Set(tableColumns.map(\.name))
            let types = Dictionary(tableColumns.map { ($0.name, $0.type) }, uniquingKeysWith: { first, _ in first })
            var result: [String: Column] = [:]
            for (name, role) in [("Z_PK", Role.primaryKey), ("Z_ENT", .entity), ("Z_OPT", .version)] where names.contains(name) {
                result[name] = Column(name: name, role: role, entity: nil)
            }

            // The attributes and to-one relationships each entity here declares, in entity order.
            var candidates: [Candidate] = []
            if let model {
                for id in mapped.entities {
                    guard let name = entities[id]?.name, let entity = model.entitiesByName[name] else { continue }
                    let inherited = Set(entity.superentity?.propertiesByName.keys.map { $0 } ?? [])
                    for property in entity.properties where !inherited.contains(property.name) && !property.isTransient {
                        if let attribute = property as? NSAttributeDescription {
                            let type = CoreDataStore.attributeType(attribute.attributeType)
                            candidates.append(
                                Candidate(
                                    property: property.name, entity: name, role: .attribute(type), base: "Z" + property.name.uppercased(),
                                    declaredType: CoreDataStore.declaredType(type)))
                        } else if let relationship = property as? NSRelationshipDescription, !relationship.isToMany,
                            let destination = relationship.destinationEntity?.name,
                            let destinationID = entities.values.first(where: { $0.name == destination })?.id,
                            let destinationTable = entities[root(of: destinationID)]?.table
                        {
                            candidates.append(
                                Candidate(
                                    property: property.name, entity: name, role: .toOne(table: destinationTable),
                                    base: "Z" + property.name.uppercased(), declaredType: "INTEGER"))
                        }
                    }
                }
            }

            // Core Data names a column Z and the property's name in capitals; when two entities
            // sharing the table have properties of the same name, later ones get 1, 2… after it.
            var claimed = Set(result.keys)
            let bases = Dictionary(grouping: candidates.indices, by: { candidates[$0].base })
            var unplaced: [Int] = []
            for index in candidates.indices {
                let candidate = candidates[index]
                if bases[candidate.base]?.count == 1, names.contains(candidate.base), !claimed.contains(candidate.base) {
                    claimed.insert(candidate.base)
                    result[candidate.base] = Column(name: candidate.property, role: candidate.role, entity: candidate.entity)
                } else {
                    unplaced.append(index)
                }
            }
            for index in unplaced {
                let candidate = candidates[index]
                let options = [candidate.base] + (1...9).map { candidate.base + String($0) }
                let available = options.filter { names.contains($0) && !claimed.contains($0) }
                guard
                    let column = available.first(where: { candidate.declaredType == nil || types[$0] == candidate.declaredType })
                        ?? available.first
                else { continue }
                claimed.insert(column)
                result[column] = Column(name: candidate.property, role: candidate.role, entity: candidate.entity)
            }

            for (column, info) in result.sorted(by: { $0.key < $1.key }) {
                guard case .toOne(let destination) = info.role else { continue }
                addKey(table, column: column, to: destination)
                // `Z2_WRITER`: the entity of the row `ZWRITER` refers to.
                let suffix = "_" + column.dropFirst()
                for name in names.sorted() where !claimed.contains(name) && name.hasSuffix(suffix) {
                    let digits = name.dropFirst().dropLast(suffix.count)
                    guard name.first == "Z", !digits.isEmpty, digits.allSatisfy(\.isASCIIDigit) else { continue }
                    claimed.insert(name)
                    result[name] = Column(name: name, role: .toOneEntity, entity: info.entity)
                }
            }
            for name in names where !claimed.contains(name) {
                if name.hasPrefix("Z_FOK_") {
                    result[name] = Column(name: name, role: .order, entity: nil)
                } else if types[name] == "TIMESTAMP" {
                    // Core Data declares only dates TIMESTAMP, so a store without a model still has them.
                    result[name] = Column(name: name, role: .attribute(.date), entity: nil)
                }
            }
            mapped.columns = result
            tables[table] = mapped
        }

        /// `Z_2TAGS (Z_2ITEMS, Z_6TAGS)`: relationship `tags` of entity 2, holding the keys of
        /// entity 2's rows and entity 6's. A relationship to its own entity has `REFLEXIVE`.
        mutating func mapJoinTables() {
            for (table, tableColumns) in columns.sorted(by: { $0.key < $1.key }) {
                guard tables[table] == nil, !CoreDataStore.systemTables.contains(table),
                    let (entityID, relationship) = CoreDataStore.numberedName(table), let owner = entities[entityID],
                    let ownerTable = entities[root(of: entityID)]?.table
                else { continue }
                let modelRelationship = model?.entitiesByName[owner.name]?.relationshipsByName.values
                    .first { $0.isToMany && $0.name.uppercased() == relationship }
                var mapped: [String: Column] = [:]
                for column in tableColumns.map(\.name) {
                    var destination: String?
                    var name = column
                    if column == "REFLEXIVE" {
                        destination = ownerTable
                    } else if !column.hasPrefix("Z_FOK_"), let (id, rest) = CoreDataStore.numberedName(column), entities[id] != nil {
                        destination = entities[root(of: id)]?.table
                        // The column of the destination's keys is named after this relationship;
                        // the column of the owner's keys, after its inverse.
                        if let modelRelationship, rest == modelRelationship.name.uppercased() {
                            name = modelRelationship.name
                        } else if let inverse = modelRelationship?.inverseRelationship, rest == inverse.name.uppercased() {
                            name = inverse.name
                        }
                    } else if column.hasPrefix("Z_FOK_") {
                        mapped[column] = Column(name: column, role: .order, entity: nil)
                    }
                    guard let destination else { continue }
                    mapped[column] = Column(name: name, role: .joinKey(table: destination), entity: nil)
                    addKey(table, column: column, to: destination)
                }
                guard !mapped.isEmpty else { continue }
                tables[table] = Table(
                    name: table, title: "\(owner.name).\(modelRelationship?.name ?? relationship)", kind: .join, entities: [], columns: mapped)
            }
        }

        mutating func mapSystemTables() {
            for name in CoreDataStore.systemTables {
                guard let table = existingTable(name) else { continue }
                var columns: [String: Column] = [:]
                if table == "Z_PRIMARYKEY" {
                    columns["Z_ENT"] = Column(name: "Z_ENT", role: .entity, entity: nil)
                    columns["Z_SUPER"] = Column(name: "Z_SUPER", role: .entity, entity: nil)
                }
                tables[table] = Table(name: table, title: table, kind: .system, entities: [], columns: columns)
            }
            // Persistent history: changes belong to transactions, whose author, bundle, context
            // and process names are rows of the string table.
            let change = entities.values.first { $0.name == "CHANGE" && $0.id >= CoreDataStore.firstInternalEntity }?.table
            let transaction = entities.values.first { $0.name == "TRANSACTION" && $0.id >= CoreDataStore.firstInternalEntity }?.table
            let strings = entities.values.first { $0.name == "TRANSACTIONSTRING" && $0.id >= CoreDataStore.firstInternalEntity }?.table
            if let change, let names = columns[change]?.map(\.name) {
                if names.contains("ZENTITY") { tables[change]?.columns["ZENTITY"] = Column(name: "ZENTITY", role: .entity, entity: nil) }
                if let transaction, names.contains("ZTRANSACTIONID") {
                    tables[change]?.columns["ZTRANSACTIONID"] = Column(name: "ZTRANSACTIONID", role: .toOne(table: transaction), entity: nil)
                    addKey(change, column: "ZTRANSACTIONID", to: transaction)
                }
            }
            if let transaction, let names = columns[transaction]?.map(\.name) {
                if names.contains("ZTIMESTAMP") {
                    tables[transaction]?.columns["ZTIMESTAMP"] = Column(name: "ZTIMESTAMP", role: .attribute(.date), entity: nil)
                }
                if let strings {
                    for column in ["ZAUTHORTS", "ZBUNDLEIDTS", "ZCONTEXTNAMETS", "ZPROCESSIDTS"] where names.contains(column) {
                        tables[transaction]?.columns[column] = Column(name: column, role: .toOne(table: strings), entity: nil)
                        addKey(transaction, column: column, to: strings)
                    }
                }
            }
        }
    }

    /// `Z_12TAGS` as 12 and `TAGS`.
    static func numberedName(_ name: String) -> (Int, String)? {
        guard name.hasPrefix("Z_") else { return nil }
        let rest = name.dropFirst(2)
        let digits = rest.prefix { $0.isASCIIDigit }
        guard !digits.isEmpty, let number = Int(digits), digits.count < rest.count else { return nil }
        return (number, String(rest.dropFirst(digits.count)))
    }

    static func internalTitle(_ name: String) -> String {
        switch name {
        case "CHANGE": "History Changes"
        case "TRANSACTION": "History Transactions"
        case "TRANSACTIONSTRING": "History Strings"
        default: name
        }
    }

    static func attributeType(_ type: NSAttributeType) -> AttributeType {
        switch type {
        case .stringAttributeType: .string
        case .integer16AttributeType, .integer32AttributeType, .integer64AttributeType: .integer
        case .decimalAttributeType: .decimal
        case .doubleAttributeType, .floatAttributeType: .double
        case .booleanAttributeType: .boolean
        case .dateAttributeType: .date
        case .binaryDataAttributeType: .binary
        case .UUIDAttributeType: .uuid
        case .URIAttributeType: .uri
        case .transformableAttributeType: .transformable
        case .objectIDAttributeType: .objectID
        case .compositeAttributeType: .composite
        default: .other
        }
    }

    /// The type Core Data declares a column of an attribute type with, to tell columns apart
    /// when names clash.
    static func declaredType(_ type: AttributeType) -> String? {
        switch type {
        case .string, .uri: "VARCHAR"
        case .integer, .boolean: "INTEGER"
        case .decimal: "DECIMAL"
        case .double: "FLOAT"
        case .date: "TIMESTAMP"
        case .binary, .uuid, .transformable: "BLOB"
        case .objectID, .composite, .other: nil
        }
    }
}

extension Character {
    fileprivate var isASCIIDigit: Bool { isASCII && isNumber }
}
