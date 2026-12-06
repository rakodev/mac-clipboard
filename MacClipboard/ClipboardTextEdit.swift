import Foundation
import AppKit
import CryptoKit

/// Deriving a new text item from an edited copy of an existing one.
///
/// The source row is never touched, so history stays a log of what was actually on the pasteboard
/// plus the copies the user deliberately made.
struct ClipboardTextEdit {
    /// What saving an edit should do, decided before any history is touched so it can be tested
    /// on its own and so the Save buttons can be disabled for the cases that do nothing.
    enum Intent: Equatable {
        case empty
        case unchanged
        case save
    }

    static func intent(newText: String, sourceText: String) -> Intent {
        if newText.isEmpty { return .empty }
        if newText == sourceText { return .unchanged }
        return .save
    }

    /// Builds the new item.
    ///
    /// Whitespace is preserved exactly. Unlike a note, leading and trailing whitespace in a clip
    /// is often the point of it, so nothing is trimmed here.
    ///
    /// Masking can only be gained: `sensitivity` is the policy's verdict on the edited text, and
    /// it is or-ed with the source's own flag. So editing a hidden item cannot produce a visible
    /// copy of it, and editing an innocent one into a secret still hides the result. Favorite and
    /// note are deliberately not inherited: this is not the item the user starred or annotated.
    static func editedItem(
        from source: ClipboardItem,
        text: String,
        sensitivity: ClipboardSensitivityFlags,
        id: UUID = UUID(),
        timestamp: Date = Date()
    ) -> ClipboardItem {
        ClipboardItem(
            id: id,
            content: text,
            type: .text,
            timestamp: timestamp,
            isFavorite: false,
            isSensitive: sensitivity.isSensitive || source.isSensitive,
            isAutoSensitive: sensitivity.isAutoSensitive,
            isPasswordLike: sensitivity.isPasswordLike,
            isManuallyUnsensitive: false,
            note: nil
        )
    }
}

/// What `ClipboardMonitor.saveEditedText` actually did. The popover has to be able to say that an
/// edit which already existed was moved to the top rather than added again, otherwise Save looks
/// like it dropped the edit.
enum ClipboardTextEditOutcome: Equatable {
    case empty
    case unchanged
    case saved(id: UUID)
    case alreadyInHistory(id: UUID)
}
