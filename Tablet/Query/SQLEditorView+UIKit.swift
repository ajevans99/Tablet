#if !os(macOS)
import SQLiteCore
import SwiftUI
import UIKit

/// A query's text on iPhone, iPad and Apple Vision Pro: SQL colored as it's typed, what can come
/// next in a bar over its bottom edge, and an undo history of its own.
struct SQLEditorView: UIViewRepresentable {
    var editor: QueryEditor
    /// The names to complete with.
    var catalog: () -> SQLCompletionCatalog?
    /// How much of the editor's bottom something covers, such as a sheet.
    var bottomInset: CGFloat = 0
    /// Called with the height of the text when it changes.
    var onTextHeightChange: ((CGFloat) -> Void)?

    #if os(visionOS)
    private static let baseFont = UIFont.monospacedSystemFont(ofSize: 17, weight: .regular)
    #else
    private static let baseFont = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
    #endif
    static var font: UIFont { UIFontMetrics(forTextStyle: .body).scaledFont(for: baseFont) }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> SQLEditorHost {
        let host = SQLEditorHost()
        let textView = host.textView
        textView.autocorrectionType = .no
        textView.autocapitalizationType = .none
        textView.spellCheckingType = .no
        textView.smartQuotesType = .no
        textView.smartDashesType = .no
        textView.smartInsertDeleteType = .no
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.dataDetectorTypes = []
        textView.keyboardType = .asciiCapable
        textView.isFindInteractionEnabled = true
        textView.alwaysBounceVertical = true
        #if !os(visionOS)
        textView.keyboardDismissMode = .interactive
        #endif
        textView.font = Self.font
        textView.typingAttributes = [.font: Self.font, .foregroundColor: SQLHighlighter.textColor]
        textView.textContainerInset = UIEdgeInsets(top: 10, left: 8, bottom: 10, right: 8)
        textView.backgroundColor = .systemBackground
        textView.accessibilityLabel = String(localized: "SQL")
        textView.delegate = context.coordinator
        textView.textStorage.delegate = context.coordinator
        textView.completionBar.onChoose = { [weak textView] completion in textView?.insertCompletion(completion) }
        context.coordinator.textView = textView
        return host
    }

    func updateUIView(_ host: SQLEditorHost, context: Context) {
        let textView = host.textView
        let coordinator = context.coordinator
        textView.coveredHeight = bottomInset
        textView.onTextHeightChange = onTextHeightChange
        textView.catalog = catalog
        textView.editorUndoManager = editor.undoManager
        textView.onShowsCompletionsChange = { [weak editor] in editor?.showsCompletions = $0 }
        coordinator.editor = editor
        if coordinator.shownEditor !== editor {
            coordinator.shownEditor = editor
            coordinator.appliedReplacement = editor.replacement?.id
            coordinator.isLoading = true
            textView.text = editor.sql
            let length = (editor.sql as NSString).length
            // Not NSIntersectionRange, which puts a cursor at the end of the text at its start.
            let start = min(editor.selectedRange.location, length)
            textView.selectedRange = NSRange(location: start, length: min(editor.selectedRange.length, length - start))
            textView.scrollRangeToVisible(textView.selectedRange)
            coordinator.isLoading = false
            textView.updateCompletions()
        }
        if let replacement = editor.replacement, replacement.id != coordinator.appliedReplacement {
            coordinator.appliedReplacement = replacement.id
            if textView.text != replacement.text {
                textView.replaceText(with: replacement.text, cursor: replacement.cursor)
            }
        }
        textView.squiggles.ranges = editor.diagnostics.map { NSRange($0.range) }
        if editor.focusRequests != editor.metFocusRequests {
            editor.metFocusRequests = editor.focusRequests
            Task { textView.becomeFirstResponder() }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate, NSTextStorageDelegate {
        weak var textView: SQLTextView?
        var editor: QueryEditor?
        weak var shownEditor: QueryEditor?
        var appliedReplacement: UUID?
        /// Set while the text is swapped for another query's, which isn't an edit.
        var isLoading = false

        func textViewDidChange(_ textView: UITextView) {
            guard !isLoading else { return }
            editor?.sql = textView.text
            self.textView?.updateCompletions()
        }

        /// A comma goes right after the name, in place of the space that came with it.
        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            guard let view = self.textView, let space = view.addedSpace else { return true }
            view.addedSpace = nil
            guard SQLTextView.replacesSpace(text), range == NSRange(location: space + 1, length: 0) else { return true }
            view.replace(NSRange(location: space, length: 1), with: text)
            return false
        }

        func textViewDidBeginEditing(_ textView: UITextView) { editor?.isFocused = true }

        func textViewDidEndEditing(_ textView: UITextView) { editor?.isFocused = false }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard !isLoading else { return }
            editor?.selectedRange = textView.selectedRange
            self.textView?.updateCompletions()
        }

        func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            SQLHighlighter.color(textStorage, font: SQLEditorView.font)
        }
    }
}

