import Foundation
import AppKit
import CryptoKit

class ClipboardMonitor: ObservableObject {
    @Published var clipboardHistory: [ClipboardItem] = []

    /// Mirrors `UserPreferencesManager.capturePaused` so the menu bar icon and the popover can
    /// observe it. Changed only through `setCapturePaused`.
    @Published private(set) var isCapturePaused: Bool
    private var changeCount: Int = 0
    /// Whether `changeCount` holds a count read from the pasteboard rather than its initial 0.
    ///
    /// Only the missed-write log needs it: at launch the pasteboard's count is however many writes the
    /// machine has seen since it booted, so the first read would report thousands of missed clips
    /// every launch and the number would stop being worth reading.
    private var hasReadChangeCount = false
    private var timer: Timer?
    private var isPausing = false
    private var userPreferences: UserPreferencesManager
    private var persistenceManager: PersistenceManager
    /// Injected so a test can exercise `recognizeText` without Vision and without a fixture image
    /// that happens to contain legible text.
    private let textRecognizer: ImageTextRecognizing
    /// `.general` everywhere but a test, which passes a privately named pasteboard: the general one
    /// is the developer's own clipboard.
    private let pasteboard: NSPasteboard
    /// Serial, so writes reach the store in the order they were made: a star and the unstar after it
    /// must not land the other way round.
    private let persistenceQueue = DispatchQueue(label: "com.macclipboard.persistence", qos: .utility)
    private var maintenanceTimer: Timer?
    private var pendingChangeCount: Int?
    /// The frontmost app read when the change was first noticed, held for the retry. Re-reading it
    /// when the retry finally succeeds would name whichever app the user has switched to since.
    private var pendingSourceBundleIdentifier: String?
    private var pendingIsLaunchRead = false
    private var pendingCaptureAttempts: Int = 0
    private var pendingCaptureRetryScheduled = false
    private let maxPendingCaptureAttempts = 20
    private let pendingCaptureRetryDelay: TimeInterval = 0.25
    /// Images whose bytes exist only in memory, because saving, or saving images, was off when they
    /// were captured. Nothing could load one back, so `unloadOldImages` never unloads one. Main
    /// thread only.
    private var memoryOnlyImageIDs: Set<UUID> = []

    init(userPreferences: UserPreferencesManager = UserPreferencesManager.shared,
         persistenceManager: PersistenceManager = PersistenceManager.shared,
         textRecognizer: ImageTextRecognizing = VisionImageTextRecognizer(),
         pasteboard: NSPasteboard = .general) {
        self.userPreferences = userPreferences
        self.persistenceManager = persistenceManager
        self.textRecognizer = textRecognizer
        self.pasteboard = pasteboard
        self.isCapturePaused = userPreferences.capturePaused

        // Load persisted history first. A pause survives a relaunch, so a paused app comes back
        // paused: the timer is never started, and the popover and the menu bar icon say so.
        self.loadPersistedHistory { [weak self] in
            guard let self, !self.isCapturePaused else { return }
            self.startMonitoring()
        }

        startMaintenanceTimer()
        compactImageStorageIfNeeded()
        
        // Listen for preferences changes to trim history if needed
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(preferencesChanged),
            name: UserDefaults.didChangeNotification,
            object: nil
        )

