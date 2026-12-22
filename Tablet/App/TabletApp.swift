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

        Settings {
            SettingsView()
        }
    }
}
