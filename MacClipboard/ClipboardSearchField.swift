import SwiftUI
import CoreGraphics
import ApplicationServices

/// What a key pressed over the popover means: something to search for, or something for the shortcut
/// table.
///
/// It is a decision of its own because it has to be made *before* the shortcut table rather than in
/// its default arm, and because the state it reads is subtle enough to be worth stating in tests.
/// Two bugs live here, and both were the same mistake of asking the wrong question:
///
/// - A shortcut's key code matching, and then its ⌘ test failing, used to swallow the key: typing
///   over the list, `f`, `d`, `z`, `e`, `h`, `v` and `n` searched for nothing at all. So the letters
///   are claimed first, and only what carries ⌘ or ⌃ is left to the table.
/// - Focus was read as an intention (`@FocusState`, set the instant it is assigned) rather than as
///   the fact of holding the keyboard, which AppKit hands over a runloop pass or two later. Every
///   key in that gap was tested against a flag that had already flipped, so it was neither claimed
///   here nor delivered to a field that was not listening yet: typed quickly, "pickup" arrived as
///   "pckup". `fieldHasKeyboard` is the fact, and `.extend` is what covers the gap.
enum ClipboardSearchTyping {
    struct State: Equatable {
        /// Whether the search field is the one AppKit is delivering keys to.
        let fieldHasKeyboard: Bool
        let noteHasKeyboard: Bool
        /// Whether a search has been started, whether or not the field has caught up.
        let searchIsFocused: Bool
        let searchIsEmpty: Bool
    }

    enum Outcome: Equatable {
        /// Start a search with this text, replacing whatever the field was left showing, and ask for
        /// focus.
        case start(String)
        /// Add to the search being typed. The field has not been handed the keyboard yet, so nothing
        /// else would receive this key.
        case extend(String)
        /// Take the last character back off the search.
        case deleteLast
        /// Not typing. The shortcut table should have it.
        case shortcut
    }

    /// Keys that carry a character but mean something else. Space is not one of them: it is a
    /// character in a clip like any other.
    private static let nonTypingKeyCodes: Set<UInt16> = [
        36,  // Return
        48,  // Tab
        51,  // Delete
        53,  // Escape
        117, // Forward delete
        123, 124, 125, 126, // Arrows
        96, 97, 98, 99, 100, 101, 103, 111 // F1-F8
    ]

    private static let deleteKeyCode: UInt16 = 51

    static func outcome(
        characters: String?,
        keyCode: UInt16,
        modifiers: NSEvent.ModifierFlags,
        state: State
    ) -> Outcome {
        // The field has the keyboard, so these keys are already going where they belong; and a note
        // being written is not a search.
        guard !state.fieldHasKeyboard, !state.noteHasKeyboard else { return .shortcut }

        // ⌘ and ⌃ make a shortcut out of a letter. ⌥ does not: it composes characters, and ⌥e e is
        // an é somebody meant to search for.
        guard !modifiers.contains(.command), !modifiers.contains(.control) else { return .shortcut }

        // Backspace only corrects a search that is being typed. Over the list it still means
        // nothing, and ⌘⌫ was left to the table above.
        if keyCode == deleteKeyCode {
            return state.searchIsFocused && !state.searchIsEmpty ? .deleteLast : .shortcut
        }

        guard isTypedCharacter(characters: characters, keyCode: keyCode),
              let characters else { return .shortcut }

        return state.searchIsFocused ? .extend(characters) : .start(characters)
    }

    /// Whether the key is something a user could be searching for. Digits are, since `0`-`9` stopped
    /// jumping the selection: a clip is as likely to be found by a house number or a year as by a
    /// word, and a search that silently ignores every digit typed at it is worse than no search.
    static func isTypedCharacter(characters: String?, keyCode: UInt16) -> Bool {
        guard let characters, let char = characters.first else { return false }
        guard !nonTypingKeyCodes.contains(keyCode) else { return false }

        return char.isPrintableASCII || char.isLetter || char.isNumber || char.isSymbol || char == " "
    }
}

