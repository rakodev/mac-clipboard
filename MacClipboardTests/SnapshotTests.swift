import XCTest
import SwiftUI
@testable import MacClipboard

/// Renders the popover, its rows and Settings from `PreviewFixtures`, in light and dark, into
/// `build/snapshots/` for a person to look at, as MacStats does. Nothing is compared against
/// reference images: each test checks only that something was drawn, at a sane size, in the
/// requested appearance.
///
/// The fixtures live in a store, defaults suite and pasteboard of the test's own: the real history
/// must never be rendered. The test host is never the active app, so AppKit-backed controls draw in
/// their inactive style.
final class SnapshotTests: StoreBackedTestCase {
    private static let outputDirectory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("build/snapshots", isDirectory: true)

    private static let scale: CGFloat = 2

    private enum Appearance: String, CaseIterable {
        case light, dark

        var appearance: NSAppearance {
            NSAppearance(named: self == .light ? .aqua : .darkAqua)!
        }
    }

    private var preferences: UserPreferencesManager!
    private var pasteboard: NSPasteboard!
    private var windows: [NSWindow] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: Self.outputDirectory, withIntermediateDirectories: true)
        preferences = UserPreferencesManager(defaults: try makeTestDefaults())
        preferences.imageStorageCompacted = true
        pasteboard = NSPasteboard(name: NSPasteboard.Name("MacClipboardTests-\(UUID().uuidString)"))
    }

    override func tearDownWithError() throws {
        // The views hold the monitor, which has to be gone before the store is removed.
        windows.forEach { $0.contentView = nil }
        windows = []
        pasteboard?.releaseGlobally()
        pasteboard = nil
        preferences = nil
        try super.tearDownWithError()
    }

    // MARK: - The popover

    func testPopover() throws {
        let items = PreviewFixtures.items()
        try snapshotPopover(items: items, named: "popover") { texts in
            XCTAssertTrue(texts.contains(items[0].fullText), "the preview shows the newest clip")
        }
    }

    func testPopoverWithNothingCopiedYet() throws {
        try snapshotPopover(items: [], named: "popover-empty")
    }

    func testPopoverWithAHiddenItemSelected() throws {
        // An app that is not installed shows as its identifier: a long name beside all four actions.
        let hidden = PreviewFixtures.hidden(sourceBundleIdentifier: "com.example.QuarterlyPlanningAssistant")
        let older = PreviewFixtures.items(now: Date().addingTimeInterval(-60))
        try snapshotPopover(items: [hidden] + older, named: "popover-hidden") { texts in
            XCTAssertFalse(texts.contains { $0.contains(hidden.fullText) }, "a hidden clip's text is in no text view")
        }
    }

    func testPopoverBanners() throws {
        preferences.capturePaused = true
        let host = PreviewPopoverHost(accessibilityGranted: false, isGlobalHotkeyUnavailable: true)
        try snapshotPopover(items: PreviewFixtures.items(), host: host, named: "popover-banners")
    }

    func testRows() throws {
        let monitor = try loadedMonitor(PreviewFixtures.items())
        let formatter = ClipboardTimeAgo.makeFormatter()
        for appearance in Appearance.allCases {
            for (index, item) in monitor.clipboardHistory.enumerated() {
                let row = ClipboardItemRow(
                    item: item,
                    isSelected: index == 0,
                    isMultiSelected: false,
                    isRevealed: false,
                    onSelect: {},
                    onCopy: {},
                    onToggleFavorite: {},
                    onToggleMultiSelect: {},
                    onToggleReveal: {},
                    timeAgoText: ClipboardTimeAgo.string(for: item.timestamp, relativeTo: Date(), formatter: formatter),
                    mergeActionTitle: "",
                    canCopyMerged: false,
                    onCopyMerged: {},
                    splitActionTitle: "",
                    canSplit: false,
                    onSplit: {}
                )
                // Padded so the corner shows the background, not a selected row's highlight.
                try snapshot(row.frame(width: 260).padding(8), appearance: appearance, named: "row-\(index)-\(item.type)-\(appearance)")
            }
        }
    }

    func testSettings() throws {
        let monitor = try loadedMonitor(PreviewFixtures.items())
        for appearance in Appearance.allCases {
            let view = SettingsView(clipboardMonitor: monitor, preferences: preferences)
            // As the window opens, then tall enough for every row at that width and at the minimum.
            try snapshot(view, appearance: appearance, named: "settings-\(appearance)")
            try snapshot(view, size: CGSize(width: 520, height: 1650), appearance: appearance, named: "settings-all-\(appearance)")
            try snapshot(view, size: CGSize(width: 460, height: 1700), appearance: appearance, named: "settings-narrow-\(appearance)")
        }
    }

    func testImageViewer() throws {
        for appearance in Appearance.allCases {
            try snapshot(ImageModalView(image: PreviewFixtures.image()), appearance: appearance, named: "image-viewer-\(appearance)")
        }
    }

    // MARK: - Fixtures

    private func loadedMonitor(_ items: [ClipboardItem]) throws -> ClipboardMonitor {
        let monitor = PreviewFixtures.monitor(items: items, persistence: persistence, preferences: preferences, pasteboard: pasteboard)
        // SwiftUI keeps the monitor polling past the test, and its next tick would write a defaults suite already removed.
        addTeardownBlock { [weak monitor] in monitor?.setCapturePaused(true) }
        try waitUntil("the fixtures to load") { monitor.clipboardHistory.count == items.count }
        return monitor
    }

    /// `check` gets the text of every text view in the settled popover.
    private func snapshotPopover(
        items: [ClipboardItem],
        host: PreviewPopoverHost = PreviewPopoverHost(),
        named name: String,
        check: ([String]) -> Void = { _ in }
    ) throws {
        let monitor = try loadedMonitor(items)
        for appearance in Appearance.allCases {
            let view = ContentView(clipboardMonitor: monitor, host: host, userPreferences: preferences)
            let drawn = try snapshot(view, settles: true, appearance: appearance, named: "\(name)-\(appearance)")
            XCTAssertEqual(drawn.size.width, 520, "\(name): the popover is a fixed width")
            check(Self.texts(in: drawn.view))
        }
    }

    private static func texts(in view: NSView) -> [String] {
        ((view as? NSTextView).map { [$0.string] } ?? []) + view.subviews.flatMap { texts(in: $0) }
    }

    // MARK: - Rendering

    /// `size` nil uses the view's fitting size. A view that `settles` is drawn again until two
    /// drawings in a row match: the popover fills its list on appear and selects a row after that.
    @discardableResult
    private func snapshot<V: View>(
        _ view: V,
        size: CGSize? = nil,
        settles: Bool = false,
        appearance: Appearance,
        named name: String
    ) throws -> (size: CGSize, view: NSView) {
        // The popover and Settings window draw a background behind the view; a bare hosting view is transparent.
        let host = NSHostingView(rootView: view.background(Color(nsColor: .windowBackgroundColor)))
        host.appearance = appearance.appearance
        let container = BackgroundView(frame: CGRect(origin: .zero, size: size ?? host.fittingSize))
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)

        // Never ordered in: the window only gives the views an appearance and a backing to lay out against.
        let window = NSWindow(contentRect: container.bounds, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.appearance = appearance.appearance
        window.contentView = container
        windows.append(window)

        var bitmap = try draw(container, size: size ?? host.fittingSize, appearance: appearance, named: name)
        if settles {
            let deadline = Date().addingTimeInterval(5)
            while true {
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                let next = try draw(container, size: size ?? host.fittingSize, appearance: appearance, named: name)
                if next.tiffRepresentation == bitmap.tiffRepresentation { break }
                bitmap = next
                guard Date() < deadline else {
                    XCTFail("\(name): still changing after 5 s")
                    break
                }
            }
        }

        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]), name)
        try png.write(to: Self.outputDirectory.appendingPathComponent("\(name).png"))
        assertDrawn(bitmap, appearance: appearance, named: name)
        return (bitmap.size, container)
    }

    private func draw(_ container: NSView, size: CGSize, appearance: Appearance, named name: String) throws -> NSBitmapImageRep {
        XCTAssertGreaterThan(size.width, 0, name)
        XCTAssertGreaterThan(size.height, 0, name)
        container.window?.setContentSize(size)
        container.layoutSubtreeIfNeeded()

        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width * Self.scale),
            pixelsHigh: Int(size.height * Self.scale),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        bitmap.size = size
        appearance.appearance.performAsCurrentDrawingAppearance {
            container.cacheDisplay(in: container.bounds, to: bitmap)
        }
        return bitmap
    }

    /// The corner shows the background, which proves the appearance took effect; enough pixels away
    /// from it prove the content drew.
    private func assertDrawn(_ bitmap: NSBitmapImageRep, appearance: Appearance, named name: String) {
        guard let corner = bitmap.colorAt(x: 0, y: 0)?.usingColorSpace(.deviceRGB) else {
            return XCTFail("\(name): no pixel data")
        }
        switch appearance {
        case .light: XCTAssertGreaterThan(corner.brightnessComponent, 0.7, "\(name): background should be light")
        case .dark: XCTAssertLessThan(corner.brightnessComponent, 0.3, "\(name): background should be dark")
        }

        var drawn = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
            for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if abs(pixel.brightnessComponent - corner.brightnessComponent) > 0.25 { drawn += 1 }
            }
        }
        XCTAssertGreaterThan(drawn, 20, "\(name): looks blank")
    }
}

/// The window background, drawn by AppKit in the current appearance, so a snapshot shows light or dark
/// content on the colour it would sit on.
private final class BackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        dirtyRect.fill()
    }
}
