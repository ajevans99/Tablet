#if os(macOS)
import AppKit
import SwiftUI

/// Opens databases as tabs of an existing window, for the tab bar's + button and
/// File > Open in New Tab….
///
/// `DocumentGroup` makes one window per document and puts it wherever the system's tabbing
/// preference says. To land in a particular tab group, the chosen files are remembered with the
/// window they should join, and each document window claims its entry when it appears.
@MainActor final class TabOpener {
    static let shared = TabOpener()

    /// SwiftUI's document opener, taken from a document window's environment.
    var openDocument: OpenDocumentAction?
    private var pending: [URL: Host] = [:]

    private struct Host {
        weak var window: NSWindow?
        /// A file that was already open only brings its window forward, so its entry would
        /// never be claimed; entries this old are ignored.
        var expires = ContinuousClock.now + .seconds(30)
    }

    /// Shows an open panel and opens the chosen databases as tabs next to `host`.
    func chooseDatabases(tabbingWith host: NSWindow?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = DatabaseDocument.readableContentTypes
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Open in New Tab")
        let completion: (NSApplication.ModalResponse) -> Void = { [weak self, weak host] response in
            guard response == .OK else { return }
            self?.open(panel.urls, tabbingWith: host)
        }
        if let host {
            panel.beginSheetModal(for: host, completionHandler: completion)
        } else {
            panel.begin(completionHandler: completion)
        }
    }

    func open(_ urls: [URL], tabbingWith host: NSWindow?) {
        guard let openDocument else { return }
        for url in urls {
            if let host { pending[url.standardizedFileURL] = Host(window: host) }
            Task { try? await openDocument(at: url) }
        }
    }

    /// Called when a document window appears. If its file was opened as a tab, it joins the
    /// window it was opened from.
    func windowDidAppear(_ window: NSWindow, showing url: URL?) {
        pending = pending.filter { $0.value.expires > .now }
        guard let url, let host = pending.removeValue(forKey: url.standardizedFileURL)?.window,
            host !== window, host.isVisible, window.tabGroup !== host.tabGroup
        else { return }
        host.addTabbedWindow(window, ordered: .above)
        window.makeKeyAndOrderFront(nil)
    }
}

/// Handles actions that need an object at the end of the responder chain.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        // Otherwise AppKit shows an open panel when Tablet launches with nothing to open or
        // restore. The welcome window takes its place, and File > Open… still shows the panel.
        UserDefaults.standard.register(defaults: ["NSShowAppCentricOpenPanelInsteadOfUntitledFile": false])
        QuietMode.applicationWillFinishLaunching()
        // Before windows are restored, so a restored simulator database can be read.
        SimulatorAccess.shared.resume()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        DocumentMenuCleanup.install()
        MCPServerController.shared.update()
        // A default launch is one that opens no files and restores no windows.
        let isDefaultLaunch = notification.userInfo?[NSApplication.launchIsDefaultUserInfoKey] as? Bool ?? false
        if isDefaultLaunch {
            WelcomeWindow.show()
        } else {
            // Restored state can hold no windows (the welcome window isn't restored), and an
            // opened file's window appears well within this.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                if !NSApp.windows.contains(where: \.isVisible) { WelcomeWindow.show() }
            }
        }
    }

    /// The Dock icon was clicked, or the app was opened again while running.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // AppKit brings back a minimized window itself.
        guard !hasVisibleWindows, !NSApp.windows.contains(where: \.isMiniaturized) else { return true }
        WelcomeWindow.show()
        return false
    }

    /// Implementing this shows the + button in window tab bars.
    @objc func newWindowForTab(_ sender: Any?) {
        TabOpener.shared.chooseDatabases(tabbingWith: NSApp.keyWindow)
    }
}

/// Reports the window a view is in, once it's in one.
struct WindowReader: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) {
        view.onWindow = onWindow
    }

    final class ReaderView: NSView {
        var onWindow: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            QuietMode.prepare(window)
            // After SwiftUI finishes setting the window up.
            DispatchQueue.main.async { [weak self] in self?.onWindow?(window) }
        }
    }
}
#endif
