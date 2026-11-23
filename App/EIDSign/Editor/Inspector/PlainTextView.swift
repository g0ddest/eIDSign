import AppKit
import SwiftUI

/// A multi-line plain text view for an element's text. It has no undo of its own (`allowsUndo = false`): typing is
/// previewed on every change and becomes one model step when the view loses focus, so ⌘Z always goes through the
/// editor's steps. The selection is reported to `selection` (for a chip inserted at the caret), and `caret` places it.
///
/// R15: the end of an edit is reported only when the person typed since the model last changed the text; a change
/// from outside (undo, redo, a chip) replaces the text at once, even while the view has focus.
struct PlainTextView: NSViewRepresentable {
    /// A selection to apply, once per `id` (after a chip was inserted); the view takes focus with it.
    struct Caret: Equatable {
        let id: Int
        let range: NSRange
    }

    /// The model's text.
    let text: String
    /// The current selection in UTF-16 units; nil until the person placed it.
    @Binding var selection: NSRange?
    var caret: Caret?
    let label: String
    let identifier: String
    /// Every change the person makes (preview).
    let edit: (String) -> Void
    /// The view lost focus after the person typed (end the preview as one step).
    let end: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.allowsUndo = false
        view.isRichText = false
        view.importsGraphics = false
        view.usesFindBar = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.smartInsertDeleteEnabled = false
        view.font = .systemFont(ofSize: NSFont.systemFontSize)
        view.textContainerInset = NSSize(width: 2, height: 4)
        view.string = text
        view.setAccessibilityLabel(label)
        view.setAccessibilityIdentifier(identifier)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = scroll.documentView as? NSTextView else { return }
        // The person's own edits are previewed as they are, so the texts differ only after a change from outside.
        if view.string != text, !view.hasMarkedText() {
            coordinator.replace(view, with: text)
        }
        if let caret, caret != coordinator.appliedCaret {
            coordinator.appliedCaret = caret
            let length = (view.string as NSString).length
            let location = min(caret.range.location, length)
            view.setSelectedRange(NSRange(location: location, length: min(caret.range.length, length - location)))
            view.window?.makeFirstResponder(view)
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainTextView
        var appliedCaret: Caret?
        /// The person typed since the text last came from the model.
        private var edited = false
        /// Set while the text is replaced from outside: the delegate calls that follow are not the person's.
        private var replacing = false

        init(parent: PlainTextView) {
            self.parent = parent
        }

        func replace(_ view: NSTextView, with text: String) {
            replacing = true
            defer { replacing = false }
            let selection = view.selectedRange()
            view.string = text
            let length = (text as NSString).length
            let location = min(selection.location, length)
            view.setSelectedRange(NSRange(location: location, length: min(selection.length, length - location)))
            edited = false
        }

        func textDidChange(_ notification: Notification) {
            guard !replacing, let view = notification.object as? NSTextView else { return }
            edited = true
            parent.edit(view.string)
        }

        func textDidEndEditing(_ notification: Notification) {
            guard edited else { return }
            edited = false
            parent.end()
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard !replacing, let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            // Not during SwiftUI's update of this view.
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.selection != range else { return }
                self.parent.selection = range
            }
        }
    }
}
