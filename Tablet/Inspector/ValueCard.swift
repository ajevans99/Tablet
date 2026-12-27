import SwiftUI

#if !os(macOS)
import UIKit
#endif

/// The card the inspector's value is in on iPhone, like the sections of the list below it.
struct ValueCard: ViewModifier {
    /// From the card's edge to its text, as in a list.
    static let inset: CGFloat = 20
    /// The height of a row with one line of text, as in a list.
    static let rowHeight: CGFloat = 52

    /// From the sheet's edge to the card: the system's margin, which lists have too. It's wider on
    /// larger iPhones, where `scenePadding` isn't.
    static var margin: CGFloat {
        #if os(macOS)
        inset
        #else
        let windows = UIApplication.shared.connectedScenes.lazy.compactMap { ($0 as? UIWindowScene)?.keyWindow }
        return windows.first?.rootViewController?.systemMinimumLayoutMargins.leading ?? 16
        #endif
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        content
        #else
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(.rect(cornerRadius: 26))
        #endif
    }
}

/// A row under the value in its card that goes somewhere, such as the row a key refers to.
struct CardRow<Content: View>: View {
    var systemImage: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                content.frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: systemImage)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 6)
            .frame(minHeight: ValueCard.rowHeight)
        }
        .padding(.horizontal, ValueCard.inset)
        .contentShape(.rect)
    }
}

/// The space around text in a card, where it's in one.
struct CardPadding: ViewModifier {
    static let vertical: CGFloat = 15

    var isOn = true
    var edges = Edge.Set.all

    func body(content: Content) -> some View {
        content
            .padding(edges.intersection(.horizontal), isOn ? ValueCard.inset : 0)
            .padding(edges.intersection(.vertical), isOn ? Self.vertical : 0)
    }
}