/// Holds the editor's text view, and floating over its bottom edge, what can come next. It's here
/// rather than in the keyboard's accessory so it doesn't cover the window's bottom bar when a
/// hardware keyboard is in use.
final class SQLEditorHost: UIView {
    // The designated initializer; the `usingTextLayoutManager:` factory skips this class's stored
    // properties. A nil text container means TextKit 2.
    let textView = SQLTextView(frame: .zero, textContainer: nil)

    override init(frame: CGRect) {
        super.init(frame: frame)
        let bar = textView.completionBar
        textView.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(textView)
        addSubview(bar)
        let fullWidth = bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: CompletionBar.margin)
        fullWidth.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bar.centerXAnchor.constraint(equalTo: centerXAnchor),
            bar.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: CompletionBar.margin),
            fullWidth,
            bar.widthAnchor.constraint(lessThanOrEqualToConstant: 640),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -CompletionBar.margin),
            textView.bottomAnchor.constraint(equalTo: bottomAnchor),
            textView.leadingAnchor.constraint(equalTo: leadingAnchor),
            textView.trailingAnchor.constraint(equalTo: trailingAnchor),
            textView.topAnchor.constraint(equalTo: topAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// The text view behind ``SQLEditorView``. Offers what fits at the cursor in ``completionBar``.
final class SQLTextView: UITextView {
    var catalog: () -> SQLCompletionCatalog? = { nil }
    /// The query's own undo history, so switching queries doesn't mix their edits.
    weak var editorUndoManager: UndoManager?
    let completionBar = CompletionBar()
    var onShowsCompletionsChange: ((Bool) -> Void)?
    /// Where the space is that came with the last completion, until something else is typed.
    var addedSpace: Int?
    lazy var squiggles = Squiggles(textView: self)
    var coveredHeight: CGFloat = 0 {
        didSet { if coveredHeight != oldValue { updateBottomInset() } }
    }
    var onTextHeightChange: ((CGFloat) -> Void)?
    private var reportedTextHeight: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        squiggles.draw()
        let height = contentSize.height
        guard height != reportedTextHeight, bounds.width > 0 else { return }
        reportedTextHeight = height
        // After this layout pass, which SwiftUI may be running.
        Task { onTextHeightChange?(height) }
    }

    override var undoManager: UndoManager? { editorUndoManager ?? super.undoManager }

    /// Offers what fits at the cursor, or nothing while text is selected.
    func updateCompletions() {
        let wasHidden = completionBar.isHidden
        completionBar.completions = currentCompletions()
        updateBottomInset()
        guard completionBar.isHidden != wasHidden else { return }
        // Not while SwiftUI may be updating this view.
        Task { onShowsCompletionsChange?(!completionBar.isHidden) }
    }

    private func updateBottomInset() {
        let inset = max(completionBar.isHidden ? 0 : CompletionBar.height + 2 * CompletionBar.margin, coveredHeight)
        guard contentInset.bottom != inset else { return }
        contentInset.bottom = inset
        verticalScrollIndicatorInsets.bottom = inset
        if inset > 0 { scrollRangeToVisible(selectedRange) }
    }

    private func currentCompletions() -> [SQLCompletion] {
        // As in the highlighter, a huge paste shouldn't slow every keystroke.
        guard isFirstResponder, selectedRange.length == 0, textStorage.length < 200_000 else { return [] }
        return catalog()?.completions(in: text, at: selectedRange.location, style: .taps, limit: 24) ?? []
    }

    override func becomeFirstResponder() -> Bool {
        defer { updateCompletions() }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { updateCompletions() }
        return super.resignFirstResponder()
    }

    /// Replaces all of the text as one undoable edit, with the cursor at `cursor` or the end.
    ///
    /// Not with `replace(_:withText:)`, which curls straight quotes when the view isn't focused,
    /// whatever `smartQuotesType` is, and SQLite can't read those.
    func replaceText(with replacement: String, cursor: Int? = nil) {
        let original = textStorage.string
        let originalCursor = selectedRange.location
        undoManager?.registerUndo(withTarget: self) { $0.replaceText(with: original, cursor: originalCursor) }
        inputDelegate?.textWillChange(self)
        textStorage.replaceCharacters(in: NSRange(location: 0, length: textStorage.length), with: replacement)
        let length = textStorage.length
        selectedRange = NSRange(location: min(cursor ?? length, length), length: 0)
        inputDelegate?.textDidChange(self)
        delegate?.textViewDidChange?(self)
    }

    func insertCompletion(_ completion: SQLCompletion) {
        replace(NSRange(completion.replacing), with: completion.text)
        addedSpace = completion.text.hasSuffix(" ") ? completion.replacing.lowerBound + completion.text.utf16.count - 1 : nil
        Platform.play(.selection)
    }

    func replace(_ range: NSRange, with text: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location), let end = position(from: start, offset: range.length),
            let textRange = textRange(from: start, to: end)
        else { return }
        replace(textRange, withText: text)
    }
}

