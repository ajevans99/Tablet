import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
typealias PlatformView = NSView
#else
import UIKit

typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
typealias PlatformView = UIView
#endif

extension URL {
    /// A path that identifies this file across launches. On iPhone, iPad and Apple Vision Pro,
    /// the system can move the app's container when the app updates, so files in it are
    /// identified relative to the container, as `~/Documents/…`.
    nonisolated var stableFilePath: String {
        #if os(macOS)
        return standardizedFileURL.path
        #else
        let path = standardizedFileURL.resolvingSymlinksInPath().path(percentEncoded: false)
        let home = URL(filePath: NSHomeDirectory()).resolvingSymlinksInPath().path(percentEncoded: false)
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
        #endif
    }

    /// The file that a ``stableFilePath`` identifies.
    nonisolated init(stableFilePath path: String) {
        self = URL(filePath: path.hasPrefix("~/") ? NSHomeDirectory() + path.dropFirst() : path, directoryHint: .notDirectory)
    }

    nonisolated var exists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }

    /// Whether it was thrown away and not yet deleted.
    nonisolated var isInTrash: Bool { pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" } }
}

/// A haptic that confirms or explains something the user did. Only iPhone plays them; elsewhere
/// they do nothing.
enum Haptic {
    /// Something finished as asked: a copy, an export, a query.
    case success
    /// Something couldn't be done, and a notice says why.
    case warning
    /// A query failed.
    case error
    /// The rows on screen were replaced by others, as when following a foreign key.
    case impact
    /// A choice changed, such as the sort or Back to the previous place.
    case selection
}

extension Binding where Value: Equatable {
    /// The same binding, playing `haptic` when a control sets a new value. Changes made in code,
    /// such as restoring a window, play nothing.
    func playing(_ haptic: Haptic) -> Binding<Value> {
        Binding {
            wrappedValue
        } set: { newValue in
            if newValue != wrappedValue { Platform.play(haptic) }
            wrappedValue = newValue
        }
    }
}

/// The system services Tablet uses that differ between AppKit and UIKit.
enum Platform {
    /// Puts `text` on the clipboard as plain text, and also as `type` if given. On iPhone, a
    /// haptic confirms it.
    static func copy(_ text: String, as type: UTType? = nil) {
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let type {
            pasteboard.setString(text, forType: NSPasteboard.PasteboardType(type.identifier))
        }
        #else
        var item: [String: Any] = [UTType.utf8PlainText.identifier: text]
        if let type { item[type.identifier] = text }
        UIPasteboard.general.items = [item]
        play(.success)
        #endif
    }

    /// Plays `haptic` on iPhone.
    static func play(_ haptic: Haptic) {
        #if os(iOS)
        switch haptic {
        case .success: UINotificationFeedbackGenerator().notificationOccurred(.success)
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .error: UINotificationFeedbackGenerator().notificationOccurred(.error)
        case .impact: UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        case .selection: UISelectionFeedbackGenerator().selectionChanged()
        }
        #endif
    }

    /// Signals that something couldn't be done: the alert sound on the Mac, a haptic on iPhone.
    static func beep() {
        #if os(macOS)
        NSSound.beep()
        #elseif os(iOS)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        #endif
    }

    #if !os(macOS)
    /// Puts the onscreen keyboard away, for a tap that ends typing.
    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    #endif

    /// Asks VoiceOver to read `message` now.
    static func announce(_ message: String) {
        #if os(macOS)
        NSAccessibility.post(
            element: NSApp.mainWindow ?? NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        #else
        var announcement = AttributedString(message)
        announcement.accessibilitySpeechAnnouncementPriority = .high
        AccessibilityNotification.Announcement(announcement).post()
        #endif
    }

    /// Whether the user asked for more contrast in Accessibility settings.
    static var increasesContrast: Bool {
        #if os(macOS)
        NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        #else
        UIAccessibility.isDarkerSystemColorsEnabled
        #endif
    }
}

extension View {
    /// A button that reads as a link: AppKit's link style on the Mac, borderless elsewhere.
    @ViewBuilder func linkButtonStyle() -> some View {
        #if os(macOS)
        buttonStyle(.link)
        #else
        buttonStyle(.borderless)
        #endif
    }
}

extension View {
    /// Liquid Glass behind a floating panel. On Apple Vision Pro, the system's glass background.
    func panelGlass(in shape: some InsettableShape) -> some View {
        #if os(visionOS)
        glassBackgroundEffect(in: shape)
        #else
        glassEffect(.regular, in: shape)
        #endif
    }
}

#if !os(macOS)
extension View {
    /// The main action in a toolbar: tinted glass, or on Apple Vision Pro a bordered button.
    @ViewBuilder func prominentToolbarButton() -> some View {
        #if os(visionOS)
        buttonStyle(.borderedProminent)
        #else
        buttonStyle(.glassProminent)
        #endif
    }
}
#endif

extension View {
    /// The window's subtitle, where the platform shows one: not on Apple Vision Pro.
    @ViewBuilder func windowSubtitle(_ subtitle: String) -> some View {
        #if os(visionOS)
        self
        #else
        navigationSubtitle(subtitle)
        #endif
    }
}
