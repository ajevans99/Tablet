import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
import AppKit

typealias PlatformFont = NSFont
typealias PlatformColor = NSColor
typealias PlatformImage = NSImage
#else
import UIKit

typealias PlatformFont = UIFont
typealias PlatformColor = UIColor
typealias PlatformImage = UIImage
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
}

/// The system services Tablet uses that differ between AppKit and UIKit.
enum Platform {
    /// Puts `text` on the clipboard as plain text, and also as `type` if given.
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
