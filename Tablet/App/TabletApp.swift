import SwiftUI

@main
struct TabletApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        DocumentGroup { (document: DatabaseDocument) in
            DocumentWindow(document: document)
        } makeReadableDocument: { configuration, _ in
            DatabaseDocument(configuration: configuration)
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            SidebarCommands()
            TabletCommands()
            AboutAndHelpCommands()
        }

        // Also listed in the Window menu. Never restored: it's shown only when nothing else is.
        Window("Welcome to Tablet", id: WelcomeWindow.id) {
            WelcomeView()
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .windowBackgroundDragBehavior(.enabled)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        .keyboardShortcut("1", modifiers: [.command, .shift])

        // Never restored: the file being compared was granted for this run only.
        WindowGroup("Comparison", id: ComparisonWindow.id, for: UUID.self) { $id in
            ComparisonView(id: id)
        }
        .defaultSize(width: 1100, height: 720)
        .restorationBehavior(.disabled)
        .commandsRemoved()

        Settings {
            SettingsView()
        }
    }
}
