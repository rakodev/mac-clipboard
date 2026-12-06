import XCTest
import AppKit
@testable import MacClipboard

/// The capture and paste paths, end to end, over a pasteboard and a store of the test's own.
/// `NSPasteboard.general` is the developer's clipboard, so nothing here may touch it.
final class PasteboardCaptureTests: StoreBackedTestCase {
    private var pasteboard: NSPasteboard!
    private var preferences: UserPreferencesManager!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        pasteboard = NSPasteboard(name: NSPasteboard.Name("MacClipboardTests-\(UUID().uuidString)"))
        suiteName = "MacClipboardTests-\(UUID().uuidString)"
        preferences = UserPreferencesManager(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
        preferences.imageStorageCompacted = true
    }

    override func tearDownWithError() throws {
        pasteboard?.releaseGlobally()
        pasteboard = nil
        preferences = nil
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        suiteName = nil
        try super.tearDownWithError()
    }

    private func makeMonitor() -> ClipboardMonitor {
        ClipboardMonitor(userPreferences: preferences, persistenceManager: persistence, pasteboard: pasteboard)
    }

    private func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    private func copy(_ image: NSImage) {
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    /// Copies `text` and waits for the monitor to record it. Capture runs on a timer, so a clip
    /// copied after this returns is read on a later tick than anything copied before it.
    private func copyAndWait(_ text: String, into monitor: ClipboardMonitor) throws {
        copy(text)
        try waitUntil("\"\(text)\" to be captured") { monitor.clipboardHistory.first?.fullText == text }
    }

    // MARK: - The launch read

    func testTheLaunchReadLeavesTheNewestRowAsItWasWhenItHoldsTheSameClip() throws {
        let newest = ClipboardItem(
            id: UUID(),
            content: "copied in Safari yesterday",
            type: .text,
            timestamp: Self.date(daysAgo: 1),
            sourceBundleIdentifier: "com.apple.Safari"
        )
        persistence.saveClipboardItem(newest)
        copy("copied in Safari yesterday")

        let monitor = makeMonitor()
        try waitUntil("the history to load") { monitor.clipboardHistory.count == 1 }
        // A later clip proves the launch read has run, since it runs before the first tick.
        try copyAndWait("copied after launch", into: monitor)

        XCTAssertEqual(monitor.clipboardHistory.count, 2, "the launch read added a second row for the same clip")
        let kept = monitor.clipboardHistory[1]
        XCTAssertEqual(kept.id, newest.id, "the launch read replaced the row it found on the pasteboard")
        XCTAssertEqual(kept.sourceBundleIdentifier, "com.apple.Safari", "the launch read renamed the clip's source")
        XCTAssertEqual(kept.timestamp, newest.timestamp, "the launch read re-stamped the clip with now")
    }

    /// The last session skipped this clip (an excluded app's, or one copied while capture was
    /// paused) and adopted its change count. Reading it at launch would record it after all.
    func testTheLaunchReadLeavesAloneAClipTheLastSessionAlreadyHandled() throws {
        copy("copied in an excluded app")
        preferences.lastAdoptedPasteboardChangeCount = pasteboard.changeCount

        let monitor = makeMonitor()
        try copyAndWait("copied after launch", into: monitor)

        XCTAssertFalse(
            monitor.clipboardHistory.contains { $0.fullText == "copied in an excluded app" },
            "the launch read recorded a clip the last session had decided not to"
        )
        XCTAssertEqual(preferences.lastAdoptedPasteboardChangeCount, pasteboard.changeCount)
    }

    /// The same words with new formatting are a new copy, and pasting the old row would paste the
    /// old formatting.
    func testTheLaunchReadRecordsTheSameWordsCopiedWithNewFormatting() throws {
        persistence.saveClipboardItem(
            ClipboardItem(id: UUID(), content: "same words", type: .text, timestamp: Self.date(daysAgo: 1))
        )
        pasteboard.clearContents()
        pasteboard.setData(ClipboardRichTextTests.rtf("same words"), forType: .rtf)
        pasteboard.setString("same words", forType: .string)

        let monitor = makeMonitor()
        try waitUntil("the formatted copy to replace the plain row") { monitor.clipboardHistory.first?.rtfData != nil }

        XCTAssertEqual(monitor.clipboardHistory.count, 1)
    }

    func testAClipCopiedWhileTheAppWasNotRunningIsCapturedWithNoSource() throws {
        persistence.saveClipboardItem(
            ClipboardItem(id: UUID(), content: "from last session", type: .text, timestamp: Self.date(daysAgo: 1))
        )
        copy("copied while MacClipboard was not running")

        let monitor = makeMonitor()
        try waitUntil("the clip to be captured at launch") {
            monitor.clipboardHistory.first?.fullText == "copied while MacClipboard was not running"
        }

        let captured = try XCTUnwrap(monitor.clipboardHistory.first)
        XCTAssertNil(captured.sourceBundleIdentifier, "whatever is in front at launch is not where the clip came from")
        XCTAssertEqual(monitor.clipboardHistory.count, 2)
        try waitUntil("the clip to be saved") { self.storedIDs().contains(captured.id) }
    }

    /// A pasteboard untouched since login is at 0, the count the monitor starts from. The first copy
    /// must not be taken for the launch read, which names no app and so skips the excluded ones.
    func testTheFirstCopyOntoAnUntouchedPasteboardIsStillCheckedAgainstTheExcludedApps() throws {
        guard let frontmost = ClipboardSource.storableBundleIdentifier(
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        ) else {
            throw XCTSkip("needs an app in front to exclude")
        }
        XCTAssertEqual(pasteboard.changeCount, 0)
        let monitor = makeMonitor()
        try waitUntil("the monitor's first look") { self.preferences.lastAdoptedPasteboardChangeCount == 0 }

        preferences.excludedBundleIdentifiers = [frontmost]
        copy("copied in an excluded app")
        try waitUntil("the monitor to see the copy") {
            self.preferences.lastAdoptedPasteboardChangeCount == self.pasteboard.changeCount
        }
        preferences.excludedBundleIdentifiers = []
        try copyAndWait("copied once nothing was excluded", into: monitor)

        XCTAssertFalse(
            monitor.clipboardHistory.contains { $0.fullText == "copied in an excluded app" },
            "the first copy was taken for the launch read and recorded with no app to exclude"
        )
    }

    // MARK: - "Save images to disk" off

    func testWithSavingImagesOffAnImageIsCapturedButNeverWritten() throws {
        preferences.saveImages = false
        let monitor = makeMonitor()
        try copyAndWait("before the image", into: monitor)

        copy(Self.image(size: 24))
        try waitUntil("the image to be captured") { monitor.clipboardHistory.first?.type == .image }
        let image = try XCTUnwrap(monitor.clipboardHistory.first)

        try copyAndWait("after the image", into: monitor)
        let after = try XCTUnwrap(monitor.clipboardHistory.first)
        try waitUntil("the text after the image to be saved") { self.storedIDs().contains(after.id) }

        let stored = persistence.loadClipboardHistory()
        XCTAssertFalse(stored.contains { $0.id == image.id }, "an image was written with saving images off")
        XCTAssertFalse(stored.contains { $0.type == .image }, "the next launch would show an image with nothing behind it")
        XCTAssertEqual(stored.count, 2, "the text around the image should still have been saved")
    }

    func testWithSavingImagesOffAReCopiedStoredImageKeepsItsRow() throws {
        let monitor = makeMonitor()
        try copyAndWait("before the image", into: monitor)
        let image = Self.image(size: 24)
        copy(image)
        try waitUntil("the image to be captured") { monitor.clipboardHistory.first?.type == .image }
        let original = monitor.clipboardHistory[0]
        try waitUntil("the image to be saved") { self.storedIDs().contains(original.id) }
        monitor.toggleFavorite(original)
        try waitUntil("the star to be saved") {
            self.persistence.loadClipboardHistory().first { $0.id == original.id }?.isFavorite == true
        }
        try copyAndWait("copied since", into: monitor)

        preferences.saveImages = false
        copy(image)
        try waitUntil("the re-copied image to move to the top") { monitor.clipboardHistory.first?.type == .image }
        let replacement = monitor.clipboardHistory[0]
        XCTAssertNotEqual(replacement.id, original.id, "expected the re-copy to replace the stored row")
        XCTAssertTrue(replacement.isFavorite)

        // Dropping the stored favorite for a row that is never written would lose it at the next quit.
        try waitUntil("the replacement to be written in place of the original") {
            let ids = self.storedIDs()
            return ids.contains(replacement.id) && !ids.contains(original.id)
        }
        XCTAssertEqual(persistence.loadClipboardHistory().first { $0.id == replacement.id }?.isFavorite, true)
    }

    /// Past the newest few, a stored image is unloaded and read back from disk when needed. One that
    /// was never written cannot be, so it leaves the history instead of becoming a row with nothing
    /// behind it, unless it is a favorite.
    func testWithSavingImagesOffOlderImagesLeaveTheHistoryInsteadOfBreaking() throws {
        preferences.saveImages = false
        let monitor = makeMonitor()
        try copyAndWait("before the images", into: monitor)

        var captured: [ClipboardItem] = []
        for index in 0...ClipboardMonitor.maxLoadedImages + 1 {
            copy(Self.image(size: 8 + index))
            try waitUntil("image \(index) to be captured") {
                monitor.clipboardHistory.first?.type == .image && !captured.contains { $0.id == monitor.clipboardHistory[0].id }
            }
            captured.append(monitor.clipboardHistory[0])
            if index == 0 { monitor.toggleFavorite(captured[0]) }
        }

        let images = monitor.clipboardHistory.filter { $0.type == .image }
        XCTAssertTrue(images.allSatisfy(\.isImageLoaded), "an image with no bytes on disk was unloaded")
        XCTAssertFalse(images.contains { $0.id == captured[1].id }, "the oldest unstarred image should have left the history")
        XCTAssertTrue(images.contains { $0.id == captured[0].id }, "a starred image left the history")
        XCTAssertEqual(images.count, ClipboardMonitor.maxLoadedImages + 1)
    }

    // MARK: - Pasting

    func testAnItemWithNothingToWriteLeavesTheClipboardAlone() throws {
        preferences.capturePaused = true
        copy("what the user copied last")
        let changeCount = pasteboard.changeCount
        let monitor = makeMonitor()

        // An image whose bytes are gone: not in memory, and nothing in the store to load.
        let gone = ClipboardItem(id: UUID(), content: NSNull(), type: .image, timestamp: Date(), isImageLoaded: false)

        XCTAssertFalse(monitor.copyToClipboard(gone), "a paste of nothing has to be reported, so no ⌘V is sent")
        XCTAssertEqual(pasteboard.changeCount, changeCount, "the clipboard was cleared for a paste of nothing")
        XCTAssertEqual(pasteboard.string(forType: .string), "what the user copied last")
    }

    func testAnItemWithContentIsPutOnTheClipboard() throws {
        preferences.capturePaused = true
        copy("what the user copied last")
        let monitor = makeMonitor()

        let item = ClipboardItem(id: UUID(), content: "pasted from history", type: .text, timestamp: Date())

        XCTAssertTrue(monitor.copyToClipboard(item))
        XCTAssertEqual(pasteboard.string(forType: .string), "pasted from history")
    }
}