/// The search field, as an `NSTextField` of the app's own rather than SwiftUI's `TextField`.
///
/// Two things are needed that `TextField` plus `@FocusState` cannot give, and both are about the gap
/// between asking for focus and having it. `@FocusState` flips the instant it is assigned while
/// AppKit moves first responder a runloop pass later, and `KeyEventView.performKeyEquivalent` sees
/// every key in the window throughout that gap:
///
/// - **It says when it actually holds the keyboard** (`onKeyboardChange`), so `handleKeyEvent` knows
///   whether a key is still its to claim. Reading the *intent* instead is what dropped a letter out
///   of every fast-typed search.
/// - **It takes focus with the caret at the end**, where `NSTextField` would select its whole
///   contents. Selecting was why the old code had to write the first character 20 ms *after*
///   focusing, and that delayed write then overwrote whatever the field had received by then.
///
/// Everything else about the keyboard stays where it was: Enter, Escape, Tab and the arrows all
/// reach `handleKeyEvent` through `performKeyEquivalent` whether this field has focus or not, so it
/// deliberately implements none of them.
struct ClipboardSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    /// What the app wants. The field takes first responder to match it, and gives it up when it
    /// goes false and the field is still the one holding it.
    let isFocused: Bool
    let onKeyboardChange: (Bool) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> FocusReportingTextField {
        let field = FocusReportingTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .preferredFont(forTextStyle: .body)
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: FocusReportingTextField, context: Context) {
        context.coordinator.text = $text
        field.placeholderString = placeholder
        field.onKeyboardChange = onKeyboardChange

        if field.stringValue != text {
            field.stringValue = text
            // Only a write from outside the field reaches here: the key handler appending to a
            // search being typed, or a reset. Both belong at the end. What the user types into the
            // field arrives through the delegate, where `stringValue` already matches.
            moveCaretToEnd(field)
        }

        syncFirstResponder(field)
    }

    private func syncFirstResponder(_ field: FocusReportingTextField) {
        // Recorded on the field, not just captured below: this struct is rebuilt on every update, so
        // a block scheduled by an earlier one would otherwise act on a wish that has since changed
        // and take the keyboard away from a search that has started again in the meantime.
        field.desiredFocus = isFocused

        guard (field.currentEditor() != nil) != isFocused else { return }

        // Asynchronously, because a responder change during a SwiftUI update is a change to the view
        // tree in the middle of building it.
        DispatchQueue.main.async {
            guard let window = field.window else { return }

            if field.desiredFocus {
                guard field.currentEditor() == nil else { return }
                window.makeFirstResponder(field)
                moveCaretToEnd(field)
            } else if field.currentEditor() != nil {
                // Only while this field is still the one holding the keyboard. The note field may
                // have taken it in the meantime, and resigning then would pull it back out from
                // under the note. Handing it to nobody is enough: the list's keys arrive through
                // `performKeyEquivalent`, which does not care who the first responder is.
                window.makeFirstResponder(nil)
            }
        }
    }

    private func moveCaretToEnd(_ field: FocusReportingTextField) {
        guard let editor = field.currentEditor() else { return }
        editor.selectedRange = NSRange(location: (field.stringValue as NSString).length, length: 0)
    }

    class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>

        init(text: Binding<String>) {
            self.text = text
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

/// An `NSTextField` that reports holding and losing the keyboard.
///
/// `becomeFirstResponder` is the earliest point at which the field is the one being typed into, and
/// `textDidEndEditing` the point at which it stops being: between them the field editor is installed
/// and every key goes there. The reports are dispatched rather than sent inline because both are
/// called from inside AppKit's responder machinery, and their readers are SwiftUI state.
class FocusReportingTextField: NSTextField {
    var onKeyboardChange: ((Bool) -> Void)?
    /// Whether the view above wants this field focused, as of its last update.
    var desiredFocus = false

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { scheduleKeyboardReport() }
        return became
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        scheduleKeyboardReport()
    }

    /// Reports what is true when the report runs rather than what was true when it was scheduled.
    /// One responder change can overtake another, and a stale report would put the keyboard back in
    /// a field the user has already left.
    private func scheduleKeyboardReport() {
        let report = onKeyboardChange
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            report?(self.currentEditor() != nil)
        }
    }
}

extension Character {
    var isPrintableASCII: Bool {
        guard let asciiValue = self.asciiValue else { return false }
        return asciiValue >= 32 && asciiValue <= 126
    }
}
