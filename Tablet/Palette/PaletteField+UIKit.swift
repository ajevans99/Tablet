#if !os(macOS)
import SwiftUI

/// The palette's text field on iPhone, iPad and Apple Vision Pro. Takes the keyboard when the
/// palette appears; with a hardware keyboard, ↑, ↓, Return and Esc reach the palette.
struct PaletteField: View {
    @Binding var text: String
    var prompt: String
    var onMove: (Int) -> Void
    var onSubmit: () -> Void
    var onCancel: () -> Void
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(prompt, text: $text)
            .font(.title3)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.go)
            .focused($isFocused)
            .onSubmit(onSubmit)
            .onKeyPress(.upArrow) {
                onMove(-1)
                return .handled
            }
            .onKeyPress(.downArrow) {
                onMove(1)
                return .handled
            }
            .onKeyPress(.escape) {
                onCancel()
                return .handled
            }
            .onAppear { isFocused = true }
            .accessibilityLabel("Jump to")
            .accessibilityHint("Choose an item below, or press Return to open the first one.")
    }
}
#endif
