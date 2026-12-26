#if !os(macOS)
import SQLiteCore
import SwiftUI
import UIKit

/// Shows a database over a window's content, for files that `DocumentGroup` can't be told to open:
/// the sample, and files that other apps send to a window that already exists.
enum DatabaseCover {
    /// Opens the database at `url` over what `scene` shows, or says there why it can't.
    static func open(_ url: URL, in scene: UIWindowScene?) async {
        let started = ContinuousClock.now
        let access = FileAccess(url)
        switch await DatabaseFileReader.forWindow.read(from: url) {
        case .opened(let opened):
            guard let presenter = topController(of: scene) else { return }
            let session = DatabaseSession(opened: opened, documentCreatedAt: started)
            session.recordInLibrary()
            Analytics.send(
                .databaseOpened(
                    isCoreData: opened.coreData != nil, isSnapshot: session.openMode == .immutable,
                    isSample: url.lastPathComponent == SampleDatabase.fileName))
            show(session, reading: access, from: presenter)
        case .failed(let failure):
            Analytics.send(.databaseOpenFailed(failure.reason))
            showFailure(failure.title, message: failure.message, in: scene)
        }
    }

    static func showFailure(_ title: String, message: String, in scene: UIWindowScene?) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: String(localized: "OK"), style: .default))
        topController(of: scene)?.present(alert, animated: true)
    }

    /// The window that was tapped: on iPad, the one with the active appearance.
    static var activeScene: UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive }
        return scenes.first { $0.traitCollection.activeAppearance == .active } ?? scenes.first
    }

    /// SwiftUI drops a cover or alert attached to the launch screen, which presents the document
    /// browser, so they're presented from the window's top controller.
    private static func topController(of scene: UIWindowScene?) -> UIViewController? {
        var top = (scene?.keyWindow ?? scene?.windows.first)?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    private static func show(_ session: DatabaseSession, reading access: FileAccess, from presenter: UIViewController) {
        let cover = UIHostingController(
            rootView: SessionView(session: session) { [weak presenter] in
                presenter?.dismiss(animated: true) { withExtendedLifetime(access) {} }
            })
        // Unlike `.fullScreen`, this keeps the view underneath in the window. A database that's
        // open there closes when its view goes away.
        cover.modalPresentationStyle = .overFullScreen
        presenter.present(cover, animated: true)
    }
}

/// Access to a file another app shared, for as long as this is kept.
private final class FileAccess {
    private let url: URL
    private let isAccessing: Bool

    init(_ url: URL) {
        self.url = url
        isAccessing = url.startAccessingSecurityScopedResource()
    }

    deinit {
        if isAccessing { url.stopAccessingSecurityScopedResource() }
    }
}

/// Opens the files that other apps send to Tablet while it's running. SwiftUI opens a file when it
/// makes a window for it, as when Tablet launches, but drops one sent to a window that exists.
final class SceneConnector: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        ConflictedDocuments.shared.startOpening()
        return true
    }

    func application(
        _ application: UIApplication, configurationForConnecting session: UISceneSession, options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
        configuration.delegateClass = SharedFileOpener.self
        return configuration
    }
}

final class SharedFileOpener: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
        let urls = contexts.map(\.url).filter(\.isFileURL).sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !urls.isEmpty else { return }
        Task {
            for url in urls { await DatabaseCover.open(url, in: scene as? UIWindowScene) }
        }
    }
}
#endif
