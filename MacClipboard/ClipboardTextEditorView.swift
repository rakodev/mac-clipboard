import SwiftUI
import CoreGraphics
import ApplicationServices

/// Edits a copy of a text item. Takes over the whole popover: the preview pane is 259pt wide, and
/// the list, the search field and the filter tabs all do nothing useful while an edit is open.
struct ClipboardTextEditorView: View {
    let source: ClipboardItem
    @Binding var text: String
    let focusToken: Int
    let caretOffset: Int?
    let isRestoredDraft: Bool
    let canSave: Bool
    let onCancel: () -> Void
    let onSave: () -> Void
    let onSaveAndPaste: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            if isRestoredDraft {
                restoredNotice
            }
            editor
            footer
        }
        .padding(8)
        .background(Color(NSColor.controlBackgroundColor))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Escape reaches the text view, not the popover's key handler: the handler sits in a
        // sibling branch of the view tree, so it only sees key equivalents. This is the path that
        // actually cancels an edit; the handler's Escape case covers the case where it does see it.
        .onExitCommand(perform: onCancel)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.and.pencil")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Text("Editing a copy")
                .font(.caption)
                .fontWeight(.semibold)

            if source.isSensitive {
                HStack(spacing: 3) {
                    Image(systemName: "lock.fill")
                    Text("Stays hidden")
                }
                .font(.system(size: 10))
                .foregroundColor(.orange)
            }

            Spacer()

            Button("Cancel", action: onCancel)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.caption)
                .help("Discard this edit (Esc)")

            Button("Save & Paste ⌘⏎", action: onSaveAndPaste)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .font(.caption)
                .disabled(!canSave)
                .help("Save as a new item, then paste it into the app you came from")

            Button("Save ⌘S", action: onSave)
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .font(.caption)
                .disabled(!canSave)
                .help(canSave ? "Save as a new item" : "Change the text to save it as a new item")
        }
    }

    private var restoredNotice: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.uturn.backward.circle")
                .foregroundColor(.orange)
            Text("Unsaved edit restored")
            Spacer()
        }
        .font(.system(size: 10))
        .foregroundColor(.secondary)
    }

    private var editor: some View {
        ClipboardTextView(
            text: $text,
            isEditable: true,
            fontSize: 12,
            focusToken: focusToken,
            caretOffset: caretOffset,
            onEscape: onCancel
        )
        .padding(2)
        .background(Color(NSColor.textBackgroundColor))
        .cornerRadius(4)
        .overlay(
            RoundedRectangle(cornerRadius: 4)
                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Text("\(text.count) chars")
            Text("•")
                .foregroundColor(.secondary.opacity(0.6))
            Text("Enter adds a line. Saving keeps the original and adds a new item.")
            Spacer()
        }
        .font(.system(size: 10))
        .foregroundColor(.secondary)
        .lineLimit(1)
    }
}
