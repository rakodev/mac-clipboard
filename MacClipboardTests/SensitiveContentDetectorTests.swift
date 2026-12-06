import XCTest
@testable import MacClipboard

final class SensitiveContentDetectorTests: XCTestCase {
    func testDetectsCommonSensitivePatterns() {
        XCTAssertTrue(SensitiveContentDetector.matchesSensitivePattern("OPENAI_API_KEY=sk-abcdefghijklmnopqrstuvwxyz123456"))
        XCTAssertTrue(SensitiveContentDetector.matchesSensitivePattern("aws_access_key_id = AKIAABCDEFGHIJKLMNOP"))
        XCTAssertTrue(SensitiveContentDetector.matchesSensitivePattern("token=ghp_abcdefghijklmnopqrstuvwxyz1234567890AB"))
        XCTAssertTrue(SensitiveContentDetector.matchesSensitivePattern("postgres://user:secret@example.com/db"))
    }

    // MARK: - Every pattern

    func testEveryPatternCompiles() {
        XCTAssertEqual(SensitiveContentDetector.compiledSensitivePatterns.count, SensitiveContentDetector.sensitivePatterns.count)
        XCTAssertEqual(SensitiveContentDetector.compiledNonPasswordPatterns.count, SensitiveContentDetector.nonPasswordPatterns.count)
    }

    func testEverySecretPatternCatchesItsExampleAndNotItsNearMiss() {
        check(SensitiveContentDetector.compiledSensitivePatterns, against: Self.secretExamples)
    }

    func testEveryNotAPasswordPatternCatchesItsExampleAndNotItsNearMiss() {
        check(SensitiveContentDetector.compiledNonPasswordPatterns, against: Self.notAPasswordExamples)
    }

    private func check(
        _ patterns: [(regex: NSRegularExpression, description: String)],
        against examples: [String: (match: String, miss: String)]
    ) {
        for (regex, description) in patterns {
            guard let example = examples[description] else {
                XCTFail("\(description) has no example to match and no near miss")
                continue
            }
            XCTAssertNotNil(regex.firstMatch(in: example.match, range: NSRange(example.match.startIndex..., in: example.match)), description)
            XCTAssertNil(regex.firstMatch(in: example.miss, range: NSRange(example.miss.startIndex..., in: example.miss)), description)
        }
    }

    private static func run(_ count: Int, of character: Character = "a") -> String {
        String(repeating: character, count: count)
    }

    /// Built at run time, so no token-shaped string sits in the source.
    private static let secretExamples: [String: (match: String, miss: String)] = [
        "API key": ("sk-" + run(24), "sk-" + run(8)),
        "AWS Access Key": ("AKIA" + run(16, of: "A"), "AKIA" + run(8, of: "A")),
        "JWT token": ("eyJ" + "hdr.eyJ" + "body.sig", "eyJ" + "hdr"),
        "Private key": ("-----BEGIN RSA " + "PRIVATE KEY-----", "-----BEGIN PUBLIC KEY-----"),
        "GitHub PAT": ("ghp_" + run(36), "ghp_" + run(20)),
        "GitHub OAuth token": ("gho_" + run(36), "gho_" + run(20)),
        "GitHub server token": ("ghs_" + run(36), "ghs_" + run(20)),
        "GitHub fine-grained PAT": ("github_pat_" + run(22), "github_pat_" + run(10)),
        "Generic secret": ("password = " + run(10), "password = short"),
        "Database connection string": ("postgres://" + "user:pass@host", "postgres://host/db"),
        "Slack token": ("xoxb-" + "123-abc", "xoxz-123-abc"),
        "Google API key": ("AIza" + run(35), "AIza" + run(20)),
        "Heroku API key": ("heroku " + "01234567-89AB-CDEF-0123-456789ABCDEF", "heroku is not a key"),
    ]