        // Listen for auto-sensitive setting being enabled
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(autoSensitiveSettingEnabled),
            name: .autoSensitiveSettingEnabled,
            object: nil
        )

        // Listen for password-like setting being enabled
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(passwordLikeSettingEnabled),
            name: .passwordLikeSettingEnabled,
            object: nil
        )
    }
    
    deinit {
        stopMonitoring()
        stopMaintenanceTimer()
        NotificationCenter.default.removeObserver(self)
    }
    
    private func startMonitoring() {
        // Idempotent: resuming and the initial history load can both reach this, and two timers
        // would poll the pasteboard twice a tick for ever.
        stopMonitoring()

        // `ClipboardPolling.interval` is the one place the cadence is written down; see there for why
        // it is not a preference and what the width of a tick costs the user.
        let monitoringTimer = Timer(timeInterval: ClipboardPolling.interval, repeats: true) { [weak self] _ in
            self?.checkClipboard()
        }
        RunLoop.main.add(monitoringTimer, forMode: .common)
        timer = monitoringTimer
        
        // Initial check
        checkClipboard()
    }
    
    private func stopMonitoring() {
        timer?.invalidate()
        timer = nil
    }
    
    
    /// Re-encodes a pre-existing history's uncompressed images, once per install.
    ///
    /// New clips are stored as PNG from here on, but an installed copy upgrading into this can be
    /// holding a gigabyte of TIFF that no retention setting would ever have explained. Runs at
    /// utility priority so it stays out of the way of the first paste after launch.
    private func compactImageStorageIfNeeded() {
        guard userPreferences.persistenceEnabled, !userPreferences.imageStorageCompacted else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let reclaimed = self.persistenceManager.compactImageStorage()

            DispatchQueue.main.async {
                // Set only after a completed pass, so an interrupted one runs again next launch.
                self.userPreferences.imageStorageCompacted = true
                if reclaimed > 0 {
                    Logging.info("💾 Reclaimed \(reclaimed / 1_048_576) MB by re-encoding stored images")
                }
            }
        }
    }

    private func startMaintenanceTimer() {
        // Run maintenance every hour
        maintenanceTimer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in
            self?.performMaintenance()
        }
    }
    
    private func stopMaintenanceTimer() {
        maintenanceTimer?.invalidate()
        maintenanceTimer = nil
    }
    
    private func loadPersistedHistory(completion: @escaping () -> Void) {
        guard userPreferences.persistenceEnabled else {
            completion()
            return
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let persistedItems = self.persistenceManager.loadClipboardHistory(limit: self.userPreferences.maxClipboardItems)

            DispatchQueue.main.async {
                self.clipboardHistory = persistedItems
                completion()
            }
        }
    }
    
    /// Saves `item`, then removes any rows it replaces. Both run on the same queue, in that
    /// order, so there is no moment where neither the old row nor the new one is on disk.
    ///
    /// With "Save images to disk" off a new image is kept in memory only. One that replaces an image
    /// already on disk, or restores one, is still written: dropping the stored row for one that is
    /// never saved would lose a favorite at the next quit.
    private func saveItemToPersistence(
        _ item: ClipboardItem, superseding supersededIDs: Set<UUID> = [], restoringStoredRow: Bool = false
    ) {
        let replacesStoredRow = restoringStoredRow || !supersededIDs.isSubset(of: memoryOnlyImageIDs)
        memoryOnlyImageIDs.subtract(supersededIDs)

        if item.type == .image {
            guard userPreferences.persistenceEnabled && (userPreferences.saveImages || replacesStoredRow) else {
                memoryOnlyImageIDs.insert(item.id)
                return
            }
        }
        guard userPreferences.persistenceEnabled else { return }

        self.persistenceQueue.async {
            self.persistenceManager.saveClipboardItem(item)

            if !supersededIDs.isEmpty {
                self.persistenceManager.deleteItems(withIds: supersededIDs)
            }
        }
    }

    /// Ages out and evicts rows in the store, then drops the same rows from memory, where they would
    /// otherwise stay until the next launch: starring one, or adding a note, would update nothing on
    /// disk, and an evicted image would have nothing to paste.
    func performMaintenance(completion: (() -> Void)? = nil) {
        guard userPreferences.persistenceEnabled else {
            completion?()
            return
        }

        DispatchQueue.global(qos: .utility).async {
            self.persistenceManager.purgeHistory()
            var removed = self.persistenceManager.cleanupOldItems(olderThan: self.userPreferences.persistenceDays)

            // Images age out on their own, shorter clock. Keeping a text clip costs a few hundred
            // bytes and it is often something you come back to; keeping an image costs thousands
            // of times more and it has usually been pasted once and forgotten.
            removed.formUnion(self.persistenceManager.cleanupOldItems(
                olderThan: self.userPreferences.imagePersistenceDays,
                scope: .images
            ))

            // Then, if the store is still over budget, drop oldest images until it fits. This used
            // to halve the retention window once instead, which could never get under the limit:
            // it just kept history at half the age the user asked for, every hour, for ever.
            let limit = Int64(self.userPreferences.maxStorageSize) * 1024 * 1024
            removed.formUnion(self.persistenceManager.evictImagesUntilWithin(byteLimit: limit))

            DispatchQueue.main.async {
                // Starred while this pass was deleting it, so the star found no row to update: written
                // back rather than dropped. An unloaded image has nothing left to write.
                let starred = self.clipboardHistory.filter {
                    removed.contains($0.id) && $0.isFavorite && !$0.needsImageLoad
                }
                let starredIDs = Set(starred.map(\.id))
                self.clipboardHistory.removeAll { removed.contains($0.id) && !starredIDs.contains($0.id) }
                starred.forEach { self.saveItemToPersistence($0, restoringStoredRow: true) }
                completion?()
            }
        }
    }
    
    private func checkClipboard() {
        // Capture the user switched off. The timer is stopped as well, so this mainly guards the
        // calls that do not come from it: `refreshClipboardNow` on every popover open, and the
        // initial check when monitoring starts.
        guard !isCapturePaused else { return }

        // Skip monitoring if we're currently pasting
        guard !isPausing else { return }

        // Check if clipboard content changed
        if ClipboardCapturePause.hasUnseenClip(pasteboardChangeCount: pasteboard.changeCount, lastSeenChangeCount: changeCount) {
            // The first read since launch finds whatever the pasteboard held while the app was not
            // running: usually the clip captured last time, otherwise one copied in the meantime.
            let isLaunchRead = !hasReadChangeCount
            // The last session already captured, skipped or wrote this very clip. Reading it again
            // would record an excluded app's clip, or one copied while capture was paused.
            let lastSessionHandledIt = isLaunchRead
                && pasteboard.changeCount == userPreferences.lastAdoptedPasteboardChangeCount
            logMissedWrites(pasteboardChangeCount: pasteboard.changeCount)
            adoptChangeCount(pasteboard.changeCount)
            cancelPendingCapture()
            guard !lastSessionHandledIt else { return }

            // Decided before the pasteboard is read, and never queued for a retry: a skipped clip
            // is meant to leave no trace at all. `changeCount` has already moved, so a skip is
            // final rather than reconsidered on the next tick.
            let read = captureRead(isLaunchRead: isLaunchRead)
            guard read.decision == .capture else {
                logSkippedCapture(read.decision)
                return
            }

            // Get clipboard content
            if let content = getClipboardContent(sourceBundleIdentifier: read.sourceBundleIdentifier) {
                record(content, isLaunchRead: isLaunchRead)
            } else {
                pendingChangeCount = changeCount
                pendingSourceBundleIdentifier = read.sourceBundleIdentifier
                pendingIsLaunchRead = isLaunchRead
                schedulePendingCaptureRetry()
            }
        } else if !hasReadChangeCount {
            // A pasteboard untouched since login is still at 0, so nothing changed, but this look is the
            // launch read all the same: the first copy must not be taken for it and skip the app check.
            adoptChangeCount(pasteboard.changeCount)
        }
    }

    /// Adds a captured clip to the history, except that the launch read leaves the newest row alone
    /// when it holds the same clip, formatting included: recording it again would replace that row
    /// with a new id, a "now" time and no source, at every launch.
    private func record(_ item: ClipboardItem, isLaunchRead: Bool) {
        if isLaunchRead, let newest = clipboardHistory.first, newest.contentEquals(item),
           newest.rtfData == item.rtfData, newest.htmlData == item.htmlData {
            return
        }
        addToHistory(item)
    }

    /// What one look at the frontmost app answered: whether to record the clip, and which app to
    /// record it against.
    ///
    /// Both come out of the same read on purpose. Asking `NSWorkspace` a second time for the source
    /// would let the guard and the recorded app disagree, so a clip could be kept because Slack was
    /// not excluded and then be labelled as coming from Mail.
    private struct CaptureRead {
        let decision: ClipboardCapturePolicy.Decision
        let sourceBundleIdentifier: String?
    }

    /// The capture guard's inputs, gathered at the moment a change is noticed.
    ///
    /// `frontmostApplication` is read here and nowhere else on this path. One tick of
    /// `ClipboardPolling.interval` after the copy at worst, so it is a good guess at the source of the
    /// clip rather than a fact, which is the known limit stated in the Settings copy and the reason
    /// `ClipboardSource` says not to sharpen it with activation history; the concealed-type check
    /// beside it is exact, because the source app sets that marker itself.
    ///
    /// The launch read names no app: whatever is in front then (Finder at login, Terminal after an
    /// upgrade) is not where a clip copied while MacClipboard was not running came from.
    private func captureRead(isLaunchRead: Bool) -> CaptureRead {
        let frontmostBundleIdentifier = isLaunchRead ? nil : ClipboardSource.storableBundleIdentifier(
            NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        )

        return CaptureRead(
            decision: ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: SensitiveContentDetector.hasSensitivePasteboardType(pasteboard),
                skipConcealedClips: userPreferences.skipConcealedClips,
                sourceBundleIdentifier: frontmostBundleIdentifier,
                excludedBundleIdentifiers: userPreferences.excludedBundleIdentifierSet
            ),
            sourceBundleIdentifier: frontmostBundleIdentifier
        )
    }

    /// The one place `changeCount` is assigned, so every count the app adopts (a capture, a skip, a
    /// resume, the app's own write) is also the baseline the next tick measures its delta against,
    /// and the next launch's.
    private func adoptChangeCount(_ count: Int) {
        changeCount = count
        hasReadChangeCount = true
        userPreferences.lastAdoptedPasteboardChangeCount = count
    }

    /// Says so when a tick finds the pasteboard has been written more than once since the last read.
    ///
    /// The point is to turn "a fast second copy is lost" from an argument into a number: without this
    /// the loss is invisible in use, because the clip that went missing left nothing behind. Debug
    /// level on purpose, so it is a dev-build measurement and how often a user copies twice in a
    /// quarter of a second is not written to the unified log, where it would outlive the process.
    ///
    /// It says "since the last read" rather than naming a tick, and the difference matters when
    /// reading the number: App Nap can stretch a timer well past its interval, so a gap that produced
    /// a jump is at least one tick and occasionally much more.
    private func logMissedWrites(pasteboardChangeCount: Int) {
        guard hasReadChangeCount else { return }

        let missed = ClipboardPolling.missedWriteCount(
            pasteboardChangeCount: pasteboardChangeCount,
            lastSeenChangeCount: changeCount
        )
        guard missed > 0 else { return }

        Logging.debug("""
            ⏱️ changeCount \(changeCount) → \(pasteboardChangeCount) since the last read \
            (tick \(ClipboardPolling.interval)s): \(missed) clip(s) written before the current one \
            cannot be recovered
            """)
    }

    private func logSkippedCapture(_ decision: ClipboardCapturePolicy.Decision) {
        switch decision {
        case .capture:
            break
        case .skipConcealed:
            Logging.debug("🔒 Skipped a clip the source app marked confidential")
        case .skipExcludedApp(let bundleIdentifier):
            Logging.debug("🚫 Skipped a clip from excluded app \(bundleIdentifier)")
        }
    }

    private func cancelPendingCapture() {
        pendingChangeCount = nil
        pendingSourceBundleIdentifier = nil
        pendingIsLaunchRead = false
        pendingCaptureAttempts = 0
    }

    private func schedulePendingCaptureRetry() {
        guard !pendingCaptureRetryScheduled else { return }
        guard let pending = pendingChangeCount, pending == changeCount else { return }
        guard pendingCaptureAttempts < maxPendingCaptureAttempts else {
            Logging.debug("ℹ️ Gave up deferred clipboard capture for changeCount \(changeCount)")
            pendingChangeCount = nil
            return
        }

        pendingCaptureRetryScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + pendingCaptureRetryDelay) { [weak self] in
            guard let self = self else { return }
            self.pendingCaptureRetryScheduled = false
            self.attemptPendingCapture(expectedChangeCount: pending)
        }
    }

    private func attemptPendingCapture(expectedChangeCount: Int) {
        // A pause drops the clip that was mid-flight rather than holding it until capture is back
        // on: it was still on the pasteboard when the user said stop recording.
        guard !isCapturePaused else {
            cancelPendingCapture()
            return
        }

        guard !isPausing else {
            schedulePendingCaptureRetry()
            return
        }

        // Clipboard changed again; pending capture is obsolete.
        guard pasteboard.changeCount == expectedChangeCount, expectedChangeCount == changeCount else {
            cancelPendingCapture()
            return
        }

        // The excluded-app check is deliberately not repeated here: it was made when the change was
        // detected, and by now the user may well have switched apps, so re-reading the frontmost app
        // would answer a different question. The source recorded on the item comes from that same
        // first read, carried in `pendingSourceBundleIdentifier`, for the same reason. The concealed
        // type is worth another look, because an app that writes its clip in stages (which is why
        // this retry path exists) can declare that type after the change count has already moved.
        if userPreferences.skipConcealedClips,
           SensitiveContentDetector.hasSensitivePasteboardType(pasteboard) {
            Logging.debug("🔒 Skipped a clip the source app marked confidential")
            cancelPendingCapture()
            return
        }

        pendingCaptureAttempts += 1

        if let content = getClipboardContent(sourceBundleIdentifier: pendingSourceBundleIdentifier) {
            record(content, isLaunchRead: pendingIsLaunchRead)
            cancelPendingCapture()
            return
        }

        schedulePendingCaptureRetry()
    }

    /// A no-op until monitoring has started, so a popover opened while the history is still loading
    /// cannot make the launch read compare against an empty list.
    func refreshClipboardNow() {
        guard timer != nil else { return }
        checkClipboard()
    }

    // MARK: - Pausing Capture

    func toggleCapturePaused() {
        setCapturePaused(!isCapturePaused)
    }

    /// Switches capture off or back on, and remembers it.
    ///
    /// The single writer of `UserPreferencesManager.capturePaused`, because resuming has to
    /// resynchronise `changeCount` before polling starts again and a second writer would skip it.
    /// Main thread only: it owns the timer and publishes the state the menu bar icon draws from.
    func setCapturePaused(_ paused: Bool) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard paused != isCapturePaused else { return }

        isCapturePaused = paused
        userPreferences.capturePaused = paused

        if paused {
            stopMonitoring()
            // Anything the deferred-capture path was still holding on to belongs to the moment
            // before the pause, and it is not worth recording a clip the user asked to stop
            // recording just because an app wrote it in stages.
            cancelPendingCapture()
            Logging.info("⏸️ Clipboard capture paused")
        } else {
            // Before the timer, never after: the first tick would otherwise see a change count
            // that moved while capture was off and record the clip the pause existed to keep out.
            adoptChangeCount(ClipboardCapturePause.changeCountOnResume(
                pasteboardChangeCount: pasteboard.changeCount
            ))
            cancelPendingCapture()
            startMonitoring()
            Logging.info("▶️ Clipboard capture resumed")
        }
    }

    private struct PasteboardImagePayload {
        let image: NSImage
        let byteCount: Int
        let sourceType: String
    }

    private let supportedImageTypes: [NSPasteboard.PasteboardType] = [
        .png,
        .tiff,
        .pdf,
        NSPasteboard.PasteboardType("public.jpeg"),
        NSPasteboard.PasteboardType("public.heic"),
        NSPasteboard.PasteboardType("public.heif"),
        NSPasteboard.PasteboardType("com.compuserve.gif")
    ]

    private func decodeImagePayload(from item: NSPasteboardItem) -> PasteboardImagePayload? {
        for type in supportedImageTypes {
            if let data = item.data(forType: type), let image = NSImage(data: data) {
                return PasteboardImagePayload(image: image, byteCount: data.count, sourceType: "item:\(type.rawValue)")
            }
        }
        return nil
    }

    private func estimatedPixelCount(for image: NSImage) -> Int {
        if let rep = image.representations.compactMap({ $0 as? NSBitmapImageRep }).first {
            return rep.pixelsWide * rep.pixelsHigh
        }

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        let widthPixels = Int(image.size.width * scale)
        let heightPixels = Int(image.size.height * scale)
        return max(0, widthPixels * heightPixels)
    }

    private func shouldSkipImageForSize(image: NSImage, payload: PasteboardImagePayload?) -> Bool {
        let maxImageBytes = 10 * 1024 * 1024
        let maxFallbackPixels = 40_000_000
        let imageBytes = payload?.byteCount ?? (image.tiffRepresentation?.count ?? 0)
        let sourceType = payload?.sourceType ?? "unknown"
        let isDirectEncodedPayload = sourceType.hasPrefix("public.") || sourceType.hasPrefix("item:") || sourceType == "com.compuserve.gif"

        if isDirectEncodedPayload {
            if imageBytes > maxImageBytes {
                Logging.debug("⚠️ Skipped large encoded image (\(imageBytes / 1024 / 1024)MB, source: \(sourceType)) - exceeds 10MB limit")
                return true
            }
            return false
        }

        let pixelCount = estimatedPixelCount(for: image)
        if pixelCount > maxFallbackPixels {
            Logging.debug("⚠️ Skipped very large fallback image (\(pixelCount) pixels, source: \(sourceType))")
            return true
        }

        return false
    }

    private func readImageFromPasteboard(_ pasteboard: NSPasteboard) -> PasteboardImagePayload? {
        for type in supportedImageTypes {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                return PasteboardImagePayload(image: image, byteCount: data.count, sourceType: type.rawValue)
            }
        }

        if let items = pasteboard.pasteboardItems {
            for item in items {
                if let payload = decodeImagePayload(from: item) {
                    return payload
                }
            }
        }

        if let image = NSImage(pasteboard: pasteboard) {
            let fallbackSize = image.tiffRepresentation?.count ?? 0
            return PasteboardImagePayload(image: image, byteCount: fallbackSize, sourceType: "NSImage(pasteboard:)")
        }

        if let image = pasteboard.readObjects(forClasses: [NSImage.self], options: nil)?.first as? NSImage {
            let fallbackSize = image.tiffRepresentation?.count ?? 0
            return PasteboardImagePayload(image: image, byteCount: fallbackSize, sourceType: "NSImage-object")
        }

        return nil
    }
    
    /// `sourceBundleIdentifier` comes from the caller rather than from another `NSWorkspace` read:
    /// see `captureRead(isLaunchRead:)`. Every item built here carries it, images and files included.
    private func getClipboardContent(sourceBundleIdentifier: String?) -> ClipboardItem? {
        // Check pasteboard types for sensitive indicators first (instant check)
        let hasSensitivePasteboardType = SensitiveContentDetector.hasSensitivePasteboardType(pasteboard)

        let textContent = pasteboard.string(forType: .string)
        let hasText = (textContent?.isEmpty == false)
        // Read once, and only when there is text to hang them on: `data(forType:)` copies the bytes,
        // and an item that is not text never carries formatting (see `ClipboardItem.init`).
        let rtfData = hasText ? ClipboardRichText.storableRTF(pasteboard.data(forType: .rtf)) : nil
        let htmlData = hasText ? ClipboardRichText.storableHTML(pasteboard.data(forType: .html)) : nil
        let imagePayload = readImageFromPasteboard(pasteboard)
        let imageContent = imagePayload?.image
        let hasImage = imageContent != nil

        // Prefer image item when both text and image are present, preserving text as secondary payload
        if hasImage, let image = imageContent {
            if shouldSkipImageForSize(image: image, payload: imagePayload) {
                // Fallback to text representation if available
                if hasText, let string = textContent {
                    let maxTextBytes = 1 * 1024 * 1024
                    if string.utf8.count <= maxTextBytes {
                        let sensitivity = ClipboardSensitivityPolicy.flags(
                            for: string,
                            hasSensitivePasteboardType: hasSensitivePasteboardType,
                            autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
                            autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
                        )

                        return ClipboardItem(
                            id: UUID(),
                            content: string,
                            type: .text,
                            timestamp: Date(),
                            isSensitive: sensitivity.isSensitive,
                            isAutoSensitive: sensitivity.isAutoSensitive,
                            isPasswordLike: sensitivity.isPasswordLike,
                            sourceBundleIdentifier: sourceBundleIdentifier,
                            rtfData: rtfData,
                            htmlData: htmlData
                        )
                    }
                }
                return nil
            }

            let attachedText = hasText ? textContent : nil
            let sensitivity = ClipboardSensitivityPolicy.flags(
                for: attachedText,
                hasSensitivePasteboardType: hasSensitivePasteboardType,
                autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
                autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
            )

            return ClipboardItem(
                id: UUID(),
                content: image,
                type: .image,
                timestamp: Date(),
                isSensitive: sensitivity.isSensitive,
                isAutoSensitive: sensitivity.isAutoSensitive,
                isPasswordLike: sensitivity.isPasswordLike,
                sourceBundleIdentifier: sourceBundleIdentifier,
                associatedText: attachedText
            )
        }

        // Check for text content first
        if let string = textContent, !string.isEmpty {
            // Skip extremely large text to prevent memory issues (max 1MB)
            let maxTextBytes = 1 * 1024 * 1024
            if string.utf8.count > maxTextBytes {
                Logging.debug("⚠️ Skipped large text (\(string.utf8.count / 1024)KB) - exceeds 1MB limit")
                return nil
            }

            let sensitivity = ClipboardSensitivityPolicy.flags(
                for: string,
                hasSensitivePasteboardType: hasSensitivePasteboardType,
                autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
                autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
            )

            return ClipboardItem(
                id: UUID(),
                content: string,
                type: .text,
                timestamp: Date(),
                isSensitive: sensitivity.isSensitive,
                isAutoSensitive: sensitivity.isAutoSensitive,
                isPasswordLike: sensitivity.isPasswordLike,
                sourceBundleIdentifier: sourceBundleIdentifier,
                rtfData: rtfData,
                htmlData: htmlData
            )
        }

        // Check for file URLs
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty {
            let fileNames = urls.map { $0.lastPathComponent }.joined(separator: ", ")

            // Files can also be sensitive based on pasteboard type
            let isAutoSensitive = hasSensitivePasteboardType
            let isSensitive = isAutoSensitive && userPreferences.autoDetectSensitiveData

            return ClipboardItem(
                id: UUID(),
                content: urls,
                type: .file,
                timestamp: Date(),
                displayText: fileNames,
                isSensitive: isSensitive,
                isAutoSensitive: isAutoSensitive,
                sourceBundleIdentifier: sourceBundleIdentifier
            )
        }

        return nil
    }
    
    private func addToHistory(_ item: ClipboardItem) {
        DispatchQueue.main.async {
            self.insertIntoHistory(item)
        }
    }

    /// Merges `item` into the history and persists it. Main thread only.
    ///
    /// Returns nil when the item was already at the top, so nothing was written.
    @discardableResult
    private func insertIntoHistory(_ item: ClipboardItem) -> ClipboardHistoryInsertionResult? {
        let result = ClipboardHistoryMerger.inserting(item, into: clipboardHistory)
        guard result.shouldPersistInsertedItem else { return nil }

        clipboardHistory = result.history

        // Write the replacement row before dropping the one it supersedes. The delete used to
        // run first, and committed synchronously, while the save was dispatched async: in
        // between, the item existed in memory only. A quit in that window lost it for good.
        // Re-copying something you already have is exactly what happens to a favorite
        // snippet, so favorites were the items most exposed to it.
        saveItemToPersistence(clipboardHistory[0], superseding: result.removedItemIDs)

        // Limit to max items
        trimHistoryToLimitPreservingFavorites()

        // Unload old images from memory to prevent memory bloat
        unloadOldImages()

        return result
    }

    /// Maximum number of images to keep loaded in memory. Also how many images a history that is
    /// not saving them keeps at all: an image that is not on disk leaves the history rather than
    /// being unloaded past this point, since nothing could load it back.
    static let maxLoadedImages = 15

    /// Unload images beyond the first N to free memory
    private func unloadOldImages() {
        var loadedImageCount = 0
        var dropped: Set<UUID> = []

        for i in 0..<clipboardHistory.count {
            if clipboardHistory[i].type == .image && clipboardHistory[i].isImageLoaded {
                loadedImageCount += 1

                // Unload images beyond the limit
                guard loadedImageCount > Self.maxLoadedImages else { continue }
                if !memoryOnlyImageIDs.contains(clipboardHistory[i].id) {
                    clipboardHistory[i].content = NSNull()
                    clipboardHistory[i].isImageLoaded = false
                } else if !clipboardHistory[i].isFavorite {
                    dropped.insert(clipboardHistory[i].id)
                }
            }
        }

        if !dropped.isEmpty {
            clipboardHistory.removeAll { dropped.contains($0.id) }
        }
        // Deletes, clears and trims leave ids behind too; this runs after every capture.
        memoryOnlyImageIDs.formIntersection(clipboardHistory.lazy.map(\.id))
    }
    
    @objc private func preferencesChanged() {
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            // Trim history if new limit is smaller than current count
            self.trimHistoryToLimitPreservingFavorites()
        }
    }

    private func trimHistoryToLimitPreservingFavorites() {
        let currentLimit = userPreferences.maxClipboardItems
        guard clipboardHistory.count > currentLimit else { return }

        var overflow = clipboardHistory.count - currentLimit
        var index = clipboardHistory.count - 1

        // Remove oldest non-favorites first
        while overflow > 0 && index >= 0 {
            if !clipboardHistory[index].isFavorite {
                clipboardHistory.remove(at: index)
                overflow -= 1
            }
            index -= 1
        }

        // If we still overflow, all remaining tail items are favorites.
        // Keep favorites rather than silently evicting them.
        if overflow > 0 {
            Logging.debug("⭐ Keeping \(overflow) favorites above max item limit (\(currentLimit))")
        }
    }

    @objc private func autoSensitiveSettingEnabled() {
        // When auto-detect setting is turned ON, apply isSensitive to all isAutoSensitive items
        // Skip items the user explicitly un-marked (isManuallyUnsensitive)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            var updatedIds: [UUID] = []
            for i in 0..<self.clipboardHistory.count {
                if self.clipboardHistory[i].isAutoSensitive && !self.clipboardHistory[i].isSensitive && !self.clipboardHistory[i].isManuallyUnsensitive {
                    self.clipboardHistory[i].isSensitive = true
                    updatedIds.append(self.clipboardHistory[i].id)
                }
            }

            // Update persistence
            if !updatedIds.isEmpty {
                self.persistenceQueue.async {
                    self.persistenceManager.applyAutoSensitiveFlag()
                }
                Logging.debug("🔐 Applied sensitive flag to \(updatedIds.count) auto-detected items")
            }
        }
    }

    @objc private func passwordLikeSettingEnabled() {
        // When password-like setting is turned ON, apply isSensitive to all isPasswordLike items
        // Skip items the user explicitly un-marked (isManuallyUnsensitive)
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }

            var updatedIds: [UUID] = []
            for i in 0..<self.clipboardHistory.count {
                if self.clipboardHistory[i].isPasswordLike && !self.clipboardHistory[i].isSensitive && !self.clipboardHistory[i].isManuallyUnsensitive {
                    self.clipboardHistory[i].isSensitive = true
                    updatedIds.append(self.clipboardHistory[i].id)
                }
            }

            // Update persistence
            if !updatedIds.isEmpty {
                self.persistenceQueue.async {
                    self.persistenceManager.applyPasswordLikeFlag()
                }
                Logging.debug("🔑 Applied sensitive flag to \(updatedIds.count) password-like items")
            }
        }
    }
    
    /// Puts `item` on the pasteboard, or returns false, and then a caller must not paste. An item with
    /// nothing left to write, such as an image whose bytes are gone, leaves the pasteboard as it was;
    /// a write the pasteboard refuses comes after `clearContents()`, so that one leaves it empty.
    ///
    /// `asPlainText` drops the formatting a text clip was copied with, which is the ⇧⏎ action in
    /// the popover. It is a property of this paste rather than of the item: the RTF stays stored,
    /// so the same clip can be pasted with its formatting next time.
    @discardableResult
    func copyToClipboard(_ item: ClipboardItem, asPlainText: Bool = false) -> Bool {
        // Resolved before `clearContents()`, which used to run first and leave the clipboard empty.
        guard let payload = pasteboardPayload(for: item, asPlainText: asPlainText) else {
            Logging.info("📋 Item \(item.id) has nothing to put on the pasteboard; left it as it was")
            return false
        }

        // Pause monitoring to prevent duplicate entries
        isPausing = true
        pasteboard.clearContents()

        var wrote = true
        switch payload {
        case .text(let flavours):
            for flavour in flavours {
                switch flavour {
                case .rtf(let data):
                    pasteboard.setData(data, forType: .rtf)
                case .html(let data):
                    pasteboard.setData(data, forType: .html)
                case .plainText(let string):
                    // The content itself; a refused RTF or HTML write only costs the formatting.
                    wrote = pasteboard.setString(string, forType: .string)
                }
            }
        case .image(let image, let associatedText):
            wrote = pasteboard.writeObjects([image])
            if wrote, let associatedText {
                pasteboard.setString(associatedText, forType: .string)
            }
        case .files(let urls):
            wrote = pasteboard.writeObjects(urls as [NSURL])
        }

        // Update change count to match current state
        adoptChangeCount(pasteboard.changeCount)

        guard wrote else {
            Logging.info("📋 The pasteboard refused item \(item.id)")
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.isPausing = false
            }
            return false
        }

        // Move item to top of history
        DispatchQueue.main.async {
            if let index = self.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                let movedItem = self.clipboardHistory.remove(at: index)
                self.clipboardHistory.insert(movedItem, at: 0)
            }
        }

        // Persist last-used time so this "most recently used at top" ordering
        // survives an app restart, not just the current session.
        let usedItemId = item.id
        self.persistenceQueue.async {
            self.persistenceManager.markItemUsed(itemId: usedItemId)
        }

        // Resume monitoring after a short delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            self.isPausing = false
        }
        return true
    }

    private enum PasteboardPayload {
        case text([ClipboardTextFlavour])
        case image(NSImage, associatedText: String?)
        case files([URL])
    }

    private func pasteboardPayload(for item: ClipboardItem, asPlainText: Bool) -> PasteboardPayload? {
        switch item.type {
        case .text:
            guard let text = item.content as? String else { return nil }
            // Every flavour the clip carries, richest first. Which one is used is the receiving
            // app's choice, not ours: see `ClipboardRichText.flavours`.
            return .text(ClipboardRichText.flavours(
                text: text,
                rtfData: item.rtfData,
                htmlData: item.htmlData,
                asPlainText: asPlainText
            ))
        case .image:
            let associatedText = item.associatedText?.isEmpty == false ? item.associatedText : nil
            if let image = item.content as? NSImage {
                return image.isValid ? .image(image, associatedText: associatedText) : nil
            }
            guard item.needsImageLoad, let image = persistenceManager.loadImageData(for: item.id),
                  image.isValid else { return nil }
            if let index = clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                clipboardHistory[index].content = image
                clipboardHistory[index].isImageLoaded = true
            }
            return .image(image, associatedText: associatedText)
        case .file:
            guard let urls = item.content as? [URL], !urls.isEmpty else { return nil }
            return .files(urls)
        }
    }
    
    func clearHistory() {
        DispatchQueue.main.async {
            // Keep favorites. Clear History clears the history, not the items the user pinned;
            // `clearAllData` spares the same rows, so memory and store stay in step.
            self.clipboardHistory.removeAll { !$0.isFavorite }
        }

        self.persistenceQueue.async {
            self.persistenceManager.clearAllData()
        }
    }

    /// Lets the store writes already queued finish, then clears the history on the way out, if the
    /// user asked for that.
    ///
    /// Synchronous, and deliberately not `clearHistory()`: that is queued, and the process is about
    /// to exit, so the delete would be abandoned halfway and the setting would quietly do nothing.
    /// The wait comes first, cleared or not: the exit would abandon those writes too, and a star
    /// made just before quitting has to reach the store before the clear, or it protects nothing,
    /// while a save still queued would land after it. `PersistenceManager.performOnContext` uses
    /// `performAndWait`, so the rows and the external image files are gone before this returns.
    /// Favorites are spared, by the same `clearAllData` every other clear goes through.
    ///
    /// Only covers an orderly quit: Quit, the hotkey-driven relaunch after an in-place upgrade,
    /// a logout, and the SIGTERM the Homebrew cask sends, which
    /// `AppDelegate.installTerminationSignalHandler` turns into one. A force quit or a power cut
    /// kills the process with the history still on disk, and the Settings copy says so.
    func clearHistoryOnQuitIfRequested() {
        dispatchPrecondition(condition: .onQueue(.main))
        // No block on this queue waits on main, so this cannot deadlock.
        persistenceQueue.sync {}
        guard userPreferences.clearHistoryOnQuit else { return }

        Logging.info("💾 Clearing saved history on quit, as requested in Settings")
        persistenceManager.clearAllData()
        clipboardHistory.removeAll { !$0.isFavorite }
    }

    /// What clearing the saved history would remove, read off the store rather than off memory.
    ///
    /// `clipboardHistory` holds at most `maxClipboardItems`, while the store can hold everything
    /// inside the retention window, so counting in memory would understate what is on disk in
    /// exactly the case where the number matters. Runs on a utility queue and answers on the main
    /// one, because it counts rows and stats the store directory.
    func summariseSavedHistory(completion: @escaping (PersistenceManager.SavedHistorySummary) -> Void) {
        DispatchQueue.global(qos: .utility).async {
            let summary = self.persistenceManager.savedHistorySummary()
            DispatchQueue.main.async { completion(summary) }
        }
    }

    func toggleFavorite(_ item: ClipboardItem) {
        DispatchQueue.main.async {
            if let index = self.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                self.clipboardHistory[index].isFavorite.toggle()

                // Update persistence
                let itemId = item.id
                let isFavorite = self.clipboardHistory[index].isFavorite
                self.persistenceQueue.async {
                    self.persistenceManager.setFavorite(isFavorite, itemId: itemId)
                }
            }
        }
    }

    func updateNote(_ item: ClipboardItem, note: String?) {
        DispatchQueue.main.async {
            if let index = self.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                self.clipboardHistory[index].note = note

                // Update persistence
                let itemId = item.id
                self.persistenceQueue.async {
                    self.persistenceManager.updateNote(itemId: itemId, note: note)
                }
            }
        }
    }

    /// Saves `text` as a new text item derived from `source`, leaving `source` untouched.
    ///
    /// Main thread only: it mutates `clipboardHistory` and returns what happened, because the
    /// caller has to be able to report it. The pasteboard is deliberately not written here, so
    /// saving an edit does not silently replace whatever the user has copied.
    @discardableResult
    func saveEditedText(_ text: String, basedOn source: ClipboardItem) -> ClipboardTextEditOutcome {
        dispatchPrecondition(condition: .onQueue(.main))

        switch ClipboardTextEdit.intent(newText: text, sourceText: source.fullText) {
        case .empty:
            return .empty
        case .unchanged:
            return .unchanged
        case .save:
            break
        }

        let sensitivity = ClipboardSensitivityPolicy.flags(
            for: text,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
            autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
        )
        let edited = ClipboardTextEdit.editedItem(from: source, text: text, sensitivity: sensitivity)

        // The merger dedupes by content, so an edit that happens to match something already in
        // history moves that row to the top instead of adding a second copy of it.
        guard let result = insertIntoHistory(edited) else {
            return .alreadyInHistory(id: clipboardHistory.first?.id ?? source.id)
        }

        return result.removedItemIDs.isEmpty ? .saved(id: edited.id) : .alreadyInHistory(id: edited.id)
    }

    /// Joins a selection into one new text item and puts it on the pasteboard.
    ///
    /// Main thread only: it mutates `clipboardHistory` and returns what happened, because the
    /// caller has to be able to report the counts. Unlike `saveEditedText` this *does* write the
    /// pasteboard, and the difference is the request rather than an inconsistency: saving an edit
    /// must not silently replace whatever the user has copied, while putting the join somewhere it
    /// can be pasted is the entire point of an action called Copy.
    @discardableResult
    func copyMerged(_ plan: ClipboardMergedCopy.Plan) -> ClipboardMergedCopyOutcome {
        dispatchPrecondition(condition: .onQueue(.main))

        let sensitivity = ClipboardSensitivityPolicy.flags(
            for: plan.text,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
            autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
        )
        let merged = ClipboardMergedCopy.mergedItem(from: plan, sensitivity: sensitivity)

        // The merger dedupes by content, so a join that happens to match something already in
        // history moves that row to the top instead of adding a second copy of it.
        guard let result = insertIntoHistory(merged) else {
            // The join is already the item at the top, so there is nothing to insert. It still has
            // to reach the pasteboard: the user asked for a copy, not for a row.
            let existing = clipboardHistory.first ?? merged
            copyToClipboard(existing)
            return .alreadyInHistory(id: existing.id)
        }

        copyToClipboard(merged)
        return result.removedItemIDs.isEmpty ? .merged(id: merged.id) : .alreadyInHistory(id: merged.id)
    }

    /// Splits a multi-line text item into one new item per line, leaving the source untouched.
    ///
    /// Main thread only, as `saveEditedText` and `copyMerged` are, and for the same reason: it
    /// mutates `clipboardHistory` and returns what happened so the caller can report the counts.
    ///
    /// The pasteboard is deliberately not written, unlike `copyMerged`. A split has no single
    /// result to copy, and the point of it is to paste the pieces one at a time from the popover
    /// afterwards; replacing what the user has copied to do that would be taking something away.
    @discardableResult
    func splitIntoItems(_ plan: ClipboardTextSplit.Plan) -> ClipboardTextSplitOutcome {
        dispatchPrecondition(condition: .onQueue(.main))

        let pieces = ClipboardTextSplit.items(from: plan) { piece in
            ClipboardSensitivityPolicy.flags(
                for: piece,
                hasSensitivePasteboardType: false,
                autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
                autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
            )
        }

        var addedCount = 0
        var movedCount = 0

        // Last line first. Every insert goes in at position 0, so inserting in reverse is what
        // leaves the list reading top to bottom in the source's own order, which is the order the
        // user will paste them in.
        for piece in pieces.reversed() {
            guard let result = insertIntoHistory(piece) else {
                // The piece is already the item at the top, so nothing was written.
                movedCount += 1
                continue
            }
            if result.removedItemIDs.isEmpty {
                addedCount += 1
            } else {
                movedCount += 1
            }
        }

        return ClipboardTextSplitOutcome(
            topItemId: clipboardHistory.first?.id,
            addedCount: addedCount,
            movedCount: movedCount
        )
    }

    /// Reads the text in an image item and saves it as a new text item, leaving the image untouched.
    ///
    /// Asked for on the main thread, as the other derive-a-new-item actions are, but unlike them it
    /// finishes later: the image may have to come off disk first, and the recognition itself is long
    /// enough that nothing can wait for it. `completion` is called on the main queue, and the work
    /// belongs here rather than in the popover so that closing the popover mid-recognition still
    /// leaves the new row in history.
    ///
    /// The pasteboard is deliberately not written, as in `splitIntoItems`: the user asked to read an
    /// image, not to replace what they have copied. The new row is selected instead, so ⏎ pastes it.
    func recognizeText(
        _ plan: ClipboardImageTextRecognition.Plan,
        completion: @escaping (ClipboardImageTextRecognitionOutcome) -> Void
    ) {
        dispatchPrecondition(condition: .onQueue(.main))

        guard let item = clipboardHistory.first(where: { $0.id == plan.itemId }) else {
            completion(.failed)
            return
        }

        // The same load the preview does: an image beyond the newest few is not in memory.
        loadImageIfNeeded(item) { [weak self] image in
            guard let self else { return }
            guard let image else {
                Logging.info("🔍 No image to read text from for item \(plan.itemId)")
                completion(.failed)
                return
            }

            self.textRecognizer.recognizeText(in: image) { result in
                switch result {
                case .failure(let error):
                    Logging.info("🔍 Text recognition failed: \(error.localizedDescription)")
                    completion(.failed)
                case .success(let lines):
                    let text = ClipboardImageTextRecognition.text(from: lines)
                    completion(self.saveRecognizedText(text, for: plan))
                }
            }
        }
    }

    private func saveRecognizedText(
        _ text: String,
        for plan: ClipboardImageTextRecognition.Plan
    ) -> ClipboardImageTextRecognitionOutcome {
        dispatchPrecondition(condition: .onQueue(.main))

        guard !text.isEmpty else { return .noTextFound }

        let sensitivity = ClipboardSensitivityPolicy.flags(
            for: text,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: userPreferences.autoDetectSensitiveData,
            autoHidePasswordLikeStrings: userPreferences.autoHidePasswordLikeStrings
        )
        let recognized = ClipboardImageTextRecognition.recognizedItem(
            from: plan,
            text: text,
            sensitivity: sensitivity
        )
        let lineCount = text.components(separatedBy: "\n").count

        // The merger dedupes by content, so text that was recognised before, or that the user has
        // since copied by hand, moves that row to the top instead of adding a second copy of it.
        guard let result = insertIntoHistory(recognized) else {
            return .alreadyInHistory(id: clipboardHistory.first?.id ?? plan.itemId)
        }

        return result.removedItemIDs.isEmpty
            ? .recognized(id: recognized.id, lineCount: lineCount)
            : .alreadyInHistory(id: recognized.id)
    }

    func toggleSensitive(_ item: ClipboardItem) {
        DispatchQueue.main.async {
            if let index = self.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                let wasAutoDetected = self.clipboardHistory[index].isAutoSensitive || self.clipboardHistory[index].isPasswordLike
                let willBeUnsensitive = self.clipboardHistory[index].isSensitive // currently sensitive → toggling OFF
                self.clipboardHistory[index].isSensitive.toggle()

                // Mark as manually unsensitive when user un-hides an auto-detected item
                // Clear the flag when user re-hides it
                if wasAutoDetected {
                    self.clipboardHistory[index].isManuallyUnsensitive = willBeUnsensitive
                }

                // Update persistence
                let itemId = item.id
                let manuallyUnsensitive = self.clipboardHistory[index].isManuallyUnsensitive
                self.persistenceQueue.async {
                    _ = self.persistenceManager.toggleSensitive(itemId: itemId, isManuallyUnsensitive: manuallyUnsensitive)
                }
            }
        }
    }

    func deleteItems(withIds ids: Set<UUID>) {
        DispatchQueue.main.async {
            self.clipboardHistory.removeAll { ids.contains($0.id) }
        }

        // Also delete from persistent storage
        self.persistenceQueue.async {
            self.persistenceManager.deleteItems(withIds: ids)
        }
    }

    /// Load image data for a lazy-loaded item (call when user selects the item)
    func loadImageIfNeeded(_ item: ClipboardItem, completion: @escaping (NSImage?) -> Void) {
        guard item.needsImageLoad else {
            // Already loaded
            completion(item.content as? NSImage)
            return
        }

        // Load from disk on background thread
        DispatchQueue.global(qos: .userInitiated).async {
            let image = self.persistenceManager.loadImageData(for: item.id)

            DispatchQueue.main.async {
                // Update the item in history with loaded image
                if let image = image,
                   let index = self.clipboardHistory.firstIndex(where: { $0.id == item.id }) {
                    self.clipboardHistory[index].content = image
                    self.clipboardHistory[index].isImageLoaded = true
                }
                completion(image)
            }
        }
    }
}