/// What can come next in the SQL: a row of glass to tap, hidden when there's nothing to offer.
final class CompletionBar: UIView {
    static let height: CGFloat = 48
    static let margin: CGFloat = 8

    var onChoose: ((SQLCompletion) -> Void)?
    var completions: [SQLCompletion] = [] {
        didSet {
            guard completions != oldValue else { return }
            update()
        }
    }

    private let glass: UIVisualEffectView
    private let scrollView = UIScrollView()
    private let stack = UIStackView()
    /// Reused, since the completions change with every key.
    private var buttons: [UIButton] = []

    init() {
        #if os(visionOS)
        glass = UIVisualEffectView(effect: UIBlurEffect(style: .systemThickMaterial))
        #else
        glass = UIVisualEffectView(effect: UIGlassEffect(style: .regular))
        #endif
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height))
        isHidden = true
        glass.cornerConfiguration = .capsule()
        glass.clipsToBounds = true
        scrollView.showsHorizontalScrollIndicator = false
        stack.axis = .horizontal
        for (view, parent) in [(glass, self), (scrollView, glass.contentView), (stack, scrollView)] as [(UIView, UIView)] {
            view.translatesAutoresizingMaskIntoConstraints = false
            parent.addSubview(view)
        }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            glass.leadingAnchor.constraint(equalTo: leadingAnchor),
            glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor),
            glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: glass.contentView.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: glass.contentView.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: glass.contentView.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: glass.contentView.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor),
        ])
        accessibilityLabel = String(localized: "Completions")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func update() {
        while buttons.count < completions.count {
            let index = buttons.count
            let button = UIButton(
                primaryAction: UIAction { [weak self] _ in
                    guard let self, completions.indices.contains(index) else { return }
                    onChoose?(completions[index])
                })
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
            button.isPointerInteractionEnabled = true
            buttons.append(button)
            stack.addArrangedSubview(button)
        }
        for (index, button) in buttons.enumerated() {
            button.isHidden = index >= completions.count
            if index < completions.count { button.configuration = Self.configuration(for: completions[index]) }
        }
        isHidden = completions.isEmpty
        scrollView.contentOffset = .zero
    }

    private static func configuration(for completion: SQLCompletion) -> UIButton.Configuration {
        var configuration = UIButton.Configuration.plain()
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .monospacedSystemFont(ofSize: completion.kind == .symbol ? 19 : 15, weight: .regular), maximumPointSize: 24)
        let title = NSTextStorage(string: completion.label)
        switch completion.kind {
        case .keyword, .join: SQLHighlighter.color(title, font: font)
        default: title.setAttributes([.font: font, .foregroundColor: UIColor.label], range: NSRange(location: 0, length: title.length))
        }
        configuration.attributedTitle = AttributedString(title)
        configuration.titleLineBreakMode = .byTruncatingTail
        if completion.kind == .table {
            configuration.image = UIImage(systemName: "tablecells")
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(font: font, scale: .small)
            configuration.imagePadding = 5
            configuration.baseForegroundColor = .secondaryLabel
        }
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10)
        return configuration
    }
}
#endif
