#if os(macOS)
import AppKit

/// Runs a performance-harness launch (`-TabletQuiet YES`) without getting in the way of whoever
/// is using the Mac.
///
/// The scroll benchmark needs a window that the system really renders: a hidden, minimized or
/// covered window can stop its display link, which would make the frame timings meaningless.
/// So quiet windows stay on screen, above other apps' windows, but are nearly transparent, pass
/// every click and scroll through, and never take focus. The app has no Dock icon or menu bar,
/// and App Nap and timer coalescing are held off so the measurement isn't throttled.
/// `ScrollBenchmark` reports whether the window stayed visible for every frame, and
/// `Perf/bench.swift` rejects runs where it didn't.
@MainActor enum QuietMode {
    /// Longest a quiet launch lives, matching `Perf/bench.swift`'s launch timeout, so a run
    /// that never finishes doesn't leave an invisible window behind.
    private static let watchdog: Duration = .seconds(120)
    private static var activity: NSObjectProtocol?
    private static var prepared = Set<ObjectIdentifier>()

    static func applicationWillFinishLaunching() {
        guard LaunchOptions.isQuiet else { return }
        NSApp.setActivationPolicy(.accessory)
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .latencyCritical], reason: "Quiet performance benchmark")
        // Catches any window that appears without passing through a `WindowReader`.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main
        ) { notification in
            guard let window = notification.object as? NSWindow else { return }
            MainActor.assumeIsolated { prepare(window) }
        }
        if LaunchOptions.quitsWhenDone {
            Task {
                try? await Task.sleep(for: watchdog)
                NSApp.terminate(nil)
            }
        }
    }

    /// Makes `window` quiet. Called as early as possible, before it's first shown.
    static func prepare(_ window: NSWindow) {
        guard LaunchOptions.isQuiet, prepared.insert(ObjectIdentifier(window)).inserted else { return }
        let wasVisible = window.isVisible
        window.alphaValue = LaunchOptions.quietAlpha
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.isExcludedFromWindowsMenu = true
        window.tabbingMode = .disallowed
        Telemetry.report("QUIET_WINDOW", ["visibleBefore": wasVisible, "active": NSApp.isActive])
    }
}
#endif
