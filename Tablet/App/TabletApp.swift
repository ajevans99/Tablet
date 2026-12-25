import AppIntents
import SwiftUI

@main
struct TabletApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    #else
    @UIApplicationDelegateAdaptor(SceneConnector.self) private var sceneConnector
    #endif

    init() {
        Analytics.startWhenActive()
        // Shortcuts forgets the databases and tables in App Shortcuts when Tablet updates.
        TabletShortcuts.updateAppShortcutParameters()
        #if os(visionOS)
        SampleDatabase.addOnFirstLaunch()
        #endif
    }

    var body: some Scene {
        DocumentGroup { (document: DatabaseDocument) in
            DocumentWindow(document: document)
        } makeReadableDocument: { configuration, _ in
            DatabaseDocument(configuration: configuration)
        }
        #if os(macOS)
        .defaultSize(width: 1200, height: 780)
        #endif
        .commands {
            #if os(macOS)
            SidebarCommands()
            #endif
            TabletCommands()
            #if os(macOS)
            AboutAndHelpCommands()
            #endif
        }

        #if os(macOS)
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
        #else
        // Tablet only views databases, so the launch screen offers the sample instead of the
        // default Create Document button, which does nothing for a viewer.
        DocumentGroupLaunchScene("Tablet", backgroundStyle: LaunchBackground.style) {
            OpenSampleButton()
        } backgroundAccessoryView: { _ in
            LaunchBackground.Rules()
        }
        #endif
    }
}
