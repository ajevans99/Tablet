#if os(macOS)
import AppKit

/// `DocumentGroup` gives Tablet the File menu of a document editor: New, Save, Save As,
/// Duplicate, Rename, Move To and Revert To. Tablet only reads databases (New is always
/// disabled, as no document type it declares is editable), and SwiftUI has no command group for
/// just those items (replacing `.saveItem` also takes Close, Close All and Share), so this hides
/// them by action. A hidden item also stops matching its key equivalent, so ⌘S does nothing.
/// SwiftUI rebuilds menus as commands and windows change, and can show a hidden item again
/// without adding it, so the cleanup runs again whenever an item is added or changes and
/// whenever the menu bar opens. The app delegate installs it at launch.
@MainActor
enum DocumentMenuCleanup {
    private static let editingActions: Set<Selector> = Set(
        [
            "newDocument:", "saveDocument:", "saveDocumentAs:", "saveDocumentTo:", "duplicateDocument:",
            "renameDocument:", "moveDocument:", "moveDocumentToUbiquityContainer:",
            "revertDocumentToSaved:", "browseDocumentVersions:", "lockDocument:", "unlockDocument:",
        ].map(NSSelectorFromString))
    private static var observers: [NSObjectProtocol] = []
    private static var isScheduled = false

    static func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { _ in
                    MainActor.assumeIsolated { scheduleCleanUp() }
                })
        }
        observers.append(
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { cleanUp() }
            })
        cleanUp()
    }

    /// Items arrive one at a time while SwiftUI rebuilds a menu; clean up once it's done.
    private static func scheduleCleanUp() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async {
            isScheduled = false
            cleanUp()
        }
    }

    static func cleanUp() {
        guard let mainMenu = NSApp.mainMenu else { return }
        for item in mainMenu.items {
            if let menu = item.submenu { hideEditingItems(in: menu) }
        }
    }

    /// Returns whether it hid anything.
    @discardableResult
    private static func hideEditingItems(in menu: NSMenu) -> Bool {
        var changed = false
        var previousAction: Selector?
        for item in menu.items {
            defer { previousAction = item.action }
            guard !item.isHidden else { continue }
            if let action = item.action, editingActions.contains(action) {
                item.isHidden = true
                changed = true
            } else if item.hasSubmenu, previousAction == NSSelectorFromString("revertDocumentToSaved:") {
                // Revert To, the versions submenu AppKit fills only when it opens.
                item.isHidden = true
                changed = true
            } else if let submenu = item.submenu, hideEditingItems(in: submenu) {
                changed = true
                if submenu.items.allSatisfy(\.isHidden) { item.isHidden = true }
            }
        }
        if changed { hideStraySeparators(in: menu) }
        return changed
    }

    /// Hides separators left at the top, at the bottom or next to another separator.
    private static func hideStraySeparators(in menu: NSMenu) {
        var lastVisible: NSMenuItem?
        for item in menu.items where !item.isHidden {
            if item.isSeparatorItem, lastVisible == nil || lastVisible?.isSeparatorItem == true {
                item.isHidden = true
            } else {
                lastVisible = item
            }
        }
        if let lastVisible, lastVisible.isSeparatorItem { lastVisible.isHidden = true }
    }
}
#endif
