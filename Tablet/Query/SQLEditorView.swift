#if os(macOS)
import AppKit
import SQLiteCore
import SwiftUI

/// A query's text: SQL colored as it's typed, names completed with Esc (and offered after a
/// `.`), and an undo history of its own.
struct SQLEditorView: NSViewRepresentable {
    var editor: QueryEditor
    /// The names to complete with.
    var catalog: () -> SQLCompletionCatalog?

    static let font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = SQLTextView(frame: .zero)
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.inlinePredictionType = .no
        textView.writingToolsBehavior = .none
        textView.font = Self.font
        textView.typingAttributes = [.font: Self.font, .foregroundColor: NSColor.textColor]
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(String(localized: "SQL"))
        textView.delegate = context.coordinator
        textView.textStorage?.delegate = context.coordinator

        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        context.coordinator.textView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let textView = coordinator.textView else { return }
        textView.catalog = catalog
        coordinator.editor = editor
        if coordinator.shownEditor !== editor {
            coordinator.shownEditor = editor
            coordinator.appliedReplacement = editor.replacement?.id
            coordinator.isLoading = true
            textView.string = editor.sql
            let length = (editor.sql as NSString).length
            let selection = NSIntersectionRange(editor.selectedRange, NSRange(location: 0, length: length))
            textView.setSelectedRange(selection.location == NSNotFound ? NSRange(location: length, length: 0) : selection)
            textView.scrollRangeToVisible(textView.selectedRange())
            coordinator.isLoading = false
        }
        if let replacement = editor.replacement, replacement.id != coordinator.appliedReplacement {
            coordinator.appliedReplacement = replacement.id
            if textView.string != replacement.text {
                let all = NSRange(location: 0, length: (textView.string as NSString).length)
                // shouldChange/didChange around the edit make it one undoable change.
                if textView.shouldChangeText(in: all, replacementString: replacement.text) {
                    textView.replaceCharacters(in: all, with: replacement.text)
                    textView.didChangeText()
                    textView.setSelectedRange(NSRange(location: replacement.cursor ?? (replacement.text as NSString).length, length: 0))
                }
            }
        }
        textView.squiggles.ranges = editor.diagnostics.map { NSRange($0.range) }
        if editor.focusRequests != coordinator.focusRequests {
            coordinator.focusRequests = editor.focusRequests
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
        weak var textView: SQLTextView?
        var editor: QueryEditor?
        weak var shownEditor: QueryEditor?
        var appliedReplacement: UUID?
        var focusRequests = 0
        /// Set while the text is swapped for another query's, which isn't an edit.
        var isLoading = false

        func textDidChange(_ notification: Notification) {
            guard !isLoading, let textView else { return }
            editor?.sql = textView.string
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !isLoading, let textView else { return }
            editor?.selectedRange = textView.selectedRange()
        }

        func undoManager(for view: NSTextView) -> UndoManager? {
            editor?.undoManager
        }

        func textStorage(
            _ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions, range editedRange: NSRange,
            changeInLength delta: Int
        ) {
            guard editedMask.contains(.editedCharacters) else { return }
            SQLHighlighter.color(textStorage, font: SQLEditorView.font)
        }
    }
}

/// The text view behind ``SQLEditorView``, with SQL-aware completion.
final class SQLTextView: NSTextView {
    var catalog: () -> SQLCompletionCatalog? = { nil }
    private var typedDot = false
    /// Where the space is that came with the last completion, until something else is typed.
    private var addedSpace: Int?
    lazy var squiggles = Squiggles(textView: self)

    override func layout() {
        super.layout()
        squiggles.draw()
    }

    /// What's typed of the word before the cursor, with its opening `"` if it has one.
    override var rangeForUserCompletion: NSRange {
        NSRange(SQLCompletionCatalog.partialWord(in: string, at: NSMaxRange(selectedRange())))
    }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        // The space after a name is added once it's chosen. In the list, typing on would follow it.
        let results = completions(at: NSMaxRange(charRange)).map { $0.text.hasSuffix(" ") ? String($0.text.dropLast()) : $0.text }
        index.pointee = 0
        return results.isEmpty ? nil : results
    }

    private func completions(at cursor: Int) -> [SQLCompletion] {
        catalog()?.completions(in: string, at: cursor, style: .menu, limit: 200) ?? []
    }

    /// Esc offers completions. NSTextView would otherwise pass it up the responder chain.
    override func cancelOperation(_ sender: Any?) {
        complete(sender)
    }

    override func insertCompletion(_ word: String, forPartialWordRange charRange: NSRange, movement: Int, isFinal: Bool) {
        let isChosen = isFinal && [NSTextMovement.return.rawValue, NSTextMovement.tab.rawValue].contains(movement)
        // Before the first item was tried in the text, this is what would have gone there.
        let text = isChosen ? chosenText(for: word, at: charRange) : word
        super.insertCompletion(text, forPartialWordRange: charRange, movement: movement, isFinal: isFinal)
        if text != word { addedSpace = NSMaxRange(selectedRange()) - 1 }
    }

    /// `word` with a space, unless what follows it makes that wrong.
    private func chosenText(for word: String, at range: NSRange) -> String {
        let end = NSMaxRange(selectedRange())
        let next = end < (string as NSString).length ? (string as NSString).substring(with: NSRange(location: end, length: 1)) : "\n"
        return word.hasSuffix("(") || word.hasSuffix(".") || " \t,;.()".contains(next) ? word : word + " "
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        typedDot = (string as? String) == "."
        // A comma goes right after the name, in place of the space that came with it.
        if let space = addedSpace, let typed = string as? String, SQLTextView.replacesSpace(typed),
            selectedRange() == NSRange(location: space + 1, length: 0), replacementRange.location == NSNotFound
        {
            addedSpace = nil
            return super.insertText(string, replacementRange: NSRange(location: space, length: 1))
        }
        addedSpace = nil
        super.insertText(string, replacementRange: replacementRange)
    }

    override func didChangeText() {
        super.didChangeText()
        guard typedDot else { return }
        typedDot = false
        // After `orders.` offer the table's columns, if there are any to offer.
        guard !completions(at: NSMaxRange(selectedRange())).isEmpty else { return }
        DispatchQueue.main.async { [weak self] in self?.complete(nil) }
    }
}
#endif
