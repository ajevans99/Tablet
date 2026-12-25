#if !os(macOS)
import SQLiteCore
import SwiftUI
import UIKit

/// A query's text on iPhone, iPad and Apple Vision Pro: SQL colored as it's typed, names offered
/// in a bar below it, and an undo history of its own.
struct SQLEditorView: UIViewRepresentable {
    var editor: QueryEditor
    /// Completions for the identifier being typed, the name before its `.`, and the statement.
    var completions: (_ partial: String, _ qualifier: String?, _ statement: String) -> [String]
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
        textView.completionProvider = completions
        textView.editorUndoManager = editor.undoManager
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

/// Holds the editor's text view, and over its bottom edge, the names that complete what's being
/// typed. They're here rather than above the keyboard so they don't cover the window's bottom bar
/// when a hardware keyboard is in use.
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
        NSLayoutConstraint.activate([
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: bottomAnchor),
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

/// The text view behind ``SQLEditorView``. Offers table and column names for the identifier
/// before the cursor in ``completionBar``.
final class SQLTextView: UITextView {
    var completionProvider: ((String, String?, String) -> [String])?
    /// The query's own undo history, so switching queries doesn't mix their edits.
    weak var editorUndoManager: UndoManager?
    let completionBar = CompletionBar()
    var coveredHeight: CGFloat = 0 {
        didSet { if coveredHeight != oldValue { updateBottomInset() } }
    }
    var onTextHeightChange: ((CGFloat) -> Void)?
    private var reportedTextHeight: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let height = contentSize.height
        guard height != reportedTextHeight, bounds.width > 0 else { return }
        reportedTextHeight = height
        // After this layout pass, which SwiftUI may be running.
        Task { onTextHeightChange?(height) }
    }

    override var undoManager: UndoManager? { editorUndoManager ?? super.undoManager }

    /// Offers names for the identifier before the cursor, or nothing while text is selected.
    func updateCompletions() {
        completionBar.completions = currentCompletions()
        updateBottomInset()
    }

    private func updateBottomInset() {
        let inset = max(completionBar.isHidden ? 0 : CompletionBar.height, coveredHeight)
        guard contentInset.bottom != inset else { return }
        contentInset.bottom = inset
        verticalScrollIndicatorInsets.bottom = inset
        if inset > 0 { scrollRangeToVisible(selectedRange) }
    }

    private func currentCompletions() -> [String] {
        guard isFirstResponder, let completionProvider, selectedRange.length == 0, let text else { return [] }
        let range = SQLCompletionContext.partialRange(endingAt: selectedRange.location, in: text as NSString)
        let context = SQLCompletionContext(range: range, in: text)
        // Only once something is typed, or right after `orders.`.
        guard !context.partial.isEmpty || context.qualifier != nil else { return [] }
        let candidates = context.candidates(from: completionProvider)
        // Nothing to offer once the word is complete.
        if candidates.count == 1, candidates[0].caseInsensitiveCompare(context.partial) == .orderedSame { return [] }
        return Array(candidates.prefix(30))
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

    /// Replaces the identifier before the cursor with `completion`.
    func insertCompletion(_ completion: String) {
        guard let text else { return }
        let range = SQLCompletionContext.partialRange(endingAt: selectedRange.location, in: text as NSString)
        guard let start = position(from: beginningOfDocument, offset: range.location),
            let end = position(from: start, offset: range.length),
            let textRange = textRange(from: start, to: end)
        else { return }
        replace(textRange, withText: completion)
    }
}

/// Completions for what's being typed: a row of names to tap, hidden when there are none.
final class CompletionBar: UIView {
    static let height: CGFloat = 44

    var onChoose: ((String) -> Void)?
    var completions: [String] = [] {
        didSet {
            guard completions != oldValue else { return }
            rebuild()
        }
    }

    private let scrollView = UIScrollView()
    private let stack = UIStackView()

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: Self.height))
        isHidden = true
        backgroundColor = .systemBackground
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .horizontal
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scrollView)
        scrollView.addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor, constant: -8),
            stack.centerYAnchor.constraint(equalTo: scrollView.frameLayoutGuide.centerYAnchor),
        ])
        accessibilityLabel = String(localized: "Completions")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func rebuild() {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        for completion in completions {
            var configuration = UIButton.Configuration.gray()
            configuration.title = completion
            configuration.titleLineBreakMode = .byTruncatingTail
            configuration.cornerStyle = .capsule
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 12, bottom: 5, trailing: 12)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var attributes = attributes
                attributes.font = UIFont.monospacedSystemFont(ofSize: 15, weight: .regular)
                return attributes
            }
            let button = UIButton(
                configuration: configuration,
                primaryAction: UIAction { [weak self] _ in self?.onChoose?(completion) })
            button.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(button)
        }
        isHidden = completions.isEmpty
        scrollView.contentOffset = .zero
    }
}
#endif