    private static let notAPasswordExamples: [String: (match: String, miss: String)] = [
        "URL": ("https://example.com", "see https://example.com"),
        "Email": ("someone@example.com", "someone@localhost"),
        "File path": ("~/Documents", "Documents/file"),
        "UUID": ("123e4567-e89b-12d3-a456-426614174000", "123e4567-e89b-12d3-a456"),
        "IPv4": ("192.168.1.1:8080", "192.168.1"),
        "IPv6": ("fe80::1", "fe80"),
        "MAC address": ("00:1A:2B:3C:4D:5E", "00:1A:2B:3C:4D"),
        "ISO date": ("2026-12-06T02:50:00", "06-12-2026"),
        "Version": ("v1.2.3-beta.1", "1.2"),
        "Domain": ("mail.example.com", "example"),
        "Phone number": ("+31 20 123 4567", "call me"),
    ]

    func testPasswordLikeDetectionAndFalsePositives() {
        XCTAssertTrue(SensitiveContentDetector.looksLikePassword("Aabbcc11!!"))
        XCTAssertFalse(SensitiveContentDetector.looksLikePassword("https://example.com/Aabbcc11!!"))
        XCTAssertFalse(SensitiveContentDetector.looksLikePassword("person@example.com"))
        XCTAssertFalse(SensitiveContentDetector.looksLikePassword("550e8400-e29b-41d4-a716-446655440000"))
        XCTAssertFalse(SensitiveContentDetector.looksLikePassword("CorrectHorseBatteryStaple"))
        XCTAssertFalse(SensitiveContentDetector.looksLikePassword("Aabb cc11!!"))
    }

    func testLargeTextSkipsPatternMatching() {
        let largeText = String(repeating: "a", count: 100 * 1024 + 1) + " sk-abcdefghijklmnopqrstuvwxyz123456"

        XCTAssertFalse(SensitiveContentDetector.matchesSensitivePattern(largeText))
    }

    func testPreferencePolicyControlsAutoSensitiveVisibility() {
        let secretText = "OPENAI_API_KEY=sk-abcdefghijklmnopqrstuvwxyz123456"

        let disabled = ClipboardSensitivityPolicy.flags(
            for: secretText,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: false,
            autoHidePasswordLikeStrings: false
        )
        XCTAssertTrue(disabled.isAutoSensitive)
        XCTAssertFalse(disabled.isSensitive)

        let enabled = ClipboardSensitivityPolicy.flags(
            for: secretText,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: true,
            autoHidePasswordLikeStrings: false
        )
        XCTAssertTrue(enabled.isAutoSensitive)
        XCTAssertTrue(enabled.isSensitive)
    }

    func testPreferencePolicyControlsPasswordLikeVisibility() {
        let passwordLike = "Aabbcc11!!"

        let disabled = ClipboardSensitivityPolicy.flags(
            for: passwordLike,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: false,
            autoHidePasswordLikeStrings: false
        )
        XCTAssertTrue(disabled.isPasswordLike)
        XCTAssertFalse(disabled.isSensitive)

        let enabled = ClipboardSensitivityPolicy.flags(
            for: passwordLike,
            hasSensitivePasteboardType: false,
            autoDetectSensitiveData: false,
            autoHidePasswordLikeStrings: true
        )
        XCTAssertTrue(enabled.isPasswordLike)
        XCTAssertTrue(enabled.isSensitive)
    }

    func testSensitivePasteboardTypeHonorsAutoDetectPreference() {
        let flags = ClipboardSensitivityPolicy.flags(
            for: nil,
            hasSensitivePasteboardType: true,
            autoDetectSensitiveData: true,
            autoHidePasswordLikeStrings: false
        )

        XCTAssertTrue(flags.isAutoSensitive)
        XCTAssertTrue(flags.isSensitive)
        XCTAssertFalse(flags.isPasswordLike)
    }

