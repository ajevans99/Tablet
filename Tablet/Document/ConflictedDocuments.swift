#if !os(macOS)
import UIKit

/// Opens documents that have an unresolved iCloud conflict.
///
/// iOS looks for conflicts in the background as it opens a document. When it finds one first, it
/// never finishes: the launch screen stays over the window, and nothing there responds. Asking the
/// document to open gets it going again, with the version of the file that's current.
final class ConflictedDocuments: NSObject {
    static let shared = ConflictedDocuments()

    /// Documents that were opened, by the system or here. A document that's closing is in the same
    /// state as one that never opened, and mustn't be opened again.
    private let opened = NSHashTable<UIDocument>.weakObjects()

    func startOpening() {
        NotificationCenter.default.addObserver(
            self, selector: #selector(documentStateChanged), name: UIDocument.stateChangedNotification, object: nil)
    }

    /// UIKit posts this on the main thread.
    @objc private func documentStateChanged(_ notification: Notification) {
        guard let document = notification.object as? UIDocument, !opened.contains(document) else { return }
        let state = document.documentState
        guard !state.contains(.closed) || state.contains(.inConflict) else { return }
        opened.add(document)
        // A document is a file presenter from when it starts opening. Opening it twice at once is
        // an exception, and one that has started finishes by itself.
        guard state.contains(.closed), !NSFileCoordinator.filePresenters.contains(where: { $0 === document }) else { return }
        document.open()
    }
}
#endif
