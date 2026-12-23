import Foundation
import SQLite3
import SwiftUI

/// A small bookshop database for trying Tablet without a file of your own. It has foreign keys,
/// a composite key, an index, a view, dates, JSON, and enough orders to make column statistics
/// interesting.
nonisolated enum SampleDatabase {
    static let fileName = "Bookshop.sqlite"

    struct CreationError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    /// Writes the sample into `directory`, unless it's already there, and returns its URL.
    static func make(in directory: URL) throws -> URL {
        let url = directory.appending(path: fileName)
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path(percentEncoded: false)) { return url }

        let scratch = manager.temporaryDirectory.appending(path: UUID().uuidString)
        try manager.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: scratch) }
        let built = scratch.appending(path: fileName)
        try build(at: built)

        // A coordinated write tells the document browser and Finder that the file appeared.
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var coordinationError: NSError?
        var moveError: (any Error)?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &coordinationError) { url in
            do {
                try manager.moveItem(at: built, to: url)
            } catch {
                moveError = error
            }
        }
        if let error = coordinationError ?? moveError {
            // Another window, or a second tap, got there first.
            if manager.fileExists(atPath: url.path(percentEncoded: false)) { return url }
            throw error
        }
        return url
    }

    #if os(visionOS)
    /// Puts the sample in Tablet's folder the first time it launches. Apple Vision Pro shows the
    /// document browser without the launch screen, so there's no button to open the sample.
    static func addOnFirstLaunch() {
        let key = "AddedSampleDatabase"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        Task.detached(priority: .utility) {
            guard (try? make(in: .documentsDirectory)) != nil else { return }
            UserDefaults.standard.set(true, forKey: key)
        }
    }
    #endif

    private static func build(at url: URL) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
        else {
            throw CreationError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "")
        }
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, script, nil, nil, &message) == SQLITE_OK else {
            let text = message.map { String(cString: $0) } ?? ""
            sqlite3_free(message)
            throw CreationError(message: text)
        }
    }

    private static let script = """
        BEGIN;
        CREATE TABLE authors (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            born INTEGER,
            country TEXT
        );
        CREATE TABLE books (
            id INTEGER PRIMARY KEY,
            title TEXT NOT NULL,
            author_id INTEGER NOT NULL REFERENCES authors(id),
            published INTEGER,
            pages INTEGER,
            price REAL NOT NULL,
            tags TEXT
        );
        CREATE TABLE customers (
            id INTEGER PRIMARY KEY,
            name TEXT NOT NULL,
            email TEXT UNIQUE,
            city TEXT,
            joined TEXT NOT NULL
        );
        CREATE TABLE orders (
            id INTEGER PRIMARY KEY,
            customer_id INTEGER NOT NULL REFERENCES customers(id),
            placed_at TEXT NOT NULL,
            status TEXT NOT NULL CHECK (status IN ('placed', 'shipped', 'delivered', 'returned')),
            note TEXT
        );
        CREATE TABLE order_items (
            order_id INTEGER NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
            book_id INTEGER NOT NULL REFERENCES books(id),
            quantity INTEGER NOT NULL DEFAULT 1,
            unit_price REAL NOT NULL,
            PRIMARY KEY (order_id, book_id)
        ) WITHOUT ROWID;
        CREATE INDEX books_by_author ON books(author_id);
        CREATE INDEX order_items_by_book ON order_items(book_id);
        CREATE INDEX orders_by_customer ON orders(customer_id, placed_at);

        INSERT INTO authors (id, name, born, country) VALUES
            (1, 'Jane Austen', 1775, 'England'),
            (2, 'Charles Dickens', 1812, 'England'),
            (3, 'Mark Twain', 1835, 'United States'),
            (4, 'Leo Tolstoy', 1828, 'Russia'),
            (5, 'Mary Shelley', 1797, 'England'),
            (6, 'Herman Melville', 1819, 'United States'),
            (7, 'Fyodor Dostoevsky', 1821, 'Russia'),
            (8, 'Emily Brontë', 1818, 'England'),
            (9, 'Jules Verne', 1828, 'France'),
            (10, 'Arthur Conan Doyle', 1859, 'Scotland'),
            (11, 'Louisa May Alcott', 1832, 'United States'),
            (12, 'Oscar Wilde', 1854, 'Ireland'),
            (13, 'Bram Stoker', 1847, 'Ireland'),
            (14, 'H. G. Wells', 1866, 'England'),
            (15, 'Lewis Carroll', 1832, NULL);
        INSERT INTO books (id, title, author_id, published, pages, price, tags) VALUES
            (1, 'Pride and Prejudice', 1, 1813, 432, 9.99, '["romance","classic"]'),
            (2, 'Emma', 1, 1815, 474, 8.99, '["romance"]'),
            (3, 'Persuasion', 1, 1817, 249, 7.99, NULL),
            (4, 'Great Expectations', 2, 1861, 505, 10.99, '["classic"]'),
            (5, 'A Tale of Two Cities', 2, 1859, 489, 9.49, '["historical","classic"]'),
            (6, 'Bleak House', 2, 1853, 1017, 12.99, NULL),
            (7, 'Adventures of Huckleberry Finn', 3, 1884, 366, 8.49, '["adventure","classic"]'),
            (8, 'The Adventures of Tom Sawyer', 3, 1876, 274, 7.49, '["adventure"]'),
            (9, 'War and Peace', 4, 1869, 1225, 14.99, '["historical","classic"]'),
            (10, 'Anna Karenina', 4, 1878, 864, 12.49, '["romance","classic"]'),
            (11, 'Frankenstein', 5, 1818, 280, 6.99, '["gothic","science fiction"]'),
            (12, 'Moby-Dick', 6, 1851, 635, 11.49, '["adventure","classic"]'),
            (13, 'Crime and Punishment', 7, 1866, 671, 10.49, '["classic"]'),
            (14, 'The Brothers Karamazov', 7, 1880, 796, 12.99, NULL),
            (15, 'Wuthering Heights', 8, 1847, 416, 7.99, '["gothic","romance"]'),
            (16, 'Twenty Thousand Leagues Under the Seas', 9, 1870, 426, 8.99, '["adventure","science fiction"]'),
            (17, 'Around the World in Eighty Days', 9, 1872, 252, 6.49, '["adventure"]'),
            (18, 'The Hound of the Baskervilles', 10, 1902, 256, 7.49, '["mystery"]'),
            (19, 'A Study in Scarlet', 10, 1887, 188, 5.99, '["mystery"]'),
            (20, 'Little Women', 11, 1868, 759, 9.99, '["classic"]'),
            (21, 'The Picture of Dorian Gray', 12, 1890, 254, 6.99, '["gothic","classic"]'),
            (22, 'Dracula', 13, 1897, 418, 7.99, '["gothic","horror"]'),
            (23, 'The Time Machine', 14, 1895, 118, 4.99, '["science fiction"]'),
            (24, 'The War of the Worlds', 14, 1898, 192, 5.49, '["science fiction"]'),
            (25, 'Alice’s Adventures in Wonderland', 15, 1865, 176, 5.99, '["fantasy","classic"]');

        WITH RECURSIVE
            n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 240),
            first(k, name) AS (VALUES
                (0, 'Ava'), (1, 'Ben'), (2, 'Chloe'), (3, 'Daniel'), (4, 'Elena'), (5, 'Felix'),
                (6, 'Grace'), (7, 'Hiro'), (8, 'Isla'), (9, 'Jonah'), (10, 'Kira'), (11, 'Liam'),
                (12, 'Maya'), (13, 'Noah'), (14, 'Olivia'), (15, 'Priya')),
            last(k, name) AS (VALUES
                (0, 'Adams'), (1, 'Baker'), (2, 'Chen'), (3, 'Diaz'), (4, 'Evans'), (5, 'Fischer'),
                (6, 'Garcia'), (7, 'Hughes'), (8, 'Ito'), (9, 'Jensen'), (10, 'Khan'), (11, 'Lopez'),
                (12, 'Moreau'), (13, 'Novak'), (14, 'Okafor')),
            city(k, name) AS (VALUES
                (0, 'London'), (1, 'New York'), (2, 'Paris'), (3, 'Tokyo'), (4, 'Toronto'),
                (5, 'Sydney'), (6, 'Berlin'), (7, 'Dublin'), (8, 'Chicago'), (9, 'Austin'))
        INSERT INTO customers (id, name, email, city, joined)
        SELECT n.i,
               first.name || ' ' || last.name,
               CASE WHEN n.i % 9 = 0 THEN NULL
                    ELSE lower(first.name) || '.' || lower(last.name) || n.i || '@example.com' END,
               CASE WHEN n.i % 13 = 0 THEN NULL ELSE city.name END,
               date('2022-01-01', '+' || (n.i * 37 % 1000) || ' days')
        FROM n
        JOIN first ON first.k = n.i % 16
        JOIN last ON last.k = (n.i * 7) % 15
        JOIN city ON city.k = (n.i * 3) % 10;

        WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 2000)
        INSERT INTO orders (id, customer_id, placed_at, status, note)
        SELECT i,
               (i * 7919) % 240 + 1,
               datetime('2024-01-01', '+' || (i * 13 % 730) || ' days', '+' || (i * 7907 % 86400) || ' seconds'),
               CASE WHEN i % 25 = 0 THEN 'returned'
                    WHEN i > 1940 THEN 'placed'
                    WHEN i > 1880 THEN 'shipped'
                    ELSE 'delivered' END,
               CASE WHEN i % 41 = 0 THEN 'Gift wrap, please.'
                    WHEN i % 67 = 0 THEN 'Leave with the building manager.' END
        FROM n;

        WITH RECURSIVE k(j) AS (VALUES (1), (2), (3))
        INSERT INTO order_items (order_id, book_id, quantity, unit_price)
        SELECT orders.id,
               books.id,
               CASE WHEN (orders.id + k.j) % 7 = 0 THEN 2 WHEN (orders.id + k.j) % 31 = 0 THEN 3 ELSE 1 END,
               books.price
        FROM orders
        JOIN k ON k.j <= 1 + orders.id % 3
        JOIN books ON books.id = (orders.id * 31 + k.j * 17) % 25 + 1;

        CREATE VIEW best_sellers AS
        SELECT books.title,
               authors.name AS author,
               sum(order_items.quantity) AS copies_sold,
               round(sum(order_items.quantity * order_items.unit_price), 2) AS revenue
        FROM order_items
        JOIN books ON books.id = order_items.book_id
        JOIN authors ON authors.id = books.author_id
        GROUP BY books.id
        ORDER BY copies_sold DESC;
        COMMIT;
        """
}

