#if DEBUG
import AppKit

/// Synthetic clips for the `#Preview`s and `SnapshotTests`, in a store, defaults suite and pasteboard
/// of their own: nothing here may show or touch the owner's history.
enum PreviewFixtures {
    /// Newest first, as the popover lists them.
    static func items(now: Date = Date()) -> [ClipboardItem] {
        func minutesAgo(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        return [
            ClipboardItem(
                id: UUID(), content: "Meet at the north entrance at 10:30", type: .text,
                timestamp: minutesAgo(1), sourceBundleIdentifier: "com.apple.MobileSMS"
            ),
            ClipboardItem(
                id: UUID(), content: "func greet(_ name: String) -> String {\n    \"Hello, \\(name)!\"\n}", type: .text,
                timestamp: minutesAgo(4), note: "Swift sample", sourceBundleIdentifier: "com.apple.dt.Xcode"
            ),
            ClipboardItem(
                id: UUID(), content: "https://example.com/docs/getting-started", type: .text,
                timestamp: minutesAgo(12), sourceBundleIdentifier: "com.apple.Safari"
            ),
            ClipboardItem(
                id: UUID(), content: image(), type: .image,
                timestamp: minutesAgo(30), sourceBundleIdentifier: "com.apple.Preview"
            ),
            ClipboardItem(
                id: UUID(), content: "Quarterly review: agenda and notes", type: .text,
                timestamp: minutesAgo(90), isFavorite: true
            ),
            hidden(minutesAgo: 180),
        ]
    }

    /// Hidden by hand, as a person hides something private; the text itself is harmless.
    static func hidden(minutesAgo minutes: Double = 0, now: Date = Date(), sourceBundleIdentifier: String? = nil) -> ClipboardItem {
        ClipboardItem(
            id: UUID(), content: "Gift idea for Sam: a pottery class", type: .text,
            timestamp: now.addingTimeInterval(-minutes * 60), isSensitive: true,
            sourceBundleIdentifier: sourceBundleIdentifier
        )
    }

    static func image() -> NSImage {
        NSImage(size: NSSize(width: 480, height: 300), flipped: false) { rect in
            NSGradient(starting: .systemTeal, ending: .systemIndigo)?.draw(in: rect, angle: 90)
            NSColor.systemYellow.setFill()
            NSBezierPath(ovalIn: NSRect(x: 340, y: 180, width: 80, height: 80)).fill()
            NSColor.systemGreen.setFill()
            NSRect(x: 0, y: 0, width: rect.width, height: 70).fill()
            return true
        }
    }

    /// A monitor that loads `items` from `persistence`, asynchronously. It reads only `pasteboard`,
    /// which must be a named one of the caller's, never `.general`.
    static func monitor(
        items: [ClipboardItem],
        persistence: PersistenceManager,
        preferences: UserPreferencesManager,
        pasteboard: NSPasteboard
    ) -> ClipboardMonitor {
        items.forEach { persistence.saveClipboardItem($0) }
        return ClipboardMonitor(userPreferences: preferences, persistenceManager: persistence, pasteboard: pasteboard)
    }

    /// For a `#Preview`, which has no teardown: a store under the temporary folder and one defaults
    /// suite shared by every preview.
    static func make(items: [ClipboardItem] = items()) -> (monitor: ClipboardMonitor, preferences: UserPreferencesManager) {
        let name = "MacClipboardPreview-\(UUID().uuidString)"
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        // Nil only for the app's own domain or the global one.
        let preferences = UserPreferencesManager(defaults: UserDefaults(suiteName: "MacClipboardPreviews")!)
        let monitor = monitor(
            items: items,
            persistence: PersistenceManager(storeLocation: .directory(directory)),
            preferences: preferences,
            pasteboard: NSPasteboard(name: NSPasteboard.Name(name))
        )
        return (monitor, preferences)
    }
}

/// The popover's host with nothing behind it.
final class PreviewPopoverHost: PopoverHost {
    let permissionManager: PermissionManager
    let editDraft = ClipboardEditDraftStore()
    @Published var isGlobalHotkeyUnavailable: Bool
    var isGlobalHotkeyUnavailablePublisher: Published<Bool>.Publisher { $isGlobalHotkeyUnavailable }

    init(accessibilityGranted: Bool = true, isGlobalHotkeyUnavailable: Bool = false) {
        permissionManager = PermissionManager(granted: accessibilityGranted)
        self.isGlobalHotkeyUnavailable = isGlobalHotkeyUnavailable
    }

    func showSettings() {}
    func hidePopover() {}
    func updatePopoverSize(to size: NSSize) {}
    func hidePopoverAndActivatePreviousApp() {}
    func schedulePasteAfterActivation() {}
}
#endif
