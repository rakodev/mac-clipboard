import AppKit
import XCTest
@testable import MacClipboard

final class SoftwareUpdaterTests: XCTestCase {

    /// The test host is the Debug app, so this also proves the partial Info.plist reaches Debug builds.
    func testBundleCarriesTheSparkleConfiguration() throws {
        let info = try XCTUnwrap(Bundle.main.infoDictionary)

        XCTAssertEqual(info["SUFeedURL"] as? String, "https://github.com/rakodev/mac-clipboard/releases/latest/download/appcast.xml")
        let publicKey = try XCTUnwrap(info["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: publicKey)?.count, 32, "SUPublicEDKey should be a base64 Ed25519 public key")
        XCTAssertEqual(info["SUEnableAutomaticChecks"] as? Bool, true)
        XCTAssertEqual(info["SUAutomaticallyUpdate"] as? Bool, true)
        XCTAssertEqual(info["SUAllowsAutomaticUpdates"] as? Bool, true)
        XCTAssertNil(info["SUEnableSystemProfiling"], "the update check must not send a system profile")
    }

    /// Linked but not embedded, a release would crash at launch.
    func testTheAppEmbedsSparkle() throws {
        let frameworks = try XCTUnwrap(Bundle.main.privateFrameworksURL)
        XCTAssertTrue(FileManager.default.fileExists(atPath: frameworks.appendingPathComponent("Sparkle.framework").path))
    }

    @MainActor
    func testUpdaterNeverStartsUnderTheTestHost() {
        SoftwareUpdater.shared.start(canRelaunch: { true }, onWillInstall: {})

        XCTAssertFalse(SoftwareUpdater.shared.isRunning)
    }

    @MainActor
    func testAnUpdateInstallsAtOnceWhenNothingIsInUse() {
        let updater = SoftwareUpdater()
        updater.start(canRelaunch: { true }, onWillInstall: {})
        var installs = 0

        updater.installWhenIdle { installs += 1 }

        XCTAssertEqual(installs, 1)
    }

    /// The relaunch would close the popover under the user and lose an unsaved edit, which lives only in memory.
    @MainActor
    func testAnUpdateWaitsUntilThePopoverClosesWithNoEditUnsaved() {
        let updater = SoftwareUpdater()
        updater.waitAfterPopoverCloses = 0.05
        var inUse = true
        updater.start(canRelaunch: { !inUse }, onWillInstall: {})
        var installs = 0

        updater.installWhenIdle { installs += 1 }
        XCTAssertEqual(installs, 0)

        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(installs, 0, "closing the popover over an unsaved edit keeps the update waiting")

        inUse = false
        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: nil)
        XCTAssertEqual(installs, 0, "not on the close itself: picking an item closes the popover before its paste")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(installs, 1)

        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(installs, 1, "it installs once")
    }

    /// An update can become ready between the close that picking an item causes and that item's paste.
    @MainActor
    func testAnUpdateReadyJustAfterAPopoverClosesWaitsOutThePaste() {
        let updater = SoftwareUpdater()
        updater.waitAfterPopoverCloses = 0.2
        updater.start(canRelaunch: { true }, onWillInstall: {})
        var installs = 0

        NotificationCenter.default.post(name: NSPopover.didCloseNotification, object: nil)
        updater.installWhenIdle { installs += 1 }
        XCTAssertEqual(installs, 0)

        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertEqual(installs, 1)
    }
}
