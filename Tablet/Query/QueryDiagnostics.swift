import SQLiteCore
import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

extension SQLTextView {
    /// Whether `typed` belongs right after a name, so it takes the place of the space that came with a
    /// completion. A space does too, since there's one already.
    static func replacesSpace(_ typed: String) -> Bool { [",", ";", ")", ".", " "].contains(typed) }
}

/// Wavy underlines in a text view, under what SQLite won't accept.
///
/// `NSUnderlineStyle` has no wavy one, and the one that spell checking draws is only on the Mac, so
/// this draws its own from where the text is laid out.
final class Squiggles {
    var ranges: [NSRange] = [] {
        didSet { if ranges != oldValue { draw() } }
    }

    private weak var textView: SQLTextView?
    private let view = SquiggleView()

    init(textView: SQLTextView) {
        self.textView = textView
        textView.addSubview(view)
    }

    func draw() {
        guard let textView else { return }
        guard !ranges.isEmpty, let layout = textView.textLayoutManager, let content = layout.textContentManager else {
            view.show(nil)
            return
        }
        #if os(macOS)
        let origin = textView.textContainerOrigin
        let drop: CGFloat = 2.5
        #else
        let origin = CGPoint(x: textView.textContainerInset.left, y: textView.textContainerInset.top)
        let drop: CGFloat = 3.5
        #endif
        let path = CGMutablePath()
        for range in ranges {
            guard let start = content.location(content.documentRange.location, offsetBy: range.location),
                let end = content.location(start, offsetBy: range.length), let textRange = NSTextRange(location: start, end: end)
            else { continue }
            layout.ensureLayout(for: textRange)
            layout.enumerateTextSegments(in: textRange, type: .standard, options: []) { _, frame, baseline, _ in
                Self.addSquiggle(
                    to: path, from: frame.minX + origin.x, to: max(frame.maxX, frame.minX + 8) + origin.x, y: frame.minY + baseline + origin.y + drop)
                return true
            }
        }
        view.frame = CGRect(origin: .zero, size: CGSize(width: textView.bounds.width, height: max(path.boundingBox.maxY + 4, 1)))
        view.show(path)
    }

    private static func addSquiggle(to path: CGMutablePath, from start: CGFloat, to end: CGFloat, y: CGFloat) {
        let step: CGFloat = 2.5
        path.move(to: CGPoint(x: start, y: y))
        var x = start
        var isUp = true
        while x < end {
            let next = min(x + step, end)
            path.addQuadCurve(to: CGPoint(x: next, y: y), control: CGPoint(x: (x + next) / 2, y: y + (isUp ? -3 : 3)))
            x = next
            isUp.toggle()
        }
    }
}

/// Draws the underlines, and lets clicks through to the text.
private final class SquiggleView: PlatformView {
    private let shape = CAShapeLayer()

    init() {
        super.init(frame: .zero)
        shape.fillColor = nil
        shape.lineWidth = 1.3
        shape.lineCap = .round
        // Moving with the text, not after it.
        shape.actions = ["path": NSNull(), "position": NSNull(), "bounds": NSNull()]
        #if os(macOS)
        wantsLayer = true
        layer?.addSublayer(shape)
        #else
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        #endif
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func show(_ path: CGPath?) {
        shape.strokeColor = PlatformColor.systemRed.cgColor
        shape.path = path
        isHidden = path == nil
    }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    #endif
}

/// What's wrong at the cursor, over the bottom of the editor, with a button that corrects it.
struct DiagnosticOverlay: ViewModifier {
    var query: QueryEditor
    var isHidden = false
    /// Whether what failed to run is here too, because the results that say so are out of sight.
    var includesFailure = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if !isHidden, let diagnostic = query.currentDiagnostic, includesFailure || diagnostic != query.failure {
                    DiagnosticView(query: query, diagnostic: diagnostic)
                        .padding(.horizontal, 8)
                        .padding(.bottom, bottomPadding)
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                }
            }
            .animation(.easeOut(duration: 0.2), value: query.currentDiagnostic)
    }

    private var bottomPadding: CGFloat {
        #if os(macOS)
        8
        #else
        query.showsCompletions ? CompletionBar.height + 2 * CompletionBar.margin : CompletionBar.margin
        #endif
    }
}

private struct DiagnosticView: View {
    var query: QueryEditor
    var diagnostic: SQLDiagnostic

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            Text(diagnostic.message)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            FixButton(query: query, diagnostic: diagnostic)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                #if os(macOS)
            .controlSize(.small)
                #endif
        }
        .font(.callout)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .frame(minHeight: 44)
        .frame(maxWidth: 560)
        .panelGlass(in: .rect(cornerRadius: 22))
        .accessibilityElement(children: .contain)
    }
}

/// Corrects what `diagnostic` is about, if Tablet knows how.
struct FixButton: View {
    var query: QueryEditor
    var diagnostic: SQLDiagnostic?

    var body: some View {
        if let fix = diagnostic?.fix {
            Button(fix.title) {
                query.apply(fix)
                Platform.play(.success)
            }
            .fixedSize()
        }
    }
}
