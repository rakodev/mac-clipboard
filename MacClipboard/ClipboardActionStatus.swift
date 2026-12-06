import SwiftUI
import CoreGraphics
import ApplicationServices

/// The one line the popover gets to explain what an action just did to the history.
///
/// Shared by the editor, Copy Merged, Split and text recognition because each writes a row the user
/// did not watch arrive, and they share the "that text was already here" case: the merger dedupes by
/// content, so anything matching an existing clip moves it to the top instead of adding a second one.
enum ClipboardActionStatus: Equatable {
    case savedNew
    case alreadyInHistory
    case merged(count: Int, skipped: Int)
    /// `moved` counts the pieces that matched a clip already in history, which moved to the top
    /// instead of being added again. Without it a list with a repeated line produces fewer rows
    /// than it has lines, with nothing on screen to say why.
    case split(count: Int, moved: Int)
    /// Text was read out of an image. The one action whose result the user could not see coming, so
    /// the line says how much arrived and that nothing left the Mac to get it.
    case recognizedText(lines: Int)
    /// The recognition ran and found nothing readable, which is the ordinary answer for a photo or a
    /// diagram. Not a failure, and worded so it does not read as one.
    case noTextRecognized
    case textRecognitionFailed
    /// `copyToClipboard` returned false: the item had nothing left to write, or the pasteboard refused
    /// it. Only the first leaves the clipboard as it was, so the message promises neither.
    case nothingToPaste

    var icon: String {
        switch self {
        case .savedNew:
            return "checkmark.circle"
        case .alreadyInHistory:
            return "arrow.up.circle"
        case .merged:
            return "arrow.triangle.merge"
        case .split:
            return "arrow.triangle.branch"
        case .recognizedText:
            return "text.viewfinder"
        case .noTextRecognized:
            return "questionmark.circle"
        case .textRecognitionFailed:
            return "exclamationmark.triangle"
        case .nothingToPaste:
            return "exclamationmark.triangle"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .savedNew:
            return "Saved as a new item. The original is unchanged."
        case .alreadyInHistory:
            return "That text was already in your history, so it moved to the top."
        case .merged(let count, let skipped):
            // The order is repeated here, not only in the action's title: the row that just
            // appeared shows its first line alone, so top to bottom is the claim being made.
            guard skipped > 0 else {
                return "Merged \(count) items top to bottom. The originals are unchanged."
            }
            return "Merged \(count) items top to bottom. \(skipped) with no text were skipped."
        case .split(let count, let moved):
            // Where the pieces went is the claim being made: the first line is at the top, so the
            // list now reads in the source's own order and pasting them in turn works.
            guard moved > 0 else {
                return "Split into \(count) items, first line at the top. The original is unchanged."
            }
            return "Split into \(count) items, first line at the top. \(moved) were already in your history."
        case .recognizedText(let lines):
            guard lines > 1 else {
                return "Read 1 line of text on this Mac. The image is unchanged."
            }
            return "Read \(lines) lines of text on this Mac. The image is unchanged."
        case .noTextRecognized:
            return "No readable text in that image, so nothing was added."
        case .textRecognitionFailed:
            return "That image could not be read. Nothing was added."
        case .nothingToPaste:
            return "That item could not be copied, so nothing was pasted."
        }
    }
}

struct ClipboardActionStatusBanner: View {
    let status: ClipboardActionStatus

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: status.icon)
                .font(.system(size: 10))
                .foregroundColor(.accentColor)
            Text(status.message)
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 4)
    }
}
