import SwiftUI

@main
struct TabletApp: App {
    var body: some Scene {
        DocumentGroup { (document: DatabaseDocument) in
            DocumentWindow(document: document)
        } makeReadableDocument: { configuration, _ in
            DatabaseDocument(configuration: configuration)
        }
        .defaultSize(width: 1200, height: 780)
        .commands { TabletCommands() }
    }
}
