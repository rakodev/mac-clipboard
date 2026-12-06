import Foundation
import AppKit
import CryptoKit

/// Whether a pasteboard change is recorded at all.
///
/// Deliberately separate from `ClipboardSensitivityPolicy`, which decides how an item that *is*
/// recorded gets displayed. A skip here means the clip never reaches memory or disk, so there is
/// nothing to reveal with Cmd+V and nothing to delete later; that is the whole point of it. Masking
/// and skipping are independent: a user can mask confidential clips, drop them, both, or neither.
struct ClipboardCapturePolicy {
    enum Decision: Equatable {
        case capture
        /// The source app marked the clip confidential (`org.nspasteboard.ConcealedType` or
        /// `org.nspasteboard.TransientType`) and the user asked for those to be dropped.
        case skipConcealed
        case skipExcludedApp(bundleIdentifier: String)
    }

    static func decision(
        hasSensitivePasteboardType: Bool,
        skipConcealedClips: Bool,
        sourceBundleIdentifier: String?,
        excludedBundleIdentifiers: Set<String>
    ) -> Decision {
        // The source app's own marker is checked first: it is a statement of intent by the app that
        // owns the secret, not a guess about which app the clip came from.
        if skipConcealedClips && hasSensitivePasteboardType {
            return .skipConcealed
        }

        if let sourceBundleIdentifier, excludedBundleIdentifiers.contains(sourceBundleIdentifier) {
            return .skipExcludedApp(bundleIdentifier: sourceBundleIdentifier)
        }

        return .capture
    }
}

/// Capture switched off by the user, until they switch it back on.
///
/// A third thing that stops a clip being recorded, and unlike `ClipboardCapturePolicy` it is not a
/// judgement about the clip: nothing is read from the pasteboard at all while capture is paused,
/// so there is nothing to decide about. The one rule with teeth is on the way back.
enum ClipboardCapturePause {
    /// The change count capture adopts the moment it resumes.
    ///
    /// Skipping this is the whole trap: `changeCount` still holds whatever was last captured, so
    /// the first tick after resuming would see a different count, read the pasteboard, and record
    /// the very clip the user paused in order not to record. Adopting the current count means
    /// resuming starts from what is on the pasteboard now, and only the *next* copy is captured.
    static func changeCountOnResume(pasteboardChangeCount: Int) -> Int {
        pasteboardChangeCount
    }

    /// Whether the pasteboard holds a change capture has not seen yet.
    static func hasUnseenClip(pasteboardChangeCount: Int, lastSeenChangeCount: Int) -> Bool {
        pasteboardChangeCount != lastSeenChangeCount
    }
}

/// How often the pasteboard is asked whether anything changed.
///
/// One named place rather than a literal inside `startMonitoring`, and deliberately not a preference:
/// a slider would ask the user to trade responsiveness against battery on numbers they cannot see,
/// and a menu bar app pays for every pixel of UI.
///
/// The interval is the width of two windows the user can be bitten by, and both shrink with it:
///
/// - **A second copy inside one tick is lost.** `changeCount` moves once per write, so two copies
///   between two reads leave it higher by two while the pasteboard holds only the later clip. There
///   is no API that reads back a superseded clip, so the earlier one is gone.
/// - **The recorded source app can be the wrong one.** `captureRead` names whichever app was in
///   front when the tick noticed the change, so copying and then switching apps faster than a tick
///   labels the clip with the app the user switched to.
///
/// Neither window ever closes: `NSPasteboard` has no change notification, so polling is the only
/// mechanism there is. What makes a short tick affordable is that a tick that finds nothing costs one
/// `changeCount` read, while reading the pasteboard's *contents* (which a Universal Clipboard item
/// can make slow) still happens only once the count has moved.
enum ClipboardPolling {
    /// Seconds between reads of `NSPasteboard.changeCount`.
    ///
    /// 0.25 s, from the measurement in `docs/DEVELOPMENT.md` rather than by feel: it narrows both
    /// windows above to under a third of the 0.8 s this replaced, and cost 0.02 more of a percentage
    /// point of one core when the app sits idle (0.030% to 0.050%, measured over 300 s). It is also the
    /// cadence `pendingCaptureRetryDelay` already polls a staged write at, so the app has one answer to
    /// "soon" instead of two.
    static let interval: TimeInterval = 0.25

    /// The interval as it appears in user-facing copy, so a sentence in Settings cannot drift from the
    /// constant it describes.
    ///
    /// Formatted rather than interpolated directly: a `Text` interpolation builds a
    /// `LocalizedStringKey`, which sends a `Double` through `%lf` and would put "every 0.250000
    /// seconds" in front of the user.
    static var intervalDescription: String {
        String(format: "%g", interval)
    }

    /// Clips this read can prove it will never see, given the change count then and now.
    ///
    /// The count moves once per write and the pasteboard keeps only the last one, so everything
    /// between the two reads except that last write is unrecoverable. Zero for the ordinary single
    /// write, and zero for a count that stood still or went backwards, which is a pasteboard server
    /// restart rather than a loss.
    ///
    /// An upper bound on clips lost rather than a count of them. `clearContents()` is what increments
    /// the count, so the ordinary staged write (clear, then declare types and fill them in later, the
    /// case `attemptPendingCapture` exists for) still moves it exactly once, but an app that clears the
    /// pasteboard twice for a single copy moves it twice and reads here as a clip lost. That is why
    /// this drives a log and not a warning to the user.
    static func missedWriteCount(pasteboardChangeCount: Int, lastSeenChangeCount: Int) -> Int {
        max(0, pasteboardChangeCount - lastSeenChangeCount - 1)
    }
}
