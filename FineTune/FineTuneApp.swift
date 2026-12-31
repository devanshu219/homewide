// FineTune/FineTuneApp.swift
import SwiftUI
import UserNotifications
import FluidMenuBarExtra
import AppKit
import os

private let logger = Logger(subsystem: "com.devanshu.homewide", category: "App")

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var audioEngine: AudioEngine?

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let audioEngine = audioEngine else {
            return
        }
        let urlHandler = URLHandler(audioEngine: audioEngine)

        for url in urls {
            urlHandler.handleURL(url)
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner])
    }

    /// LSUIElement agent — closing the Settings window must not terminate the app.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

@main
enum Launcher {
    @MainActor static func main() {
        // The same program also plays the sound of one browser tab, see `TabPlayer`.
        if let flag = CommandLine.arguments.firstIndex(of: TabPlayer.argument) {
            TabPlayer.run(sampleRate: CommandLine.arguments.dropFirst(flag + 1).first.flatMap(Double.init) ?? 48000)
        }
        FineTuneApp.main()
    }
}

struct FineTuneApp: App {
    private static let originalBundleID = "com.finetuneapp.FineTune"

    /// The original FineTune and Homewide tap the same apps, so running both would process every sound twice.
    /// Quit the original if it is running now or starts later (for example from its own login item). It is a menu bar
    /// app, so macOS posts no launch notification for it, but the list of running apps does change.
    @MainActor
    private static func closeOriginalFineTune() {
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: originalBundleID) where !running.isTerminated {
            logger.info("Quitting the original FineTune so it does not process audio twice")
            if !running.terminate() { running.forceTerminate() }
        }
    }

    @MainActor private static var runningAppsObservation: NSKeyValueObservation?

    @MainActor
    private static func keepOriginalFineTuneClosed() {
        closeOriginalFineTune()
        runningAppsObservation = NSWorkspace.shared.observe(\.runningApplications) { _, _ in
            Task { @MainActor in closeOriginalFineTune() }
        }
    }

    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var audioEngine: AudioEngine
    @State private var accessibility: AccessibilityPermissionService
    @State private var mediaKeyStatus: MediaKeyStatus
    @State private var popupVisibility: PopupVisibilityService
    @State private var hudController: HUDWindowController
    @State private var mediaKeyMonitor: MediaKeyMonitor
    @State private var feedbackPlayer: VolumeFeedbackPlayer
    @State private var iconCoordinator: MenuBarIconCoordinator
    @State private var menuBarPopupController: MenuBarPopupController
    @State private var shortcutsRegistry: ShortcutsRegistry
    @State private var resolver: TargetAppResolver
    @StateObject private var updateManager = UpdateManager()
    @State private var showMenuBarExtra = true

    /// Snapshot icon computed at launch from the user's chosen style and the current
    /// default-device volume/mute. The coordinator keeps it in sync afterwards.
    private let launchIconImage: NSImage

    var body: some Scene {
        // Declared before FluidMenuBarExtra so this Settings scene wins over
        // FluidMenuBarExtra's `Settings {}` placeholder. Both ⌘, and the
        // gear button route here via openSettings().
        Settings {
            SettingsRootView(
                settings: audioEngine.settingsManager,
                audioEngine: audioEngine,
                deviceVolumeMonitor: audioEngine.deviceVolumeMonitor as! DeviceVolumeMonitor,
                accessibility: accessibility,
                mediaKeyStatus: mediaKeyStatus,
                mediaKeyMonitor: mediaKeyMonitor,
                shortcutsRegistry: shortcutsRegistry,
                updateManager: updateManager
            )
        }
        FluidMenuBarExtra("Homewide", image: launchIconImage, isInserted: $showMenuBarExtra) {
            menuBarContent
        }
    }

    @State private var playback = PlaybackController()

    @ViewBuilder
    private var menuBarContent: some View {
        MenuBarPopupView(
            audioEngine: audioEngine,
            updateManager: updateManager,
            permission: audioEngine.permission,
            popupVisibility: popupVisibility,
            playback: playback
        )
        .task {
            // Idempotent: subsequent task runs (popup re-open) are no-ops inside start().
            shortcutsRegistry.start()
        }
    }

    init() {
        // Install crash handler to clean up aggregate devices on abnormal exit
        CrashGuard.install()
        // Destroy any orphaned aggregate devices from previous crashes
        OrphanedTapCleanup.destroyOrphanedDevices()

        Self.keepOriginalFineTuneClosed()

        let settings = SettingsManager()
        // `open -a "Homewide" --args --launch-at-login on` (or off) sets the same option as Settings > General.
        let launchArgs = ProcessInfo.processInfo.arguments
        if let flag = launchArgs.firstIndex(of: "--launch-at-login"), flag + 1 < launchArgs.count,
           ["on", "off"].contains(launchArgs[flag + 1]) {
            var appSettings = settings.appSettings
            appSettings.launchAtLogin = launchArgs[flag + 1] == "on"
            settings.appSettings = appSettings
        }
        let profileManager = AutoEQProfileManager()
        profileManager.prepare(settings.chosenAutoEQProfileIDs)
        CrashNotice.shared.start()
        let permission = AudioRecordingPermission()
        // First line of every run in the log file, so a problem report shows what the app was allowed to do.
        logger.info("Started \(SupportReport.versionText, privacy: .public) on macOS \(ProcessInfo.processInfo.operatingSystemVersionString, privacy: .public). Audio recording \(permission.status, privacy: .public), Accessibility \(AXIsProcessTrusted(), privacy: .public)")
        let engine = AudioEngine(permission: permission, settingsManager: settings, autoEQProfileManager: profileManager)
        _audioEngine = State(initialValue: engine)
        engine.browserTabs.attach(engine)

        // `open -a "Homewide" --args --connect-airplay Kitchen` reconnects that AirPlay speaker (or the last one
        // used when no name is given), exactly like the Connect button in the popup.
        if let flag = launchArgs.firstIndex(of: "--connect-airplay") {
            let wanted = flag + 1 < launchArgs.count && !launchArgs[flag + 1].hasPrefix("--") ? launchArgs[flag + 1] : nil
            Task { @MainActor in await engine.airPlayConnector.connect(wanted) }
        }

        // Media keys / HUD services — instantiated at app scope so the tap
        // and HUD panel outlive popup open/close cycles.
        let accessibilityService = AccessibilityPermissionService()
        let statusService = MediaKeyStatus()
        let popupService = PopupVisibilityService()
        let hud = HUDWindowController(settingsManager: settings, mediaKeyStatus: statusService, popupVisibility: popupService)
        let feedbackPlayer = VolumeFeedbackPlayer()

        // Wire the interactive Tahoe slider back to the device volume monitor.
        // Mirrors the mute semantics applied for media-key drags (auto-unmute
        // when ramping above 0 from muted; auto-mute when dragging down to 0)
        // so the HUD slider and F11/F12 behave identically.
        hud.volumeWriter = { [weak engine] sliderFraction in
            guard let tier = engine?.setGroupVolume(sliderFraction: sliderFraction) else { return }
            feedbackPlayer.requestFeedback(
                gain: VolumeFeedback.gain(tier: tier, sliderFraction: sliderFraction)
            )
        }

        let monitor = MediaKeyMonitor(
            decoder: IOKitMediaKeyDecoder(),
            audioEngine: engine,
            settingsManager: settings,
            accessibility: accessibilityService,
            hudController: hud,
            popupVisibility: popupService,
            mediaKeyStatus: statusService
        )
        monitor.feedbackPlayer = feedbackPlayer
        _accessibility = State(initialValue: accessibilityService)
        _mediaKeyStatus = State(initialValue: statusService)
        _popupVisibility = State(initialValue: popupService)
        _hudController = State(initialValue: hud)
        _mediaKeyMonitor = State(initialValue: monitor)
        _feedbackPlayer = State(initialValue: feedbackPlayer)

        let coordinator = MenuBarIconCoordinator(
            deviceVolumeMonitor: engine.deviceVolumeMonitor as! DeviceVolumeMonitor,
            deviceProvider: engine.deviceMonitor,
            settings: settings
        )
        monitor.iconCoordinator = coordinator
        // Defer start() so NSApplication.shared is fully bootstrapped before we walk NSApp.windows.
        DispatchQueue.main.async { [coordinator] in coordinator.start() }
        _iconCoordinator = State(initialValue: coordinator)

        // Render the scene's first frame with the user's chosen style instead of a generic
        // placeholder, so non-speaker styles don't briefly flash a speaker icon at launch.
        let launchVolumeMonitor = engine.deviceVolumeMonitor
        let launchID = launchVolumeMonitor.defaultDeviceID
        let launchState = MenuBarIconState.baseline(
            style: settings.appSettings.menuBarIconStyle,
            volume: launchVolumeMonitor.volumes[launchID] ?? 1.0,
            muted: launchVolumeMonitor.muteStates[launchID] ?? false,
            deviceSymbol: MenuBarDeviceIconResolver.resolveSymbol(
                priorityOrder: settings.devicePriorityOrder,
                outputDevices: engine.deviceMonitor.outputDevices,
                defaultDeviceID: launchID,
                overrideForUID: { settings.getDeviceIconOverride(for: $0) }
            )
        )
        // The fallback must go through the shared canvas too, or the status
        // item launches at natural symbol width and jumps on the first apply().
        launchIconImage = launchState.image.nsImage()
            ?? MenuBarIconImage.systemSymbol("speaker.wave.2").nsImage()!

        // Start Accessibility polling immediately so `isTrustedCached` is live
        // before the user first opens Settings. The trust-flip callback wires
        // the monitor to reconcile its tap state whenever trust changes — this
        // is the single source of truth for retroactive start/stop (a `.onChange`
        // inside MenuBarPopupView would miss flips when the popup is closed).
        accessibilityService.onTrustChanged = { [weak monitor] _ in
            monitor?.reconcile()
        }
        accessibilityService.start()
        monitor.reconcile()

        // Global hotkeys (KeyboardShortcuts SPM, Carbon-backed; no Accessibility
        // permission required for the hotkey itself). Registry start() is deferred
        // to a SwiftUI `.task` on the popup content so the FluidMenuBarExtra
        // status item has been materialized before any hotkey can fire.
        let popupController = MenuBarPopupController()
        let resolver = TargetAppResolver(
            ownBundleID: Bundle.main.bundleIdentifier ?? "com.devanshu.homewide"
        )
        resolver.start()
        let registry = ShortcutsRegistry(
            settings: settings,
            popupController: popupController,
            resolver: resolver,
            audioEngine: engine,
            hud: hud
        )
        _menuBarPopupController = State(initialValue: popupController)
        _shortcutsRegistry = State(initialValue: registry)
        _resolver = State(initialValue: resolver)

        // Pass engine to AppDelegate
        _appDelegate.wrappedValue.audioEngine = engine

        if permission.status == .unknown {
            permission.request()
        }

        // DeviceVolumeMonitor is now created and started inside AudioEngine
        // This ensures proper initialization order: deviceMonitor.start() -> deviceVolumeMonitor.start()

        // Permission is asked when the first notification is posted (UNUserNotificationCenter.post).
        UNUserNotificationCenter.current().delegate = _appDelegate.wrappedValue

        // Flush debounced settings + tear down the CGEventTap before dealloc.
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [settings, monitor, accessibilityService, hud, coordinator] _ in
            MainActor.assumeIsolated {
                coordinator.stop()
                monitor.stop()
                accessibilityService.stop()
                hud.shutdown()
                settings.flushSync()
            }
        }
    }
}
