import SwiftUI
import CoreGraphics
import ApplicationServices

/// Plain monospaced text, read-only for the preview and editable for the copy editor.
///
/// AppKit rather than `Text` and `TextEditor` because a click in the preview has to become a caret
/// at the same character in the editor, and neither SwiftUI view can report or set a caret.
struct ClipboardTextView: NSViewRepresentable {
    @Binding var text: String
    let isEditable: Bool
    let fontSize: CGFloat
    /// Bump to take first responder. Applied together with `caretOffset`, so opening the editor and
    /// returning to it after the discard alert both put the caret where they should.
    var focusToken: Int = 0
    /// UTF-16 offset for the caret, or nil to leave the selection alone.
    var caretOffset: Int?
    /// Read-only mode: a click that selected nothing, with the character index it landed on.
    var onPlainClick: ((Int) -> Void)?
    var onEscape: (() -> Void)?

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = CallbackTextView()
        textView.delegate = context.coordinator
        textView.string = text
        // Wired here as well as in `updateNSView`: a click can arrive before SwiftUI's first update.
        textView.onPlainClick = onPlainClick
        textView.onEscape = onEscape
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = isEditable
        textView.drawsBackground = false
        textView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 2, height: 3)

        // A clip is data. Curly quotes, an em dash, or a corrected spelling would change what the
        // user pastes, so every automatic substitution stays off.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false

        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)

        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? CallbackTextView else { return }

        textView.onPlainClick = onPlainClick
        textView.onEscape = onEscape
        textView.isEditable = isEditable

        if textView.string != text {
            textView.string = text
        }

        guard context.coordinator.appliedFocusToken != focusToken else { return }
        context.coordinator.appliedFocusToken = focusToken
        guard isEditable else { return }

        let offset = caretOffset
        func takeFocus() {
            textView.window?.makeFirstResponder(textView)
            guard let offset else { return }
            let clamped = min(max(0, offset), (textView.string as NSString).length)
            textView.setSelectedRange(NSRange(location: clamped, length: 0))
            textView.scrollRangeToVisible(NSRange(location: clamped, length: 0))
        }

        DispatchQueue.main.async { takeFocus() }
        // A popover that has just opened hands first responder around for a moment (the key handler
        // claims it in `viewDidMoveToWindow`), so a restored draft needs a second go. Skipped once
        // the editor holds it, which also means a caret the user has since moved is left alone.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard textView.window?.firstResponder !== textView else { return }
            takeFocus()
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private let text: Binding<String>
        var appliedFocusToken: Int?

        init(text: Binding<String>) {
            self.text = text
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            text.wrappedValue = textView.string
        }
    }
}

/// Whether a finished click in the read-only preview should open the editor.
struct ClipboardPreviewClick {
    /// An empty selection is what separates a plain click from a drag, a double click (selects a
    /// word) and a triple click (selects a paragraph); all of those are someone selecting text to
    /// copy, so they stay in the preview. A modified click is a selection gesture too.
    ///
    /// The click count is deliberately not part of this: a synthetic click can report 0.
    static func opensEditor(selectionLength: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard selectionLength == 0 else { return false }
        return modifiers.isDisjoint(with: [.command, .shift, .option, .control])
    }
}

final class CallbackTextView: NSTextView {
    var onPlainClick: ((Int) -> Void)?
    var onEscape: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        // NSTextView tracks the drag inside super, so this returns once the click is finished and
        // `selectedRange` tells us whether it was a click or a selection.
        super.mouseDown(with: event)

        guard let onPlainClick,
              ClipboardPreviewClick.opensEditor(
                selectionLength: selectedRange().length,
                modifiers: event.modifierFlags
              ) else { return }

        let index = characterIndexForInsertion(at: point)
        DispatchQueue.main.async { onPlainClick(index) }
    }

    override func keyDown(with event: NSEvent) {
        // Escape is bound to `complete:` in a text view, not to `cancelOperation:`, so it has to be
        // caught here to mean "leave the editor".
        if event.keyCode == 53, let onEscape {
            onEscape()
            return
        }
        super.keyDown(with: event)
    }
}
