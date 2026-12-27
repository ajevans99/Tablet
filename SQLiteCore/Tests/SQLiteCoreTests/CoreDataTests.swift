import CoreData
import Foundation
import GRDB
import Testing

@testable import SQLiteCore

/// Stores made by Core Data itself, from a model with inheritance, every kind of relationship and
/// clashing property names.
struct CoreDataTests {
    let directory: URL
    let url: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "CoreDataTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        url = directory.appending(path: "Library.sqlite")
        try Self.makeStore(at: url)
    }

    private func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    private static func attribute(_ name: String, _ type: NSAttributeType) -> NSAttributeDescription {
        let attribute = NSAttributeDescription()
        attribute.name = name
        attribute.attributeType = type
        attribute.isOptional = true
        return attribute
    }

    private static func relationship(_ name: String, to destination: NSEntityDescription, toMany: Bool, ordered: Bool = false)
        -> NSRelationshipDescription
    {
        let relationship = NSRelationshipDescription()
        relationship.name = name
        relationship.destinationEntity = destination
        relationship.minCount = 0
        relationship.maxCount = toMany ? 0 : 1
        relationship.isOrdered = ordered
        relationship.deleteRule = .nullifyDeleteRule
        return relationship
    }

    private static func inverse(_ a: NSRelationshipDescription, _ b: NSRelationshipDescription) {
        a.inverseRelationship = b
        b.inverseRelationship = a
    }

    /// Author ⇄ Book (a sub-entity of the abstract LibraryItem, beside Magazine), LibraryItem ⇄⇄
    /// Tag, Shelf ⇉ LibraryItem (ordered), Author → LibraryItem, and Book and Magazine both
    /// with an `edition`.
    static func makeStore(at url: URL) throws {
        let author = NSEntityDescription()
        author.name = "Author"
        let item = NSEntityDescription()
        item.name = "LibraryItem"
        item.isAbstract = true
        let book = NSEntityDescription()
        book.name = "Book"
        let magazine = NSEntityDescription()
        magazine.name = "Magazine"
        let tag = NSEntityDescription()
        tag.name = "Tag"
        let shelf = NSEntityDescription()
        shelf.name = "Shelf"
        item.subentities = [book, magazine]

        author.properties = [attribute("firstName", .stringAttributeType), attribute("born", .dateAttributeType)]
        item.properties = [
            attribute("title", .stringAttributeType), attribute("isFavorite", .booleanAttributeType), attribute("uuid", .UUIDAttributeType),
        ]
        book.properties = [attribute("edition", .stringAttributeType)]
        magazine.properties = [attribute("edition", .integer64AttributeType)]
        tag.properties = [attribute("name", .stringAttributeType)]
        shelf.properties = [attribute("label", .stringAttributeType)]

        let writer = relationship("writer", to: author, toMany: false)
        let books = relationship("books", to: book, toMany: true)
        inverse(writer, books)
        let tags = relationship("tags", to: tag, toMany: true)
        let items = relationship("items", to: item, toMany: true)
        inverse(tags, items)
        let shelved = relationship("items", to: item, toMany: true, ordered: true)
        let onShelf = relationship("shelf", to: shelf, toMany: false)
        inverse(shelved, onShelf)
        let favorite = relationship("favoriteItem", to: item, toMany: false)

        book.properties += [writer]
        author.properties += [books, favorite]
        item.properties += [tags, onShelf]
        tag.properties += [items]
        shelf.properties += [shelved]

        let model = NSManagedObjectModel()
        model.entities = [author, item, book, magazine, tag, shelf]
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(
            type: .sqlite, at: url, options: [NSSQLitePragmasOption: ["journal_mode": "DELETE"]])
        // Tests run on any thread, so the context can't be the main queue's.
        let context = NSManagedObjectContext(.privateQueue)
        context.persistentStoreCoordinator = coordinator
        try context.performAndWait {
            let ursula = NSEntityDescription.insertNewObject(forEntityName: "Author", into: context)
            ursula.setValue("Ursula", forKey: "firstName")
            ursula.setValue(Date(timeIntervalSinceReferenceDate: -1_000_000_000), forKey: "born")
            let scifi = NSEntityDescription.insertNewObject(forEntityName: "Tag", into: context)
            scifi.setValue("scifi", forKey: "name")
            let front = NSEntityDescription.insertNewObject(forEntityName: "Shelf", into: context)
            front.setValue("Front", forKey: "label")
            let dispossessed = NSEntityDescription.insertNewObject(forEntityName: "Book", into: context)
            dispossessed.setValue("The Dispossessed", forKey: "title")
            dispossessed.setValue(ursula, forKey: "writer")
            dispossessed.setValue(Set([scifi]), forKey: "tags")
            let wired = NSEntityDescription.insertNewObject(forEntityName: "Magazine", into: context)
            wired.setValue("Wired", forKey: "title")
            wired.setValue(Int64(7), forKey: "edition")
            front.setValue(NSOrderedSet(array: [wired, dispossessed]), forKey: "items")
            ursula.setValue(wired, forKey: "favoriteItem")
            try context.save()
        }
        try coordinator.remove(store)
    }

    @Test func namesTablesAndColumnsFromTheStoredModel() async throws {
        defer { remove() }
        let database = try SQLiteDatabase(url: url)
        let store = try #require(try await database.coreDataStore())
        #expect(store.hasModel)

        let items = try #require(store.table(named: "ZLIBRARYITEM"))
        #expect(items.title == "LibraryItem" && items.kind == .entity)
        #expect(items.entities.compactMap { store.entities[$0]?.name } == ["LibraryItem", "Book", "Magazine"])
        #expect(items.columns["ZTITLE"]?.name == "title")
        #expect(items.columns["ZISFAVORITE"]?.role == .attribute(.boolean))
        #expect(items.columns["ZUUID"]?.role == .attribute(.uuid))
        #expect(items.columns["Z_ENT"]?.role == .entity)
        #expect(items.columns["ZSHELF"]?.role == .toOne(table: "ZSHELF"))
        #expect(items.columns["Z_FOK_SHELF"]?.role == .order)
        // Book's and Magazine's `edition` share the table: Core Data numbers the second.
        #expect(items.columns["ZEDITION"]?.entity == "Book" && items.columns["ZEDITION"]?.role == .attribute(.string))
        #expect(items.columns["ZEDITION1"]?.entity == "Magazine" && items.columns["ZEDITION1"]?.role == .attribute(.integer))

        let authors = try #require(store.table(named: "ZAUTHOR"))
        #expect(authors.columns["ZFIRSTNAME"]?.name == "firstName")
        #expect(authors.columns["ZBORN"]?.role == .attribute(.date))
        #expect(authors.columns["ZFAVORITEITEM"]?.role == .toOne(table: "ZLIBRARYITEM"))
        #expect(authors.columns["Z2_FAVORITEITEM"]?.role == .toOneEntity)

        let join = try #require(store.table(named: "Z_2TAGS"))
        #expect(join.title == "LibraryItem.tags" && join.kind == .join)
        #expect(join.columns["Z_2ITEMS"] == .init(name: "items", role: .joinKey(table: "ZLIBRARYITEM"), entity: nil))
        #expect(join.columns["Z_6TAGS"] == .init(name: "tags", role: .joinKey(table: "ZTAG"), entity: nil))
        #expect(store.table(named: "Z_PRIMARYKEY")?.kind == .system)
    }

    @Test func relationshipsBecomeForeignKeys() async throws {
        defer { remove() }
        let database = try SQLiteDatabase(url: url)

        let items = try await database.table("ZLIBRARYITEM")
        let keys = items.foreignKeys.map { "\($0.originColumns[0]) -> \($0.destinationTable).\($0.destinationColumns[0] ?? "")" }
        #expect(keys == ["ZSHELF -> ZSHELF.Z_PK", "ZWRITER -> ZAUTHOR.Z_PK"])
        #expect(items.foreignKeys.allSatisfy { $0.isFromCoreDataModel })

        let join = try await database.table("Z_2TAGS")
        #expect(Set(join.foreignKeys.map(\.destinationTable)) == ["ZLIBRARYITEM", "ZTAG"])

        // Referenced By, and the row a key refers to.
        let referrers = try await database.incomingForeignKeys(to: "ZLIBRARYITEM")
        #expect(referrers.map { "\($0.table.name).\($0.key.originColumns[0])" } == ["Z_2TAGS.Z_2ITEMS", "ZAUTHOR.ZFAVORITEITEM"])

        let graph = try await database.schemaGraph()
        #expect(graph.edges.contains { $0.from == "ZLIBRARYITEM" && $0.fromColumns == ["ZWRITER"] && $0.to == "ZAUTHOR" && $0.toColumns == ["Z_PK"] })
        #expect(graph.edges.contains { $0.from == "Z_2TAGS" && $0.to == "ZTAG" })

        let query = try await database.describeQuery("SELECT ZTITLE, ZWRITER FROM ZLIBRARYITEM", name: "q")
        #expect(query.description.foreignKeys.map(\.originColumns) == [["ZWRITER"]])
    }

    @Test func storeWithoutItsModelStillHasEntitiesJoinsAndDates() async throws {
        defer { remove() }
        let writer = try DatabaseQueue(path: url.path)
        try await writer.write { try $0.execute(sql: "DROP TABLE Z_MODELCACHE") }
        try writer.close()

        let database = try SQLiteDatabase(url: url)
        let store = try #require(try await database.coreDataStore())
        #expect(!store.hasModel)
        #expect(store.table(named: "ZLIBRARYITEM")?.title == "LibraryItem")
        #expect(store.table(named: "ZAUTHOR")?.columns["ZBORN"]?.role == .attribute(.date))
        #expect(store.table(named: "ZAUTHOR")?.columns["ZFIRSTNAME"] == nil)
        #expect(store.table(named: "Z_2TAGS")?.columns["Z_6TAGS"]?.role == .joinKey(table: "ZTAG"))
        #expect(store.entity(3)?.name == "Book")
    }

    @Test func plainDatabasesHaveNoStore() async throws {
        defer { remove() }
        let fixture = try Fixture { db in
            try db.execute(sql: "CREATE TABLE Z_METADATA(x); CREATE TABLE ZTHING(Z_PK INTEGER PRIMARY KEY)")
        }
        defer { fixture.remove() }
        let store = try await fixture.open().coreDataStore()
        #expect(store == nil)
    }

    @Test func skipsEntityRowsCoreDataWouldNotWrite() async throws {
        defer { remove() }
        let fixture = try Fixture { db in
            try db.execute(
                sql: """
                    CREATE TABLE Z_METADATA(x);
                    CREATE TABLE Z_PRIMARYKEY(Z_ENT, Z_NAME, Z_SUPER, Z_MAX);
                    INSERT INTO Z_PRIMARYKEY VALUES ('abc', 'Item', 0, 0), (2, 5, 0, 0), (3, 'Thing', 'x', 0);
                    CREATE TABLE ZTHING(Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER)
                    """)
        }
        defer { fixture.remove() }
        let store = try #require(try await fixture.open().coreDataStore())
        #expect(store.entities.keys.sorted() == [3])
        #expect(store.entity(3)?.superentity == nil)
        #expect(store.table(named: "ZTHING")?.title == "Thing")
    }

    @Test func inflatesOnlyWhatFits() {
        defer { remove() }
        let text = Data(repeating: 65, count: 100_000)
        let compressed = try? (text as NSData).compressed(using: .zlib) as Data
        #expect(CoreDataStore.inflate(compressed ?? Data()) == text)
        #expect(CoreDataStore.inflate(Data("not deflate".utf8)) == nil)
    }
}
