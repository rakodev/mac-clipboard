import XCTest
@testable import MacClipboard

/// Reset restores how the app looks and is driven, never what it records, keeps or sends, or whether
/// it starts at login. Each of those defaults to the less private direction, and nothing on screen
/// says what Reset changed, so resetting one would quietly undo a decision the user made about their
/// own clipboard.
final class ResetToDefaultsTests: XCTestCase {
    private var preferences: UserPreferencesManager!
    private var suiteName: String!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suiteName = "MacClipboardTests-\(UUID().uuidString)"
        preferences = UserPreferencesManager(defaults: try XCTUnwrap(UserDefaults(suiteName: suiteName)))
    }

    override func tearDownWithError() throws {
        preferences = nil
        if let suiteName {
            UserDefaults.standard.removePersistentDomain(forName: suiteName)
        }
        suiteName = nil
        try super.tearDownWithError()
    }

    func testResetLeavesEveryPrivacyChoiceAsTheUserSetIt() {
        preferences.persistenceEnabled = false
        preferences.saveImages = false
        preferences.clearHistoryOnQuit = true
        preferences.autoDetectSensitiveData = true
        preferences.autoHidePasswordLikeStrings = true
        preferences.skipConcealedClips = true
        preferences.addExcludedApp("com.example.bank")
        preferences.capturePaused = true
        preferences.automaticUpdateChecksEnabled = false
        preferences.maxClipboardItems = 50
        preferences.persistenceDays = 1
        preferences.imagePersistenceDays = 1
        preferences.maxStorageSize = 200
        preferences.autoStartEnabled = false

        preferences.resetToDefaults()

        XCTAssertFalse(preferences.persistenceEnabled, "Reset started writing the history to disk again")
        XCTAssertFalse(preferences.saveImages, "Reset started writing images to disk again")
        XCTAssertTrue(preferences.clearHistoryOnQuit, "Reset stopped clearing the history on quit")
        XCTAssertTrue(preferences.autoDetectSensitiveData, "Reset stopped hiding recognisable secrets")
        XCTAssertTrue(preferences.autoHidePasswordLikeStrings, "Reset stopped hiding password-like strings")
        XCTAssertTrue(preferences.skipConcealedClips, "Reset started recording password-manager clips again")
        XCTAssertEqual(preferences.excludedBundleIdentifiers, ["com.example.bank"])
        XCTAssertTrue(preferences.capturePaused, "Reset resumed capture")
        XCTAssertFalse(preferences.automaticUpdateChecksEnabled, "Reset switched the unprompted network call back on")
        XCTAssertEqual(preferences.maxClipboardItems, 50, "Reset made the history longer")
        XCTAssertEqual(preferences.persistenceDays, 1, "Reset kept text for longer than the user chose")
        XCTAssertEqual(preferences.imagePersistenceDays, 1, "Reset kept images for longer than the user chose")
        XCTAssertEqual(preferences.maxStorageSize, 200, "Reset let the history take more disk")
        XCTAssertFalse(preferences.autoStartEnabled, "Reset made the app start recording at login")
    }

    func testResetStillRestoresTheLookAndTheControls() {
        preferences.hotKeyEnabled = false
        preferences.showImagePreviews = false
        preferences.shortcutsEnabled = false
        preferences.appearance = .dark

        preferences.resetToDefaults()

        XCTAssertTrue(preferences.hotKeyEnabled)
        XCTAssertEqual(preferences.globalHotkey, .defaultForCurrentBuild)
        XCTAssertTrue(preferences.showImagePreviews)
        XCTAssertTrue(preferences.shortcutsEnabled)
        XCTAssertEqual(preferences.appearance, .default)
    }
}
