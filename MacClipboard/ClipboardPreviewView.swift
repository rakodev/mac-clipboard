import SwiftUI
import CoreGraphics
import ApplicationServices

struct ClipboardCompactPreviewView: View {
    let item: ClipboardItem
    let isRevealed: Bool
    let loadedImage: NSImage?
    let isLoadingImage: Bool
    @Binding var editingNote: String
    @FocusState.Binding var isNoteFocused: Bool
    @Binding var showImageModal: Bool
    let onPaste: () -> Void
    /// Pastes the item without the formatting it was copied with. Only offered for an item that
    /// has any, so it never appears as a choice with no second half.
    let onPastePlain: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleSensitive: () -> Void
    let onToggleReveal: () -> Void
    let onReveal: () -> Void
    let onLoadImage: () -> Void
    /// False for a masked image, so the button explains itself rather than disappearing: reading a
    /// hidden image would write out text the user never got to see.
    let canRecognizeText: Bool
    let isRecognizingText: Bool
    let onRecognizeText: () -> Void
    let onSaveNote: () -> Void
    /// Opens the editor. The offset is where in the text the caret should land, nil for the start.
    let onEdit: (Int?) -> Void
    /// Narrows the list to the clips copied out of this item's source app, by bundle identifier.
    let onSearchSource: (String) -> Void
    /// Escape while the preview text has the keyboard: hand it back to the list.
    let onReleaseKeyboard: () -> Void

    private var isMasked: Bool {
        item.isSensitive && !isRevealed
    }

