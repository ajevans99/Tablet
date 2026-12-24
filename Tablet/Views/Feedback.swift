import SwiftUI

/// A spinner that shows only once loading has taken long enough to notice, then fades in, so a
/// quick load doesn't flash one.
struct DelayedProgressView: View {
    var title: LocalizedStringKey?
    var delay: Duration
    @State private var isShowing = false

    init(_ title: LocalizedStringKey? = nil, delay: Duration = .milliseconds(250)) {
        self.title = title
        self.delay = delay
    }

    var body: some View {
        Group {
            if let title {
                ProgressView(title)
            } else {
                ProgressView()
            }
        }
        .opacity(isShowing ? 1 : 0)
        .task {
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            withAnimation(.easeIn(duration: 0.2)) { isShowing = true }
        }
    }
}

extension View {
    /// Plays `effect` once on the view's symbols just after it appears, to draw the eye to
    /// something that came into view, such as an error. Nothing plays under Reduce Motion.
    func symbolEffectOnAppear<Effect: SymbolEffect & DiscreteSymbolEffect>(_ effect: Effect) -> some View {
        modifier(AppearingSymbolEffect(effect: effect))
    }
}

private struct AppearingSymbolEffect<Effect: SymbolEffect & DiscreteSymbolEffect>: ViewModifier {
    var effect: Effect
    @State private var plays = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .symbolEffect(effect, value: plays)
            .task {
                // After the first frame, or the effect would have no change to play for.
                guard !reduceMotion, (try? await Task.sleep(for: .milliseconds(150))) != nil else { return }
                plays += 1
            }
    }
}

/// A button that copies text, then says "Copied" with a checkmark for a moment. It keeps the
/// width of the wider label, so nothing beside it moves.
struct CopyButton: View {
    var title: LocalizedStringKey
    var text: () -> String
    @State private var copies = 0
    @State private var showsCopied = false

    init(_ title: LocalizedStringKey, text: @escaping () -> String) {
        self.title = title
        self.text = text
    }

    var body: some View {
        Button {
            Platform.copy(text())
            copies += 1
        } label: {
            ZStack {
                Text(title)
                    .opacity(showsCopied ? 0 : 1)
                Label("Copied", systemImage: "checkmark")
                    .labelStyle(.titleAndIcon)
                    .opacity(showsCopied ? 1 : 0)
            }
            .accessibilityHidden(true)
        }
        .accessibilityLabel(showsCopied ? Text("Copied") : Text(title))
        .task(id: copies) {
            guard copies > 0 else { return }
            withAnimation(.snappy(duration: 0.2)) { showsCopied = true }
            guard (try? await Task.sleep(for: .seconds(1.5))) != nil else { return }
            withAnimation(.snappy(duration: 0.3)) { showsCopied = false }
        }
    }
}