#if !os(macOS)
/// Opens the sample over the launch screen. SwiftUI can't open a document from code on iOS, so
/// the sample gets the document window's view without a document. The file is in Tablet's folder
/// in Files, where it can also be opened like any other.
struct OpenSampleButton: View {
    @State private var isOpening = false

    var body: some View {
        Button("Open Sample Database") {
            isOpening = true
            Task {
                await open()
                isOpening = false
            }
        }
        .disabled(isOpening)
        .task {
            guard LaunchOptions.opensSample else { return }
            // The document browser is still being presented.
            try? await Task.sleep(for: .seconds(2))
            await open()
        }
    }

    private func open() async {
        let started = ContinuousClock.now
        do {
            let url = try await Self.makeSample()
            switch await DatabaseFileReader.forWindow.read(from: url) {
            case .opened(let opened):
                guard let presenter else { return }
                let session = DatabaseSession(opened: opened, documentCreatedAt: started)
                session.recordInLibrary()
                show(session, from: presenter)
            case .failed(let failure):
                showFailure(failure.message)
            }
        } catch {
            showFailure(error.localizedDescription)
        }
    }

    @concurrent
    private static func makeSample() async throws -> URL {
        try SampleDatabase.make(in: .documentsDirectory)
    }

    /// The launch screen presents the document browser, so SwiftUI drops a cover or alert attached
    /// to this button. They're presented from the window's top controller instead: on iPad, the
    /// window that was tapped is the one with the active appearance.
    private var presenter: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        let scene = scenes.first { $0.traitCollection.activeAppearance == .active } ?? scenes.first
        var top = scene?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private func show(_ session: DatabaseSession, from presenter: UIViewController) {
        let cover = UIHostingController(
            rootView: SessionView(session: session) { [weak presenter] in presenter?.dismiss(animated: true) })
        cover.modalPresentationStyle = .fullScreen
        presenter.present(cover, animated: true)
    }

    private func showFailure(_ message: String) {
        let alert = UIAlertController(
            title: String(localized: "Couldn’t Open the Sample Database"), message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        presenter?.present(alert, animated: true)
    }
}
#endif
