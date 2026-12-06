import SwiftUI
import CoreGraphics
import ApplicationServices

struct ClipboardTimeAgo {
    /// Anything this new reads as "now". A clip that has just been captured, or an edit just saved
    /// as a new item, is not "0 sec. ago" to the person watching it appear.
    static let nowThreshold: TimeInterval = 5

    static func makeFormatter() -> RelativeDateTimeFormatter {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter
    }

    static func string(for date: Date, relativeTo reference: Date, formatter: RelativeDateTimeFormatter) -> String {
        // A negative interval (a clock change, or a timestamp taken a moment after this reference)
        // also lands here, which is the right answer for it.
        guard reference.timeIntervalSince(date) >= nowThreshold else {
            return L10n.string("now", comment: "Relative time for a clipboard item created moments ago")
        }

        return formatter.localizedString(for: date, relativeTo: reference)
    }
}

/// The icon of the app a clip was copied out of, resolved from the stored bundle identifier.
///
/// Only drawn for an item that recorded one, so an empty source costs no pixels at all. An app that
/// is no longer installed keeps its place with a placeholder glyph rather than dropping out, for
/// the reason `ExcludedAppRow` keeps its entry: the row still knows where the clip came from.
struct ClipboardSourceAppIcon: View {
    let bundleIdentifier: String
    let size: CGFloat

    private var app: ClipboardSourceApp {
        ClipboardSourceAppCatalog.app(for: bundleIdentifier)
    }

    var body: some View {
        Group {
            if let icon = ClipboardSourceAppCatalog.icon(for: bundleIdentifier) {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
            } else {
                Image(systemName: "questionmark.app.dashed")
                    .font(.system(size: size))
                    .foregroundColor(.secondary)
            }
        }
        .frame(width: size, height: size)
        .accessibilityLabel("Copied from \(app.name)")
        .help(sourceHelp)
    }

    /// The polling limit is stated here rather than only in Settings, because this is where a user
    /// meets the guess. A wrong app on a row is the failure this whole marker introduces, and a
    /// tooltip that pretends otherwise would make it look like a bug in the app instead.
    private var sourceHelp: String {
        let name = app.name
        if app.isInstalled {
            return "Copied from \(name), as far as MacClipboard could tell: the app in front when the clipboard changed"
        }
        return "Copied from \(name), which is no longer installed"
    }
}