    private var displayImage: NSImage? {
        (item.content as? NSImage) ?? loadedImage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            toolbar
            metadataRow
            previewContent
                .padding(6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.03)))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )

            noteField
        }
        .padding(6)
        .background(Color(NSColor.controlBackgroundColor))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear {
            editingNote = item.note ?? ""
        }
        .onChange(of: item.id) { _ in
            editingNote = item.note ?? ""
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            ClipboardTypeChip(item: item, isMasked: isMasked)

            // Where a clip came from is not its content, so it shows on a masked item too.
            if let sourceBundleIdentifier = item.sourceBundleIdentifier {
                sourceApp(bundleIdentifier: sourceBundleIdentifier)
            }

            Spacer(minLength: 4)

            // Tighter than the default spacing: with a sensitive text item this row carries four
            // icons and the Paste button in 259pt, so the source name gives way first.
            HStack(spacing: 6) {
                Button(action: onToggleFavorite) {
                    Image(systemName: item.isFavorite ? "star.fill" : "star")
                        .font(.system(size: 12))
                        .foregroundColor(item.isFavorite ? .yellow : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(item.isFavorite ? "Remove from favorites" : "Add to favorites")
                .help(item.isFavorite ? "Remove from favorites (⌘D)" : "Add to favorites (⌘D)")

                Button(action: onToggleSensitive) {
                    Image(systemName: item.isSensitive ? "lock.fill" : "lock.open")
                        .font(.system(size: 12))
                        .foregroundColor(item.isSensitive ? .orange : .secondary)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(item.isSensitive ? "Remove sensitive flag" : "Mark as sensitive")
                .help(item.isSensitive ? "Remove sensitive flag (⌘H)" : "Mark as sensitive (⌘H)")

                if item.isSensitive {
                    Button(action: onToggleReveal) {
                        Image(systemName: isMasked ? "eye" : "eye.slash")
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(isMasked ? "Reveal content" : "Hide content")
                    .help(isMasked ? "Reveal content (⌘V)" : "Hide content (⌘V)")
                }

                if item.type == .text {
                    Button(action: { onEdit(nil) }) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 12))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .disabled(isMasked)
                    .accessibilityLabel("Edit a copy")
                    .help(isMasked ? "Reveal this item before editing it (⌘V)" : "Edit a copy, saved as a new item (⌘E)")
                }

                if item.type == .image {
                    recognizeTextButton
                }
            }
            .fixedSize()
            .layoutPriority(1)

            Button("Paste ⏎", action: onPaste)
                .buttonStyle(.bordered)
                .font(.caption)
                .controlSize(.small)
                .fixedSize()
                .layoutPriority(1)
                .accessibilityLabel("Paste")
                .help("Paste into the app you were in (⏎)")
        }
    }

    /// Reading the text in an image, which is the one action here that takes long enough to need a
    /// state of its own: the spinner replaces the button in the same 12pt slot, so the row does not
    /// resize while it runs. The on-device claim is in the tooltip rather than in the row, because it
    /// is the answer to "where does this image go", and that question is asked before pressing it.
    @ViewBuilder private var recognizeTextButton: some View {
        if isRecognizingText {
            ProgressView()
                .controlSize(.small)
                .scaleEffect(0.7)
                .frame(width: 14, height: 14)
                .accessibilityLabel("Reading the text in this image")
                .help("Reading the text in this image, on this Mac")
        } else {
            Button(action: onRecognizeText) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.borderless)
            .disabled(!canRecognizeText)
            .accessibilityLabel("Read the text in this image")
            .help(canRecognizeText
                ? "Read the text in this image on this Mac, saved as a new item (⌘R)"
                : "Reveal this item before reading its text (⌘V)")
        }
    }

    private var metadataRow: some View {
        HStack(spacing: 8) {
            switch item.type {
            case .text:
                textMetadata
            case .image:
                imageMetadata
            case .file:
                fileMetadata
            }

            Spacer(minLength: 4)

            // Pinned to the trailing edge, ahead of the counts, and never compressed. Packed in
            // beside them it was squeezed as the numbers grew: a 5,510 character clip rendered the
            // separators at zero width, wrapped the badge onto two lines and shrank the button
            // below its own label, so the action appeared on some items and not others. The counts
            // are what may truncate here; the action is not.
            if item.carriesFormatting {
                formattingActions
                    .fixedSize()
                    .layoutPriority(1)
            }
        }
        .padding(.top, 2)
    }

    /// The formatting marker and the paste that drops it, which only exist together: the marker
    /// says a paste keeps the styling, and the button beside it is how to get the other outcome.
    private var formattingActions: some View {
        HStack(spacing: 6) {
            Image(systemName: "textformat")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)
                .accessibilityLabel("Keeps its formatting")
                .help("Pasting this item keeps the formatting it was copied with")

            Button("Plain ⇧⏎", action: onPastePlain)
                .buttonStyle(.borderless)
                .font(.system(size: 10, design: .rounded))
                .accessibilityLabel("Paste without formatting")
                .help("Paste without formatting (⇧⏎)")
        }
    }

    /// The name beside the icon, and the second way into the source filter: the first is the menu
    /// in the search bar, and this is the same filter reached from the item that prompted the
    /// thought. It sets the filter rather than typing the name, so it is exact.
    private func sourceApp(bundleIdentifier: String) -> some View {
        let app = ClipboardSourceAppCatalog.app(for: bundleIdentifier)

        return Button {
            onSearchSource(bundleIdentifier)
        } label: {
            HStack(spacing: 4) {
                ClipboardSourceAppIcon(bundleIdentifier: bundleIdentifier, size: 14)
                Text(app.name)
                    .font(.system(.subheadline, design: .rounded).weight(.medium))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .buttonStyle(.borderless)
        .accessibilityLabel("Show clips copied from \(app.name)")
        .help("Show the clips copied from \(app.name)")
    }

    @ViewBuilder private var textMetadata: some View {
        let charCount = item.fullText.count
        let lineCount = item.fullText.components(separatedBy: .newlines).count
        // First, and shown whether or not the item is masked, like the formatting marker: where a
        // clip came from is not its content. It matters most on the items nobody watched arrive.
        if item.isRecognizedText {
            Image(systemName: "text.viewfinder")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)
                .fixedSize()
                .accessibilityLabel("Read from an image")
                .help("This text was read from an image, on this Mac")
            Text("•")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary.opacity(0.6))
                .fixedSize()
        }
        // Ahead of the counts, because it is the one thing here that says what the clip *is*. Behind
        // the mask, for the reason the row's swatch is.
        if !isMasked, let swatch = ClipboardColorSwatch.swatch(for: item) {
            ClipboardColorSwatchView(swatch: swatch, size: 12)
                .fixedSize()
            if swatch.addsHexLabel {
                Text(swatch.hexLabel)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.secondary)
                    .fixedSize()
                    .textSelection(.enabled)
            }
            Text("•")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary.opacity(0.6))
                .fixedSize()
        }
        Text("\(charCount) chars")
            .font(.system(size: 10, design: .rounded))
            .foregroundColor(.secondary)
            .lineLimit(1)
        if lineCount > 1 {
            Text("•")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary.opacity(0.6))
                .fixedSize()
            Text("\(lineCount) lines")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder private var imageMetadata: some View {
        if let displayImage {
            Text(Self.dimensions(of: displayImage))
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)
        }
    }

    /// From the bitmap: `NSImage.size` is in points, half the pixels of a Retina screenshot.
    static func dimensions(of image: NSImage) -> String {
        let largest = image.representations.max { $0.pixelsWide * $0.pixelsHigh < $1.pixelsWide * $1.pixelsHigh }
        guard let largest, largest.pixelsWide > 0, largest.pixelsHigh > 0 else {
            return "\(Int(image.size.width)) × \(Int(image.size.height)) pt"
        }
        return "\(largest.pixelsWide) × \(largest.pixelsHigh) px"
    }

    @ViewBuilder private var fileMetadata: some View {
        if let urls = item.content as? [URL] {
            Text("\(urls.count) file\(urls.count == 1 ? "" : "s")")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)
        }
    }

    @ViewBuilder private var previewContent: some View {
        if isMasked {
            ScrollView {
                maskedContent
            }
        } else if item.type == .text {
            // A click here becomes a caret in the editor, which needs a real text view.
            ClipboardTextView(
                text: .constant(item.fullText),
                isEditable: false,
                fontSize: 11,
                onPlainClick: { offset in onEdit(offset) },
                onEscape: onReleaseKeyboard
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .help("Click the text to edit a copy of it (⌘E). Drag to select without editing.")
        } else {
            ScrollView {
                unmaskedContent
            }
        }
    }

    private var maskedContent: some View {
        VStack(spacing: 12) {
            Image(systemName: "eye.slash.fill")
                .font(.system(size: 32))
                .foregroundColor(.secondary)

            Text("Sensitive content hidden")
                .font(.system(.caption, design: .rounded))
                .foregroundColor(.secondary)

            Button("Click to reveal", action: onReveal)
                .buttonStyle(.borderless)
                .font(.system(.caption, design: .rounded))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 20)
    }

    @ViewBuilder private var unmaskedContent: some View {
        switch item.type {
        case .text:
            // Handled in `previewContent`, which gives text its own text view.
            EmptyView()
        case .image:
            imagePreview
            imageAssociatedText
        case .file:
            Text(item.fullText)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(nil)
        }
    }

    @ViewBuilder private var imagePreview: some View {
        if let displayImage {
            ZStack {
                Image(nsImage: displayImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxHeight: 120)
                    .background(Color.primary.opacity(0.04))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 24, height: 24)
                            .background(.regularMaterial, in: Circle())
                    }
                    Spacer()
                }
                .padding(6)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                showImageModal = true
            }
            .help("Click to view full size with zoom")
            .sheet(isPresented: $showImageModal) {
                ImageModalView(image: displayImage)
            }
        } else if isLoadingImage {
            VStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.8)
                Text("Loading image...")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: 120)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "photo")
                    .font(.system(size: 32))
                    .foregroundColor(.secondary)
                Text("Click to load image")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: 120)
            .contentShape(Rectangle())
            .onTapGesture(perform: onLoadImage)
            .onAppear(perform: onLoadImage)
        }
    }

    @ViewBuilder private var imageAssociatedText: some View {
        if let associatedText = item.associatedText,
           !associatedText.isEmpty {
            Divider()
                .padding(.vertical, 4)
            Text("Text representation")
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(.secondary)
            Text(associatedText)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(nil)
        }
    }

    private var noteField: some View {
        HStack(spacing: 4) {
            Image(systemName: "note.text")
                .font(.system(size: 10, design: .rounded))
                .foregroundColor(.secondary)

            TextField("Add note...", text: $editingNote)
                .textFieldStyle(PlainTextFieldStyle())
                .font(.system(.caption, design: .rounded))
                .foregroundColor(.secondary)
                .focused($isNoteFocused)
                .onChange(of: editingNote) { newValue in
                    if newValue.count > 100 {
                        editingNote = String(newValue.prefix(100))
                    }
                }
                .onSubmit {
                    onSaveNote()
                    isNoteFocused = false
                }
                .onChange(of: isNoteFocused) { focused in
                    if !focused {
                        onSaveNote()
                    }
                }

            if editingNote.count > 70 {
                Text("\(editingNote.count)/100")
                    .font(.system(size: 9, design: .monospaced))
                    .foregroundColor(editingNote.count >= 100 ? .orange : .secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(Color.primary.opacity(0.05)))
    }
}
