import AppKit
import SQLiteCore
import SwiftUI

/// A query's text: SQL colored as it's typed, names completed with Esc (and offered after a
/// `.`), and an undo history of its own.
struct SQLEditorView: NSViewRepresentable {
    var editor: QueryEditor
    /// Completions for the identifier being typed, the name before its `.`, and the statement.
    var completions: (_ partial: String, _ qualifier: String?, _ statement: String) -> [String]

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
        textView.completionProvider = completions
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
                    textView.setSelectedRange(NSRange(location: (replacement.text as NSString).length, length: 0))
                }
            }
        }
        if editor.focusRequests != coordinator.focusRequests {
            coordinator.focusRequests = editor.focusRequests
            DispatchQueue.main.async { textView.window?.makeFirstResponder(textView) }
        }
    }

    /// Colors `storage` by token, in the editor's font.
    static func highlight(_ storage: NSTextStorage) {
        let text = storage.string
        let length = (text as NSString).length
        storage.setAttributes([.font: font, .foregroundColor: NSColor.textColor], range: NSRange(location: 0, length: length))
        // A huge paste stays plain rather than slowing every keystroke.
        guard length < 200_000 else { return }
        var location = 0
        for token in SQLHighlighter.tokens(in: text) {
            let count = token.text.utf16.count
            if let color = color(for: token.kind) {
                storage.addAttribute(.foregroundColor, value: color, range: NSRange(location: location, length: count))
            }
            location += count
        }
    }

    private static func color(for kind: SQLHighlighter.Kind) -> NSColor? {
        switch kind {
        case .keyword: .systemPink
        case .type: .systemTeal
        case .string: .systemRed
        case .number: .systemBlue
        case .comment: .secondaryLabelColor
        case .identifier, .quotedIdentifier, .punctuation, .whitespace: nil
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
            SQLEditorView.highlight(textStorage)
        }
    }
}

/// The text view behind ``SQLEditorView``, with SQL-aware completion.
final class SQLTextView: NSTextView {
    var completionProvider: ((String, String?, String) -> [String])?
    private var typedDot = false

    /// The identifier before the cursor, with its opening `"` if it has one.
    override var rangeForUserCompletion: NSRange {
        let text = string as NSString
        let caret = NSMaxRange(selectedRange())
        var start = caret
        while start > 0, Self.isIdentifierUnit(text.character(at: start - 1)) { start -= 1 }
        if start > 0, text.character(at: start - 1) == 0x22 { start -= 1 }
        return NSRange(location: start, length: caret - start)
    }

    override func completions(forPartialWordRange charRange: NSRange, indexOfSelectedItem index: UnsafeMutablePointer<Int>) -> [String]? {
        let results = completionCandidates(for: charRange)
        index.pointee = 0
        return results.isEmpty ? nil : results
    }

    private func completionCandidates(for range: NSRange) -> [String] {
        guard let completionProvider else { return [] }
        let text = string as NSString
        let partial = text.substring(with: range)
        let caret = Range(NSRange(location: range.location, length: 0), in: string)?.lowerBound ?? string.endIndex
        let statement = SQLScript.statement(at: caret, in: string).map { String(string[$0]) } ?? string
        return completionProvider(partial, Self.qualifier(before: range.location, in: text), statement)
    }

    /// Esc offers completions. NSTextView would otherwise pass it up the responder chain.
    override func cancelOperation(_ sender: Any?) {
        complete(sender)
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        typedDot = (string as? String) == "."
        super.insertText(string, replacementRange: replacementRange)
    }

    override func didChangeText() {
        super.didChangeText()
        guard typedDot else { return }
        typedDot = false
        // After `orders.` offer the table's columns, if there are any to offer.
        let range = rangeForUserCompletion
        guard Self.qualifier(before: range.location, in: string as NSString) != nil,
            !completionCandidates(for: range).isEmpty
        else { return }
        DispatchQueue.main.async { [weak self] in self?.complete(nil) }
    }

    /// The name just before a `.` at `location`: `orders` in `orders.id`, or `order items` in
    /// `"order items".id`.
    static func qualifier(before location: Int, in text: NSString) -> String? {
        var end = location
        if end > 0, text.character(at: end - 1) == 0x22 { end -= 1 }  // `"` opening the partial
        guard end > 0, text.character(at: end - 1) == 0x2E else { return nil }
        end -= 1
        var start = end
        if start > 0, text.character(at: start - 1) == 0x22 {
            start -= 1
            while start > 0, text.character(at: start - 1) != 0x22 { start -= 1 }
            guard start > 0 else { return nil }
            return text.substring(with: NSRange(location: start, length: end - 1 - start))
        }
        while start > 0, isIdentifierUnit(text.character(at: start - 1)) { start -= 1 }
        return start < end ? text.substring(with: NSRange(location: start, length: end - start)) : nil
    }

    private static func isIdentifierUnit(_ unit: unichar) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return scalar == "_" || scalar == "$" || scalar.properties.isAlphabetic || ("0"..."9").contains(scalar)
    }
}