struct ClipboardItemRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    let isMultiSelected: Bool
    let isRevealed: Bool
    let onSelect: () -> Void
    let onCopy: () -> Void
    let onToggleFavorite: () -> Void
    let onToggleMultiSelect: () -> Void
    let onToggleReveal: () -> Void
    let timeAgoText: String
    /// Describes the whole multi-selection, not this row: right-clicking anywhere in the list is
    /// how the action is reached, and the title says which items it would take.
    let mergeActionTitle: String
    let canCopyMerged: Bool
    let onCopyMerged: () -> Void
    /// Describes the selected item, not this row, for the same reason `mergeActionTitle` describes
    /// the selection: a right click does not move the cursor, and the title says which item it
    /// would take.
    let splitActionTitle: String
    let canSplit: Bool
    let onSplit: () -> Void

    @State private var isHovered = false

    private var shouldMask: Bool {
        item.isSensitive && !isRevealed
    }

    private var displayText: String {
        if shouldMask {
            // Show note as hint for hidden items (first 40 chars)
            if let note = item.note, !note.isEmpty {
                let hint = String(note.prefix(40))
                return "••• \(hint)"
            }
            return "••••••••••••"
        }
        return item.previewText
    }

    /// Derived here rather than carried on the item: the parse is bounded by
    /// `ClipboardColorSwatch.maxLength`, and the list is a `LazyVStack`, so only the rows on screen
    /// ever run it.
    private var colorSwatch: ClipboardColorSwatch? {
        ClipboardColorSwatch.swatch(for: item)
    }

    var body: some View {
        HStack(spacing: 8) {
            leadingChip
                .frame(width: 28, height: 28)

            // Content preview
            VStack(alignment: .leading, spacing: 1) {
                Text(displayText)
                    .font(.system(.callout, design: .rounded))
                    .lineLimit(1)
                    .foregroundColor(shouldMask ? .secondary : .primary)

                HStack(spacing: 4) {
                    // First, and ahead of the time: scanning a long history for "the thing I copied
                    // out of Slack" is what this is for, and an icon answers that before any text
                    // in the row does. Shown whether or not the item is masked, like the formatting
                    // and read-from-an-image markers beside it, because where a clip came from is
                    // not its content and gives nothing about it away.
                    if let sourceBundleIdentifier = item.sourceBundleIdentifier {
                        ClipboardSourceAppIcon(bundleIdentifier: sourceBundleIdentifier, size: 10)
                    }
                    Text(timeAgoText)
                    if item.note != nil && !(item.note?.isEmpty ?? true) {
                        Image(systemName: "note.text")
                            .font(.system(size: 8))
                    }
                    // Shown whether or not the item is masked: formatting is a property of how the
                    // clip was copied, not of its content, so it gives nothing away.
                    if item.carriesFormatting {
                        Image(systemName: "textformat")
                            .font(.system(size: 8))
                            .accessibilityLabel("Keeps its formatting")
                    }
                    // Same rule, and the same reason it is in the row rather than only in the
                    // preview: a clip nobody copied should say so where it is first seen.
                    if item.isRecognizedText {
                        Image(systemName: "text.viewfinder")
                            .font(.system(size: 8))
                            .accessibilityLabel("Read from an image")
                    }
                    // Show Auto/PWD badges only when item is masked
                    if item.isAutoSensitive && shouldMask {
                        Text("Auto")
                            .font(.system(size: 8, weight: .medium))
                            .foregroundColor(.orange)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15))
                            .cornerRadius(2)
                    }
                    if item.isPasswordLike && shouldMask {
                        Text("PWD")
                            .font(.system(size: 8, weight: .medium))
                            .foregroundColor(.purple)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 1)
                            .background(Color.purple.opacity(0.15))
                            .cornerRadius(2)
                    }
                }
                    .font(.system(.caption2, design: .rounded))
                    .foregroundColor(.secondary)
            }

            Spacer()

            if isMultiSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Selected")
            }

            // Star button (visible when favorited or selected)
            Button(action: onToggleFavorite) {
                Image(systemName: item.isFavorite ? "star.fill" : "star")
                    .font(.system(size: 11))
                    .foregroundColor(item.isFavorite ? .yellow : .secondary)
                    .modifier(BounceOnChange(value: item.isFavorite))
            }
            .buttonStyle(PlainButtonStyle())
            .opacity(item.isFavorite || isSelected ? 1 : 0)
            .allowsHitTesting(item.isFavorite || isSelected)
            .animation(.easeInOut(duration: 0.2), value: isSelected)
            .animation(.easeInOut(duration: 0.2), value: item.isFavorite)
            .accessibilityLabel(item.isFavorite ? "Remove from favorites" : "Add to favorites")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(backgroundFill))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(isSelected || isMultiSelected ? 0.45 : 0), lineWidth: 1)
        )
        .animation(.spring(response: 0.25, dampingFraction: 0.85), value: isSelected)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .onTapGesture {
            // Cmd+Click for multi-select, regular click for single select
            if NSEvent.modifierFlags.contains(.command) {
                onToggleMultiSelect()
            } else {
                onSelect()
            }
        }
        .onTapGesture(count: 2) {
            // Double click: select and paste
            onSelect()
            onCopy()
        }
        .contextMenu {
            // Deliberately not a right-click menu of everything a row can do. The list is driven
            // by keys and the preview pane already carries the per-item actions; these two are here
            // because they have no other home, and because both belong to what is selected rather
            // than to the row that was clicked. Their titles say so, and only one of them is ever
            // available: a multi-selection is Copy Merged's, anything else is Split's.
            //
            // The shortcuts are here to be *read*. A key equivalent on a contextual menu item is
            // only live while that menu is open, so what makes ⌘M and ⌘⇧M work over the list is
            // `handleKeyEvent`, as it is for every other key in the popover: do not delete that
            // case in the belief that these two lines have taken it over. They earn their place
            // because a menu entry is where a user meets the action, and an action nobody knows has
            // a shortcut is an action nobody stops using the menu for.
            Button(mergeActionTitle, action: onCopyMerged)
                .keyboardShortcut("m", modifiers: .command)
                .disabled(!canCopyMerged)
            Button(splitActionTitle, action: onSplit)
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!canSplit)
        }
    }
    
    private var backgroundFill: Color {
        if isMultiSelected { return Color.accentColor.opacity(0.2) }
        if isSelected { return Color.accentColor.opacity(0.14) }
        return isHovered ? Color.primary.opacity(0.05) : .clear
    }

    /// Every row shows what it holds: an image its thumbnail, anything else a glyph for its kind.
    @ViewBuilder private var leadingChip: some View {
        if item.type == .image, !shouldMask, item.isImageLoaded, let image = item.content as? NSImage {
            Image(nsImage: item.rowThumbnail(of: image) ?? image)
                .resizable()
                .aspectRatio(contentMode: .fill)
                .frame(width: 28, height: 28)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                )
        } else if shouldMask {
            ClipboardTypeChip(item: item, isMasked: true)
        } else if let colorSwatch {
            // After the mask, never before it: the swatch is content, and a hidden clip gives
            // away nothing about what it holds until it is revealed.
            ClipboardColorSwatchView(swatch: colorSwatch, size: 18)
        } else {
            ClipboardTypeChip(item: item, isMasked: false)
        }
    }
}

/// What a clip holds, as a glyph on a tinted rounded square, or a lock while it is hidden.
struct ClipboardTypeChip: View {
    private let systemName: String
    private let tint: Color
    private let label: LocalizedStringKey

    init(item: ClipboardItem, isMasked: Bool) {
        let glyph = Self.glyph(for: item, isMasked: isMasked)
        systemName = glyph.name
        tint = glyph.tint
        label = glyph.label
    }

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: 22, height: 22)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(tint.opacity(0.15)))
            .accessibilityLabel(label)
    }

    private static func glyph(for item: ClipboardItem, isMasked: Bool) -> (name: String, tint: Color, label: LocalizedStringKey) {
        if isMasked { return ("lock.fill", .orange, "Hidden") }
        switch item.type {
        case .text:
            return isLink(item) ? ("link", .teal, "Link") : ("text.alignleft", .blue, "Text")
        case .image:
            return ("photo.fill", .green, "Image")
        case .file:
            return ("folder.fill", .orange, "Files")
        }
    }

    /// A clip that is one web address. Bounded in bytes, not characters, since one character can be any length.
    private static func isLink(_ item: ClipboardItem) -> Bool {
        guard item.type == .text, let text = item.content as? String, text.utf8.prefix(2_049).count <= 2_048 else { return false }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host != nil
    }
}

/// The symbol bounces when `value` changes, where macOS has the effect (14 and later).
struct BounceOnChange<Value: Equatable>: ViewModifier {
    let value: Value

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.symbolEffect(.bounce, value: value)
        } else {
            content
        }
    }
}
