import SwiftUI
import CoreGraphics
import ApplicationServices

struct ShortcutReferenceView: View {
    let globalHotkey: String

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                ShortcutReferenceSection(title: "Global", shortcuts: [
                    (globalHotkey, "Open clipboard"),
                ])

                ShortcutReferenceSection(title: "Navigation", shortcuts: [
                    ("↑ / ↓", "Navigate items"),
                    ("⌥↑", "Scroll to top"),
                    ("← / →", "Switch filter tabs"),
                    ("Tab", "Focus search"),
                    ("Any letter or digit", "Start searching"),
                ])

                ShortcutReferenceSection(title: "Actions", shortcuts: [
                    ("Enter", "Paste selected item"),
                    ("⇧⏎", "Paste without formatting"),
                    ("⌘E", "Edit a copy of a text item"),
                    ("⌘D", "Toggle favorite"),
                    ("⌘H", "Toggle sensitive"),
                    ("⌘V", "Reveal sensitive item"),
                    ("⌘N", "Focus note field"),
                    ("⌘R", "Read the text in an image, on this Mac"),
                    ("⌘Z", "Full-size image preview"),
                    ("⌘-click", "Add an item to the selection"),
                    ("⌘↑↓ / ⇧↑↓", "Extend the selection up or down"),
                    ("⌘M", "Copy the selection merged, top to bottom"),
                    ("⌘⇧M", "Split the selected item into one item per line"),
                    ("⌘⌫", "Delete item(s)"),
                    ("⌘F", "Toggle favorites filter"),
                    ("⌘/", "Show shortcuts"),
                    ("Esc", "Close / unfocus"),
                ])

                ShortcutReferenceSection(title: "While editing a copy", shortcuts: [
                    ("⌘S", "Save as a new item"),
                    ("⌘⏎", "Save as a new item and paste it"),
                    ("Esc", "Cancel the edit"),
                ])
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(NSColor.controlBackgroundColor))
    }
}

private struct ShortcutReferenceSection: View {
    let title: LocalizedStringKey
    let shortcuts: [(key: String, action: LocalizedStringKey)]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundColor(.secondary)

            ForEach(shortcuts, id: \.key) { key, action in
                HStack {
                    Text(key)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.accentColor)
                        .frame(width: 100, alignment: .trailing)

                    Text(action)
                        .font(.caption)
                        .foregroundColor(.primary)

                    Spacer()
                }
            }
        }
    }
}
