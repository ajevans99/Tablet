#if !os(macOS)
import SwiftUI

/// Behind the title and document browser when Tablet opens on iPhone, iPad and Apple Vision Pro:
/// faint ruled rows over the app's colors.
enum LaunchBackground {
    static var style: some ShapeStyle {
        LinearGradient(colors: [.accentColor.opacity(0.9), .accentColor.opacity(0.55)], startPoint: .top, endPoint: .bottom)
    }

    struct Rules: View {
        var body: some View {
            Canvas { context, size in
                let rowHeight: CGFloat = 34
                var y = rowHeight
                while y < size.height {
                    context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(.white.opacity(0.12)))
                    y += rowHeight
                }
                for x in stride(from: size.width * 0.22, to: size.width, by: size.width * 0.26) {
                    context.fill(Path(CGRect(x: x, y: 0, width: 1, height: size.height)), with: .color(.white.opacity(0.08)))
                }
            }
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}
#endif