    /// A concealed clip that is captured anyway (the guard off) is still only masked when the
    /// display preference asks for it. This is the default install: nothing is skipped and nothing
    /// is hidden, which is why the capture guard exists as a separate choice.
    func testConcealedClipIsNotMaskedWhenAutoDetectIsOff() {
        let flags = ClipboardSensitivityPolicy.flags(
            for: "hunter2",
            hasSensitivePasteboardType: true,
            autoDetectSensitiveData: false,
            autoHidePasswordLikeStrings: false
        )

        XCTAssertTrue(flags.isAutoSensitive)
        XCTAssertFalse(flags.isSensitive)
    }

    // MARK: - Capture guard

    func testConcealedClipIsSkippedOnlyWhenPreferenceIsEnabled() {
        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: true,
                skipConcealedClips: true,
                sourceBundleIdentifier: "com.example.passwords",
                excludedBundleIdentifiers: []
            ),
            .skipConcealed
        )

        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: true,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example.passwords",
                excludedBundleIdentifiers: []
            ),
            .capture
        )
    }

    func testOrdinaryClipIsCapturedWithTheGuardEnabled() {
        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: true,
                sourceBundleIdentifier: "com.example.editor",
                excludedBundleIdentifiers: []
            ),
            .capture
        )
    }

    func testExcludedAppIsSkippedAndOtherAppsAreNot() {
        let excluded: Set<String> = ["com.example.bank", "com.example.terminal"]

        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example.bank",
                excludedBundleIdentifiers: excluded
            ),
            .skipExcludedApp(bundleIdentifier: "com.example.bank")
        )

        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example.editor",
                excludedBundleIdentifiers: excluded
            ),
            .capture
        )
    }

    /// Exclusion matches on the exact identifier. A prefix or a suffix of an excluded app's
    /// identifier is a different app, including the app's own helper processes.
    func testExclusionMatchesTheWholeBundleIdentifier() {
        let excluded: Set<String> = ["com.example.bank"]

        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example.bank.helper",
                excludedBundleIdentifiers: excluded
            ),
            .capture
        )

        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example",
                excludedBundleIdentifiers: excluded
            ),
            .capture
        )
    }

    /// An app with no bundle identifier cannot be told apart from any other, so it is captured
    /// rather than matched against the list by accident.
    func testUnknownSourceAppIsCaptured() {
        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: false,
                skipConcealedClips: false,
                sourceBundleIdentifier: nil,
                excludedBundleIdentifiers: ["com.example.bank"]
            ),
            .capture
        )
    }

    /// The concealed marker comes from the app that owns the secret, so it decides before the
    /// frontmost-app guess does. Both paths skip, and the reported reason is the reliable one.
    func testConcealedMarkerIsReportedAheadOfAppExclusion() {
        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: true,
                skipConcealedClips: true,
                sourceBundleIdentifier: "com.example.bank",
                excludedBundleIdentifiers: ["com.example.bank"]
            ),
            .skipConcealed
        )
    }

    // MARK: - Pausing capture

    /// The trap the pause exists to avoid. `changeCount` still holds the last clip capture saw, so
    /// resuming without adopting the pasteboard's current count would make the very next tick
    /// record the clip the user paused in order not to record.
    func testResumingSkipsWhateverWasCopiedWhilePaused() {
        let lastCaptured = 5
        // Two copies made while capture was off.
        let whilePaused = 7

        let resumed = ClipboardCapturePause.changeCountOnResume(pasteboardChangeCount: whilePaused)

        XCTAssertFalse(
            ClipboardCapturePause.hasUnseenClip(pasteboardChangeCount: whilePaused, lastSeenChangeCount: resumed)
        )
        XCTAssertTrue(
            ClipboardCapturePause.hasUnseenClip(pasteboardChangeCount: whilePaused, lastSeenChangeCount: lastCaptured),
            "Without the resync on resume, the clip copied while paused reads as new"
        )
    }

    /// Resuming suppresses exactly one thing: what is already on the pasteboard. The next copy is
    /// captured as normal, or the pause would never really end.
    func testTheFirstCopyAfterResumingIsCaptured() {
        let resumed = ClipboardCapturePause.changeCountOnResume(pasteboardChangeCount: 7)

        XCTAssertTrue(
            ClipboardCapturePause.hasUnseenClip(pasteboardChangeCount: 8, lastSeenChangeCount: resumed)
        )
    }

    /// Pausing and resuming with nothing copied in between leaves capture exactly where it was.
    func testResumingWithNothingCopiedInBetweenLosesNothing() {
        let lastCaptured = 5

        let resumed = ClipboardCapturePause.changeCountOnResume(pasteboardChangeCount: lastCaptured)

        XCTAssertEqual(resumed, lastCaptured)
        XCTAssertFalse(
            ClipboardCapturePause.hasUnseenClip(pasteboardChangeCount: lastCaptured, lastSeenChangeCount: resumed)
        )
    }

    // MARK: - Polling

    /// The ordinary case, and the one the log must stay quiet for: one copy, one tick, nothing lost.
    func testOneWriteBetweenTicksMissesNothing() {
        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(pasteboardChangeCount: 6, lastSeenChangeCount: 5),
            0
        )
    }

    /// The loss this exists to make visible. Two copies inside one tick leave the count two higher
    /// while the pasteboard holds only the later clip, so the earlier one is gone with nothing else
    /// anywhere to say it happened.
    func testASecondCopyInsideOneTickIsCounted() {
        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(pasteboardChangeCount: 7, lastSeenChangeCount: 5),
            1
        )
        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(pasteboardChangeCount: 12, lastSeenChangeCount: 5),
            6
        )
    }

    /// A count that stood still is no change at all, and one that went backwards is a pasteboard
    /// server restart. Neither is a clip the user lost, and reporting either as one would put noise
    /// into the only number there is about how often this really happens.
    func testAStalledOrRewoundCountIsNotALoss() {
        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(pasteboardChangeCount: 5, lastSeenChangeCount: 5),
            0
        )
        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(pasteboardChangeCount: 2, lastSeenChangeCount: 90),
            0
        )
    }

    /// Copies made while capture was paused were dropped on purpose, so resuming must not then report
    /// them as clips the polling lost.
    func testCopiesMadeWhilePausedAreNotReportedAsLost() {
        let whilePaused = 9
        let resumed = ClipboardCapturePause.changeCountOnResume(pasteboardChangeCount: whilePaused)

        XCTAssertEqual(
            ClipboardPolling.missedWriteCount(
                pasteboardChangeCount: whilePaused,
                lastSeenChangeCount: resumed
            ),
            0
        )
    }

    /// The interval is the width of both windows a user can be bitten by: a second copy lost, and a
    /// clip labelled with the app they switched to. Not a number to raise quietly.
    func testThePollingIntervalStaysUnderAQuarterOfASecondPerWindow() {
        XCTAssertGreaterThan(ClipboardPolling.interval, 0)
        XCTAssertLessThanOrEqual(ClipboardPolling.interval, 0.25)
    }

    /// The Settings copy interpolates the interval so it cannot drift from the constant, which makes
    /// how it formats a user-visible detail: a `Text` interpolation of a `Double` reads "0.250000".
    func testTheIntervalReadsAsCopyRatherThanAFloatingPointLiteral() {
        XCTAssertEqual(ClipboardPolling.intervalDescription, "0.25")
    }

    /// Both guards off is the default install, and it must not change what is captured.
    func testNothingIsSkippedByDefault() {
        XCTAssertEqual(
            ClipboardCapturePolicy.decision(
                hasSensitivePasteboardType: true,
                skipConcealedClips: false,
                sourceBundleIdentifier: "com.example.passwords",
                excludedBundleIdentifiers: []
            ),
            .capture
        )
    }
}