import SwiftUI
import CoreGraphics
import ApplicationServices

struct ClipboardEmptyStateView: View {
    let selectedFilter: FilterTab
    /// "Copy something to get started" is wrong advice while capture is off: copying something
    /// would change nothing. The banner above says the same thing, but this is the part of the
    /// popover a user with no history is actually reading.
    let isCapturePaused: Bool
    /// The global hotkey, or nil when it is off or another app holds it.
    let hotkey: String?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: iconName)
                .font(.system(size: 36, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .frame(width: 84, height: 84)
                .background(Circle().fill(Color.accentColor.opacity(0.12)))
                .accessibilityHidden(true)

            Text(titleKey)
                .font(.system(.title2, design: .rounded).weight(.semibold))

            Text(subtitleKey)
                .font(.system(.body, design: .rounded))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if let shortcutKey {
                Text(shortcutKey)
                    .font(.system(.caption, design: .rounded))
                    .foregroundColor(.secondary.opacity(0.7))
                    .padding(.top, 4)
            } else if let hotkey, selectedFilter == .all, !isCapturePaused {
                HStack(spacing: 6) {
                    Text("Open it from anywhere with")
                    ClipboardKeycap(text: hotkey)
                }
                .font(.system(.callout, design: .rounded))
                .foregroundColor(.secondary)
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var iconName: String {
        if isCapturePaused, selectedFilter == .all {
            return "pause.circle"
        }

        switch selectedFilter {
        case .all:
            return "doc.on.clipboard"
        case .favorites:
            return "star"
        case .images:
            return "photo"
        case .hidden:
            return "eye.slash"
        }
    }

    private var titleKey: LocalizedStringKey {
        if isCapturePaused, selectedFilter == .all {
            return "Capture is paused"
        }

        switch selectedFilter {
        case .all:
            return "No clipboard history"
        case .favorites:
            return "No favorites"
        case .images:
            return "No images"
        case .hidden:
            return "No hidden items"
        }
    }

    private var subtitleKey: LocalizedStringKey {
        if isCapturePaused, selectedFilter == .all {
            return "Resume capture to start saving copies again"
        }

        switch selectedFilter {
        case .all:
            return "Copy something to get started"
        case .favorites:
            return "Star items to keep them permanently — favorites are never auto-deleted"
        case .images:
            return "Copy an image to see it here"
        case .hidden:
            return "Mark items as sensitive to hide them"
        }
    }

    private var shortcutKey: LocalizedStringKey? {
        switch selectedFilter {
        case .all:
            return nil
        case .favorites:
            return "⌘D to toggle favorite"
        case .images:
            return "⌘Z to zoom images"
        case .hidden:
            return "⌘H to toggle sensitive"
        }
    }
}

/// A shortcut drawn as a key.
private struct ClipboardKeycap: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(.callout, design: .rounded).weight(.semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(0.06)))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.18), lineWidth: 1)
            )
    }
}
