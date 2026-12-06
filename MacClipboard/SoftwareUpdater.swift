import AppKit
import Sparkle

/// Keeps a release build current through Sparkle with no UI at all: a daily check, a background download,
/// then install and relaunch as soon as quitting costs the user nothing. Updates are mandatory by the
/// owner's decision, so there is no setting, and every launch forces the automatic options back on in case
/// `defaults write` turned them off.
@MainActor
final class SoftwareUpdater: NSObject {
    static let shared = SoftwareUpdater()

    /// Picking an item closes the popover, and its ⌘V is sent up to a couple of seconds later, so an update
    /// never installs this soon after a close. A variable for the tests.
    var waitAfterPopoverCloses: TimeInterval = 10

    private var updater: SPUUpdater?
    private var canRelaunch: () -> Bool = { true }
    private var onWillInstall: (() -> Void)?
    private var waitingInstall: (() -> Void)?
    private var lastPopoverClose = Date.distantPast

    var isRunning: Bool { updater != nil }

    /// A downloaded update installs once `canRelaunch` is true and no popover has closed for
    /// `waitAfterPopoverCloses`; a quit installs it regardless. `onWillInstall` runs on the main thread once
    /// Sparkle is about to quit the app to install an update. Dev builds and the test host get the waiting
    /// but never start Sparkle.
    func start(canRelaunch: @escaping () -> Bool, onWillInstall: @escaping () -> Void) {
        self.canRelaunch = canRelaunch
        self.onWillInstall = onWillInstall
        NotificationCenter.default.addObserver(self, selector: #selector(popoverDidClose), name: NSPopover.didCloseNotification, object: nil)
        guard !BuildInfo.isDevBuild, !BuildInfo.isHostingTests, updater == nil else { return }

        let updater = SPUUpdater(
            hostBundle: .main,
            applicationBundle: .main,
            userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: self),
            delegate: self
        )
        updater.automaticallyChecksForUpdates = true
        updater.automaticallyDownloadsUpdates = true

        do {
            try updater.start()
            self.updater = updater
        } catch {
            Logging.info("[Update] Updater did not start: \(error.localizedDescription)")
        }
    }

    /// Runs Sparkle's install-and-relaunch as soon as nothing is in use: at once, or after a later popover close.
    func installWhenIdle(_ install: @escaping () -> Void) {
        waitingInstall = install
        installIfIdle()
    }

    @objc private func popoverDidClose() {
        lastPopoverClose = Date()
        if waitingInstall != nil { retry(after: waitAfterPopoverCloses) }
    }

    @objc private func installIfIdle() {
        guard let install = waitingInstall, canRelaunch() else { return }
        let sinceClose = Date().timeIntervalSince(lastPopoverClose)
        guard sinceClose >= waitAfterPopoverCloses else {
            retry(after: waitAfterPopoverCloses - sinceClose)
            return
        }
        waitingInstall = nil
        install()
    }

    private func retry(after delay: TimeInterval) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(installIfIdle), object: nil)
        perform(#selector(installIfIdle), with: nil, afterDelay: delay)
    }
}

extension SoftwareUpdater: SPUUpdaterDelegate {
    // Returning true holds Sparkle's cycle until the handler runs.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        installWhenIdle(immediateInstallHandler)
        if waitingInstall != nil {
            Logging.info("[Update] \(item.displayVersionString) is ready and waits until MacClipboard is not in use, or quits")
        }
        return true
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        Logging.info("[Update] Installing \(item.displayVersionString) and relaunching")
        onWillInstall?()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        let error = error as NSError
        guard !(error.domain == SUSparkleErrorDomain && error.code == Int(SUError.noUpdateError.rawValue)) else { return }
        Logging.info("[Update] Update check failed: \(error.localizedDescription)")
    }
}

// An update Sparkle cannot install unattended (no write access to the app's folder, say) reaches the user
// driver as a scheduled update; declining to show it leaves it unshown until the next launch tries again.
extension SoftwareUpdater: SPUStandardUserDriverDelegate {
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    nonisolated func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        Logging.info("[Update] Skipped \(update.displayVersionString): it cannot be installed without asking the user")
    }
}
