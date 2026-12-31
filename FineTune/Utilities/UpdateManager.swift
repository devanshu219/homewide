// FineTune/Utilities/UpdateManager.swift
import Combine
import Foundation
import Sparkle
import UserNotifications

/// Installs new versions of Homewide through Sparkle. The feed (`SUFeedURL`) and the public key that every
/// update must be signed with (`SUPublicEDKey`) are in Info.plist. Both are our own, so a release of the original
/// FineTune can never be offered or accepted.
@MainActor
final class UpdateManager: NSObject, ObservableObject {
    private var updaterController: SPUStandardUpdaterController!
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Homewide", category: "UpdateManager")

    @Published private(set) var canCheckForUpdates = false
    /// A version found by the daily check that the user has not looked at yet.
    @Published private(set) var availableVersion: String?
    @Published var automaticallyChecksForUpdates = false {
        didSet {
            guard automaticallyChecksForUpdates != updaterController.updater.automaticallyChecksForUpdates else { return }
            updaterController.updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    override init() {
        super.init()
        updaterController = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: self)
        automaticallyChecksForUpdates = updaterController.updater.automaticallyChecksForUpdates

        // Unit tests must not contact the feed.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        do {
            try updaterController.updater.start()
        } catch {
            logger.error("Updater did not start: \(error.localizedDescription)")
        }
        updaterController.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .assign(to: &$canCheckForUpdates)
    }

    /// Checks now, or brings an update that is already waiting to the front.
    func checkForUpdates() {
        updaterController.checkForUpdates(nil)
    }

    var lastUpdateCheckDate: Date? {
        updaterController.updater.lastUpdateCheckDate
    }

    private func announce(_ version: String) {
        let content = UNMutableNotificationContent()
        content.title = "Homewide \(version) is available"
        content.body = "Click the Homewide icon in the menu bar, then Update."
        UNUserNotificationCenter.current().post(UNNotificationRequest(identifier: "update-available", content: content, trigger: nil))
    }
}

extension UpdateManager: SPUUpdaterDelegate {
    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        // "No update found" also arrives here.
        guard (error as NSError).code != Int(SUError.noUpdateError.rawValue) else { return }
        logger.error("Update stopped: \(error.localizedDescription)")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        logger.info("Installing update \(item.displayVersionString)")
    }
}

/// A menu bar app has no window in front, so a window opened by the daily check would stay hidden behind others.
/// The popup shows a button instead, and the user opens the update from there.
extension UpdateManager: @preconcurrency SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        availableVersion = update.displayVersionString
        logger.info("Update \(update.displayVersionString) is available")
        announce(update.displayVersionString)
    }

    func standardUserDriverWillFinishUpdateSession() {
        availableVersion = nil
    }
}
