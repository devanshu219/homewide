// FineTune/Audio/Engine/AudioEngine.swift
import AppKit
import AudioToolbox
import AVFoundation
import Foundation
import os
import UserNotifications

@Observable
@MainActor
final class AudioEngine {
    let processMonitor: any AudioProcessMonitoring
    var browserTabs = BrowserTabs()
    let deviceMonitor: any AudioDeviceProviding
    /// Reconnects the user's AirPlay speakers (the AirPlay output vanishes whenever the system output moves away).
    @ObservationIgnored private(set) var airPlayConnector: AirPlayConnector!
    let bluetoothDeviceMonitor: BluetoothDeviceMonitor
    let deviceVolumeMonitor: any DeviceVolumeProviding
    let volumeState: VolumeState
    let settingsManager: SettingsManager
    let autoEQProfileManager: AutoEQProfileManager
    let permission: AudioRecordingPermission
    let appListCoordinator: AppListCoordinator

    #if !APP_STORE
    let ddcController: DDCController
    #endif

    private var taps: [pid_t: any ProcessTapControlling] = [:]

    // MARK: - AirPlay output sync (see DESIGN-AIRPLAY-SYNC.md)

    /// Process-wide delay-alignment plan currently pushed to every tap. `.inactive` = original behaviour.
    private(set) var outputSyncPlan: OutputSyncPlan = .inactive
    /// Human-readable reason when a tap had to fall back to playing without alignment (nil = none).
    private(set) var outputSyncUnavailableReason: String?
    private var speakerTimingStates: [String: SpeakerTimingState] = [:]
    /// Measured for the current connection only.
    private var bluetoothCorrectionsMs: [String: Int] = [:]
    /// The connection the automatic Sync now ran for last, so a failed attempt is not repeated.
    @ObservationIgnored private var autoMeasuredUIDs: Set<String> = []
    @ObservationIgnored private var autoMeasureTask: Task<Void, Never>?

    /// Debounced planner. Reads live transport/latency from Core Audio; unknown UIDs are simply dropped.
    @ObservationIgnored private let outputSyncCoordinator = OutputSyncCoordinator(
        latencyProvider: { uid in
            guard let id = AudioDeviceID.fromUID(uid) else { return nil }
            return OutputLatencyInfo(uid: uid, transport: id.readTransportType(), latencyMs: id.readOutputLatencyMs())
        },
        expand: { uid in
            AudioDeviceID.fromUID(uid)?.aggregateSubDeviceUIDs()
        }
    )
    /// Inputs of the last scheduled refresh; identical inputs skip scheduling (device events force it).
    @ObservationIgnored private var lastOutputSyncInputs: OutputSyncInputKey?

    private struct OutputSyncInputKey: Equatable {
        let routed: Set<String>
        let enabled: Bool
        let offsets: [String: Int]
        let gains: [String: Float]
    }

    @ObservationIgnored private var groupBalance = GroupVolumeBalance()

    /// Factory for creating tap controllers. Overridable for testing.
    private let tapFactory: @MainActor (AudioApp, [String], String?) throws -> any ProcessTapControlling

    /// Closure to check if a device is alive. Overridable for testing.
    private let isAliveCheck: (AudioDeviceID) -> Bool

    /// One-shot HAL listeners for devices that were present but not alive during priority resolution.
    /// Keyed by AudioDeviceID. Each entry holds the device UID, listener block, and a timeout task.
    private var aliveWatchers: [AudioDeviceID: (uid: String, block: AudioObjectPropertyListenerBlock, timeout: Task<Void, Never>)] = [:]

    /// Number of pending alive watchers (exposed for testing).
    var pendingAliveWatcherCount: Int { aliveWatchers.count }

    private var appliedPIDs: Set<pid_t> = []
    private var appDeviceRouting: [pid_t: String] = [:]  // pid → deviceUID (always explicit)
    private var followsDefault: Set<pid_t> = []  // Apps that follow system default
    private var outputLayerReconcileTask: Task<Void, Never>?  // Debounced reconcile after device changes
    private var airPlayRestoreTask: Task<Void, Never>?
    private var lastOutputConnectTime: Date?  // When a non-AirPlay output last appeared
    private var appsOnCall: Set<pid_t> = []
    private var callEndTasks: [pid_t: Task<Void, Never>] = [:]
    private var tapUpdateRunning: Set<pid_t> = []  // Apps whose tap is being moved to new outputs
    private var tapUpdateQueued: Set<pid_t> = []  // ... and must be checked again afterwards
    private var applyingMirror = false  // True while reconcileAirPlayMirroring changes routing, so it is not mistaken for a user change
    /// The last output default confirmed by FineTune (user change or programmatic switch).
    /// Used to restore after macOS auto-switches to a lower-priority device.
    private var lastConfirmedDefaultUID: String?
    /// The system output before macOS last changed it. macOS often moves on before it reports that a device is gone.
    private var previousDefault: (uid: String, date: Date)?
    /// The system output that was unplugged while in use. It gets the sound back when it returns, unless another
    /// output was chosen in the meantime.
    private var displacedDefault: (uid: String, date: Date)?
    /// Timestamp of the last auto-switch override. Used to distinguish rapid BT auto-switches
    /// (< 1s apart) from deliberate user changes (> 1s after last override).
    private var lastAutoSwitchOverrideTime: Date?
    private var pendingCleanup: [pid_t: Task<Void, Never>] = [:]  // Grace period for stale tap cleanup
    private var staleCleanupTask: Task<Void, Never>?  // Debounced cleanup scheduling
    private var healthMonitorTask: Task<Void, Never>?  // Periodic tap health monitor
    private var tapRecoveryCooldownUntil: [pid_t: Date] = [:]  // Prevents tap recreation thrashing
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Homewide", category: "AudioEngine")

    // MARK: - Priority State Machine

    /// Tracks whether we're waiting for macOS to potentially auto-switch after a device connect.
    private enum PriorityState {
        case stable
        case pendingAutoSwitch(connectedDeviceUID: String, timeoutTask: Task<Void, Never>)
    }

    private var outputPriorityState: PriorityState = .stable
    private var inputPriorityState: PriorityState = .stable

    /// Grace period for auto-switch detection (wired devices)
    private let autoSwitchGracePeriod: TimeInterval = 2.0

    /// Extended grace period for Bluetooth devices (firmware handshake takes longer)
    private let btAutoSwitchGracePeriod: TimeInterval = 5.0

    // MARK: - Echo Suppression

    private let outputEchoTracker = EchoTracker(label: "Output")
    private let inputEchoTracker = EchoTracker(label: "Input")

    var outputDevices: [AudioDevice] {
        deviceMonitor.outputDevices
    }

    func outputVolumeBackend(for deviceID: AudioDeviceID) -> VolumeControlTier {
        deviceVolumeMonitor.outputVolumeBackend(for: deviceID)
    }

    var inputDevices: [AudioDevice] {
        deviceMonitor.inputDevices
    }

    /// Output devices sorted by user-defined priority order.
    /// Devices in the priority list appear in that order; new/unknown devices are appended alphabetically.
    var prioritySortedOutputDevices: [AudioDevice] {
        let devices = outputDevices
        let priorityOrder = settingsManager.devicePriorityOrder
        let devicesByUID = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })

        // Collect devices in priority order (skip stale UIDs)
        var sorted: [AudioDevice] = []
        var seen = Set<String>()
        for uid in priorityOrder {
            if let device = devicesByUID[uid] {
                sorted.append(device)
                seen.insert(uid)
            }
        }

        // Append new devices alphabetically
        let remaining = devices
            .filter { !seen.contains($0.uid) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sorted.append(contentsOf: remaining)

        return sorted
    }

    /// Input devices sorted by user-defined priority order.
    var prioritySortedInputDevices: [AudioDevice] {
        let devices = inputDevices
        let priorityOrder = settingsManager.inputDevicePriorityOrder
        let devicesByUID = Dictionary(devices.map { ($0.uid, $0) }, uniquingKeysWith: { _, latest in latest })

        var sorted: [AudioDevice] = []
        var seen = Set<String>()
        for uid in priorityOrder {
            if let device = devicesByUID[uid] {
                sorted.append(device)
                seen.insert(uid)
            }
        }

        let remaining = devices
            .filter { !seen.contains($0.uid) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        sorted.append(contentsOf: remaining)

        return sorted
    }

    /// Registers any output devices not yet in the priority list.
    /// Call this when devices change (not from computed properties).
    func registerNewDevicesInPriority() {
        let connectedOutputUIDs = Set(outputDevices.map(\.uid))
        for device in outputDevices {
            settingsManager.ensureDeviceInPriority(device.uid, connectedUIDs: connectedOutputUIDs,
                                                   aboveBuiltIn: Self.isBluetooth(device))
        }
        for device in inputDevices {
            settingsManager.ensureInputDeviceInPriority(device.uid)
        }
    }

    /// Returns the highest-priority device that is both connected and alive.
    /// `isDeviceAlive()` is checked internally — callers never need to check separately.
    static func resolveHighestPriority(
        priorityOrder: [String],
        connectedDevices: [AudioDevice],
        excluding: String? = nil,
        isAlive: ((AudioDeviceID) -> Bool)? = nil
    ) -> AudioDevice? {
        let aliveCheck = isAlive ?? { $0.isDeviceAlive() }
        let connected = Dictionary(
            connectedDevices.map { ($0.uid, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for uid in priorityOrder {
            guard uid != excluding,
                  let device = connected[uid],
                  aliveCheck(device.id) else { continue }
            return device
        }
        // Fallback: any alive connected device not excluded
        return connectedDevices.first {
            $0.uid != excluding && aliveCheck($0.id)
        }
    }


    init(
        permission: AudioRecordingPermission,
        settingsManager: SettingsManager,
        autoEQProfileManager: AutoEQProfileManager,
        deviceProvider: (any AudioDeviceProviding)? = nil,
        processMonitor: (any AudioProcessMonitoring)? = nil,
        deviceVolumeMonitor: (any DeviceVolumeProviding)? = nil,
        tapFactory: (@MainActor (AudioApp, [String], String?) throws -> any ProcessTapControlling)? = nil,
        isAlive: ((AudioDeviceID) -> Bool)? = nil,
        startMonitorsAutomatically: Bool = true
    ) {
        self.permission = permission
        let manager = settingsManager
        self.settingsManager = manager
        self.appListCoordinator = AppListCoordinator(settingsManager: manager)
        self.autoEQProfileManager = autoEQProfileManager
        self.volumeState = VolumeState(settingsManager: manager)
        self.isAliveCheck = isAlive ?? { $0.isDeviceAlive() }

        // If a custom deviceProvider is given, use it directly.
        // Otherwise create a real AudioDeviceMonitor (needed by DeviceVolumeMonitor and default tap factory).
        let realDeviceMonitor: AudioDeviceMonitor?
        if let provider = deviceProvider {
            realDeviceMonitor = provider as? AudioDeviceMonitor
            self.deviceMonitor = provider
        } else {
            let monitor = AudioDeviceMonitor()
            realDeviceMonitor = monitor
            self.deviceMonitor = monitor
        }
        self.processMonitor = processMonitor ?? AudioProcessMonitor()
        self.bluetoothDeviceMonitor = BluetoothDeviceMonitor()

        #if !APP_STORE
        let ddc = DDCController(settingsManager: manager)
        self.ddcController = ddc
        if let dvMonitor = deviceVolumeMonitor {
            self.deviceVolumeMonitor = dvMonitor
        } else {
            guard let realDeviceMonitor else {
                preconditionFailure("AudioEngine: must provide deviceVolumeMonitor when deviceProvider is not AudioDeviceMonitor")
            }
            self.deviceVolumeMonitor = DeviceVolumeMonitor(deviceMonitor: realDeviceMonitor, settingsManager: manager, ddcController: ddc)
        }
        #else
        if let dvMonitor = deviceVolumeMonitor {
            self.deviceVolumeMonitor = dvMonitor
        } else {
            guard let realDeviceMonitor else {
                preconditionFailure("AudioEngine: must provide deviceVolumeMonitor when deviceProvider is not AudioDeviceMonitor")
            }
            self.deviceVolumeMonitor = DeviceVolumeMonitor(deviceMonitor: realDeviceMonitor, settingsManager: manager)
        }
        #endif

        // Tap factory: use provided factory or default to ProcessTapController
        if let factory = tapFactory {
            self.tapFactory = factory
        } else {
            self.tapFactory = { app, deviceUIDs, preferredSource in
                if deviceUIDs.count == 1 {
                    return ProcessTapController(
                        app: app,
                        targetDeviceUID: deviceUIDs[0],
                        deviceMonitor: realDeviceMonitor,
                        preferredTapSourceDeviceUID: preferredSource
                    )
                } else {
                    return ProcessTapController(
                        app: app,
                        targetDeviceUIDs: deviceUIDs,
                        deviceMonitor: realDeviceMonitor,
                        preferredTapSourceDeviceUID: preferredSource
                    )
                }
            }
        }

        outputEchoTracker.onTimeout = { [weak self] _ in
            self?.restoreConfirmedDefault()
        }
        inputEchoTracker.onTimeout = { [weak self] _ in
            guard let self, self.settingsManager.appSettings.lockInputDevice else { return }
            self.restoreLockedInputDevice()
        }

        // Wire callbacks — needed for both test and production mode
        wireCallbacks()

        let connector = AirPlayConnector(settings: manager, isConnected: { [weak self] in self?.hasAirPlayOutput ?? false },
                                         session: { [weak self] in self?.outputDevices.first(where: \.isAirPlay)?.uid })
        connector.onConnected = { [weak self] _ in self?.applyPreferredAirPlayName() }
        airPlayConnector = connector
        applyPreferredAirPlayName()

        if startMonitorsAutomatically {
            Task { @MainActor in
                if self.permission.status == .authorized {
                    self.processMonitor.start()
                }
                self.deviceMonitor.start()
                self.bluetoothDeviceMonitor.start()

                #if !APP_STORE
                ddc.onProbeCompleted = { [weak self] in
                    self?.deviceVolumeMonitor.refreshAfterDDCProbe()
                    self?.refreshAllTapOutputStates()
                }
                ddc.start()
                #endif

                // Start device volume monitor AFTER deviceMonitor.start() populates devices
                self.deviceVolumeMonitor.start()

                self.applyPersistedSettings()
                self.registerNewDevicesInPriority()
                // Seed the confirmed default from whatever macOS has at startup
                self.lastConfirmedDefaultUID = self.deviceVolumeMonitor.defaultDeviceUID
                if manager.appSettings.lockInputDevice {
                    self.restoreLockedInputDevice()
                }
            }
        }

        // Start process monitor when permission is granted
        if permission.status != .authorized {
            observePermissionGranted()
        }
    }

    private func observePermissionGranted() {
        withObservationTracking {
            _ = self.permission.status
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.permission.status == .authorized {
                    self.processMonitor.start()
                    self.applyPersistedSettings()
                    self.startHealthMonitor()
                    self.logger.info("Audio capture authorized — process monitor started")
                } else {
                    self.observePermissionGranted()
                }
            }
        }
    }

    /// Wire all event callbacks from monitors to AudioEngine handlers.
    private func wireCallbacks() {
        // Sync device volume changes to taps for VU meter accuracy
        deviceVolumeMonitor.onVolumeChanged = { [weak self] deviceID, newVolume in
            guard let self else { return }
            guard let deviceUID = self.deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid else { return }
            let loudnessEnabled = self.settingsManager.appSettings.loudnessCompensationEnabled
            self.pushSoftwareGain(of: deviceID, uid: deviceUID)
            for (_, tap) in self.taps {
                if tap.currentDeviceUID == deviceUID {
                    tap.currentDeviceVolume = newVolume
                    if tap.currentDeviceUIDs.count == 1,
                       self.outputVolumeBackend(for: deviceID) == .software {
                        tap.volume = self.effectiveVolume(for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
                    }
                    tap.updateLoudnessCompensation(
                        volume: self.effectiveLoudnessVolume(for: tap),
                        enabled: loudnessEnabled
                    )
                }
            }
        }

        deviceVolumeMonitor.onMuteChanged = { [weak self] deviceID, isMuted in
            guard let self else { return }
            guard let deviceUID = self.deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid else { return }
            self.pushSoftwareGain(of: deviceID, uid: deviceUID)
            for (_, tap) in self.taps {
                if tap.currentDeviceUID == deviceUID {
                    tap.isDeviceMuted = isMuted
                    if tap.currentDeviceUIDs.count == 1,
                       self.outputVolumeBackend(for: deviceID) == .software {
                        tap.volume = self.effectiveVolume(for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
                    }
                }
            }
        }

        deviceVolumeMonitor.onExternalVolumeChange = { [weak self] deviceID, old, new in
            self?.followSystemVolume(of: deviceID, from: old, to: new)
        }
        deviceVolumeMonitor.onExternalMuteChange = { [weak self] deviceID, muted in
            self?.followSystemMute(of: deviceID, muted: muted)
        }

        (processMonitor as? AudioProcessMonitor)?.tabApp = { [weak self] in self?.browserTabs.app(for: $0) }
        processMonitor.onAppsChanged = { [weak self] apps in
            self?.applyPersistedSettings()
            self?.adoptNewSoundProcesses(in: apps)
            self?.scheduleStaleCleanup()
        }

        // Priority order closures — only for concrete AudioDeviceMonitor
        if let realMonitor = deviceMonitor as? AudioDeviceMonitor {
            realMonitor.outputPriorityOrder = { [weak self] in
                self?.settingsManager.devicePriorityOrder ?? []
            }
            realMonitor.inputPriorityOrder = { [weak self] in
                self?.settingsManager.inputDevicePriorityOrder ?? []
            }
            realMonitor.onBTDeviceSampleRateChanged = { [weak self] uid, newRate in
                Task { @MainActor [weak self] in
                    await self?.handleBTDeviceSampleRateChanged(uid: uid, newRate: newRate)
                }
            }
        }

        deviceMonitor.onDeviceDisconnected = { [weak self] deviceUID, deviceName in
            self?.handleDeviceDisconnected(deviceUID, name: deviceName)
            if SettingsManager.airPlaySessionKey(deviceUID) != nil { self?.reconnectAirPlayIfDisplaced() }
            self?.scheduleOutputLayerReconcile()
            self?.bluetoothDeviceMonitor.refresh()
            self?.scheduleOutputSyncRefresh(force: true)
        }

        deviceMonitor.onDeviceConnected = { [weak self] deviceUID, deviceName in
            if self?.deviceMonitor.device(for: deviceUID)?.isAirPlay == false { self?.lastOutputConnectTime = Date() }
            self?.handleDeviceConnected(deviceUID, name: deviceName)
            self?.scheduleOutputLayerReconcile()
            self?.bluetoothDeviceMonitor.notifyDeviceAppearedInCoreAudio()
            self?.scheduleOutputSyncRefresh(force: true)
        }

        deviceMonitor.onInputDeviceDisconnected = { [weak self] deviceUID, deviceName in
            self?.logger.info("Input device disconnected: \(deviceName) (\(deviceUID))")
            self?.handleInputDeviceDisconnected(deviceUID)
        }

        deviceMonitor.onInputDeviceConnected = { [weak self] deviceUID, deviceName in
            self?.logger.info("Input device connected: \(deviceName) (\(deviceUID))")
            self?.settingsManager.ensureInputDeviceInPriority(deviceUID)
            self?.handleInputDeviceConnected(deviceUID, name: deviceName)
        }

        deviceVolumeMonitor.onDefaultDeviceChanged = { [weak self] newDefaultUID in
            self?.handleDefaultDeviceChanged(newDefaultUID)
            self?.scheduleOutputLayerReconcile()
            self?.scheduleOutputSyncRefresh(force: true)
        }

        deviceVolumeMonitor.onDefaultInputDeviceChanged = { [weak self] newDefaultInputUID in
            Task { @MainActor [weak self] in
                self?.handleDefaultInputDeviceChanged(newDefaultInputUID)
            }
        }
    }

    var apps: [AudioApp] {
        processMonitor.activeApps
    }

    // MARK: - Displayable Apps (Active + Pinned Inactive)

    /// Combined list of active apps and pinned inactive apps for UI display.
    /// Pinned apps appear first (sorted alphabetically), then unpinned active apps (sorted alphabetically).
    var displayableApps: [DisplayableApp] {
        let activeApps = apps
            .filter { !appListCoordinator.isIgnored(identifier: $0.persistenceIdentifier) && !BrowserTab.isTab($0.bundleID) }
        let activeIdentifiers = Set(activeApps.map { $0.persistenceIdentifier })

        // Get pinned apps that are not currently active
        let pinnedInactiveInfos = appListCoordinator.pinnedAppInfo()
            .filter { !activeIdentifiers.contains($0.persistenceIdentifier) }

        // Pinned active apps (sorted alphabetically)
        let pinnedActive = activeApps
            .filter { appListCoordinator.isPinned(identifier: $0.persistenceIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { DisplayableApp.active($0) }

        // Pinned inactive apps (sorted alphabetically)
        let pinnedInactive = pinnedInactiveInfos
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
            .map { DisplayableApp.pinnedInactive($0) }

        // Unpinned active apps (sorted alphabetically)
        let unpinnedActive = activeApps
            .filter { !appListCoordinator.isPinned(identifier: $0.persistenceIdentifier) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            .map { DisplayableApp.active($0) }

        return pinnedActive + pinnedInactive + unpinnedActive
    }

    // MARK: - Pinning

    /// Pin an active app so it remains visible when inactive.
    func pinApp(_ app: AudioApp) {
        appListCoordinator.pinApp(app)
    }

    /// Unpin an app by its persistence identifier.
    func unpinApp(_ identifier: String) {
        appListCoordinator.unpinApp(identifier)
    }

    /// Check if an app is pinned.
    func isPinned(_ app: AudioApp) -> Bool {
        appListCoordinator.isPinned(app)
    }

    /// Check if an identifier is pinned (for inactive apps).
    func isPinned(identifier: String) -> Bool {
        appListCoordinator.isPinned(identifier: identifier)
    }

    // MARK: - Ignored Apps

    /// Hide an active app so FineTune ignores it entirely. Persists the ignore,
    /// then tears down the live tap so audio returns to natural volume.
    func ignoreApp(_ app: AudioApp) {
        appListCoordinator.recordIgnore(app)

        defer { scheduleOutputSyncRefresh() }
        if let tap = taps.removeValue(forKey: app.id) {
            tap.invalidate()
        }
        appDeviceRouting.removeValue(forKey: app.id)
        followsDefault.remove(app.id)
        appliedPIDs.remove(app.id)
    }

    /// Unhide an app by its persistence identifier.
    /// Immediately creates a tap if the app is currently running.
    func unignoreApp(_ identifier: String) {
        appListCoordinator.clearIgnore(identifier)
        applyPersistedSettings()
    }

    /// Check if an identifier is hidden.
    func isIgnored(identifier: String) -> Bool {
        appListCoordinator.isIgnored(identifier: identifier)
    }

    // MARK: - Inactive App Settings (by persistence identifier)

    func getVolumeForInactive(identifier: String) -> Float {
        appListCoordinator.getVolumeForInactive(identifier: identifier)
    }

    func setVolumeForInactive(identifier: String, to volume: Float) {
        appListCoordinator.setVolumeForInactive(identifier: identifier, to: volume)
    }

    func getBoostForInactive(identifier: String) -> BoostLevel {
        appListCoordinator.getBoostForInactive(identifier: identifier)
    }

    func setBoostForInactive(identifier: String, to boost: BoostLevel) {
        appListCoordinator.setBoostForInactive(identifier: identifier, to: boost)
    }

    func getMuteForInactive(identifier: String) -> Bool {
        appListCoordinator.getMuteForInactive(identifier: identifier)
    }

    func setMuteForInactive(identifier: String, to muted: Bool) {
        appListCoordinator.setMuteForInactive(identifier: identifier, to: muted)
    }

    func getEQSettingsForInactive(identifier: String) -> EQSettings {
        appListCoordinator.getEQSettingsForInactive(identifier: identifier)
    }

    func setEQSettingsForInactive(_ settings: EQSettings, identifier: String) {
        appListCoordinator.setEQSettingsForInactive(settings, identifier: identifier)
    }

    func getDeviceRoutingForInactive(identifier: String) -> String? {
        appListCoordinator.getDeviceRoutingForInactive(identifier: identifier)
    }

    func setDeviceRoutingForInactive(identifier: String, deviceUID: String?) {
        appListCoordinator.setDeviceRoutingForInactive(identifier: identifier, deviceUID: deviceUID)
    }

    func isFollowingDefaultForInactive(identifier: String) -> Bool {
        appListCoordinator.isFollowingDefaultForInactive(identifier: identifier)
    }

    func getDeviceSelectionModeForInactive(identifier: String) -> DeviceSelectionMode {
        appListCoordinator.getDeviceSelectionModeForInactive(identifier: identifier)
    }

    func setDeviceSelectionModeForInactive(identifier: String, to mode: DeviceSelectionMode) {
        appListCoordinator.setDeviceSelectionModeForInactive(identifier: identifier, to: mode)
    }

    func getSelectedDeviceUIDsForInactive(identifier: String) -> Set<String> {
        appListCoordinator.getSelectedDeviceUIDsForInactive(identifier: identifier)
    }

    func setSelectedDeviceUIDsForInactive(identifier: String, to uids: Set<String>) {
        appListCoordinator.setSelectedDeviceUIDsForInactive(identifier: identifier, to: uids)
    }

    /// Audio levels for all active apps (for VU meter visualization)
    /// Returns a dictionary mapping PID to peak audio level (0-1)
    var audioLevels: [pid_t: Float] {
        var levels: [pid_t: Float] = [:]
        for (pid, tap) in taps {
            levels[pid] = tap.audioLevel
        }
        return levels
    }

    /// Get audio level for a specific app
    func getAudioLevel(for app: AudioApp) -> Float {
        taps[app.id]?.audioLevel ?? 0.0
    }

    func start() {
        // Monitors have internal guards against double-starting
        if permission.status == .authorized {
            processMonitor.start()
        }
        deviceMonitor.start()
        applyPersistedSettings()
        if permission.status == .authorized {
            startHealthMonitor()
        }

        // Restore locked input device if feature is enabled
        if settingsManager.appSettings.lockInputDevice {
            restoreLockedInputDevice()
        }

        logger.info("AudioEngine started")
    }

    func stop() {
        outputSyncCoordinator.cancel()
        outputLayerReconcileTask?.cancel()
        airPlayRestoreTask?.cancel()
        stopHealthMonitor()
        processMonitor.stop()
        deviceMonitor.stop()
        for tap in taps.values {
            tap.invalidate()
        }
        taps.removeAll()
        logger.info("AudioEngine stopped")
    }

    /// Explicit shutdown for app termination. Ensures all listeners are cleaned up.
    /// Call from applicationWillTerminate or equivalent lifecycle hook.
    /// Note: For menu bar apps, process exit cleans up resources anyway, so this is optional.
    func shutdown() {
        stop()
        deviceVolumeMonitor.stop()
        logger.info("AudioEngine shutdown complete")
    }

    // MARK: - AirPlay Output Sync

    /// True when any listed output device is an AirPlay (HomePod etc.) device.
    var hasAirPlayOutput: Bool {
        outputDevices.contains { $0.isAirPlay }
    }

    /// Delay (ms) the current plan adds to this hardware output. 0 when alignment is inactive.
    func appliedSyncDelayMs(for deviceUID: String) -> Int {
        guard !outputSyncPlan.isActive else { return outputSyncPlan.delayMs(for: deviceUID) }
        // Without an AirPlay speaker each app is aligned on its own; show what the app playing on this output uses.
        return taps.values.lazy.filter { $0.currentDeviceUIDs.contains(deviceUID) }
            .map { self.outputSyncPlan.forTap(outputs: $0.currentDeviceUIDs, hasAirPlay: false).delayMs(for: deviceUID) }.max() ?? 0
    }

    func setAlignAirPlayOutputs(_ enabled: Bool) {
        var settings = settingsManager.appSettings
        guard settings.alignAirPlayOutputs != enabled else { return }
        settings.alignAirPlayOutputs = enabled
        settingsManager.appSettings = settings
        scheduleOutputSyncRefresh(force: true)
    }

    /// Shows the remembered speaker name (for example "Bedroom") instead of the generic "AirPlay" output name.
    func applyPreferredAirPlayName() {
        (deviceMonitor as? AudioDeviceMonitor)?.preferredAirPlayName = settingsManager.appSettings.lastAirPlaySpeaker
    }

    // MARK: - AirPlay mirroring

    /// Bumped whenever an output choice changes so views that read it redraw (settings are not observable).
    private(set) var outputLayersRevision = 0

    /// Global switch: also play on the MacBook speakers. Turning the last output off turns the AirPlay speaker on.
    func setMirrorAirPlayToBuiltIn(_ enabled: Bool) {
        var choice = settingsManager.appSettings.globalOutputs
        guard choice.mac != enabled else { return }
        choice.mac = enabled
        if choice.isEmpty { choice.airPlay = true }
        choice.multi = nil
        setGlobalOutputs(choice)
    }

    /// Global switch: play on the AirPlay speaker. Off keeps the speaker connected but sends it nothing.
    /// Turning it on while no speaker is connected reconnects the preferred one.
    func setPlayOnAirPlay(_ enabled: Bool) {
        var choice = settingsManager.appSettings.globalOutputs
        guard choice.airPlay != enabled else { return }
        choice.airPlay = enabled
        if choice.isEmpty { choice.mac = true }
        choice.multi = nil
        setGlobalOutputs(choice)
    }

    // MARK: Global Single / Multi

    var globalOutputMode: DeviceSelectionMode {
        _ = outputLayersRevision
        return settingsManager.appSettings.multiOutput ? .multi : .single
    }

    /// Saves the outputs for everything without an own choice and moves audio there. The system output is only moved
    /// when it is not an AirPlay speaker: moving it away from one makes macOS disconnect that speaker.
    func setGlobalOutputs(_ choice: AppOutputOverride) { setGlobalOutputs(choice, connects: true) }

    private func setGlobalOutputs(_ choice: AppOutputOverride, connects: Bool) {
        guard !choice.isEmpty else { return }
        var settings = settingsManager.appSettings
        let addsAirPlay = choice.airPlay && !settings.playOnAirPlay
        settings.globalOutputs = choice
        settingsManager.appSettings = settings
        displacedDefault = nil

        let target = outputTarget(for: choice)
        if !target.isEmpty, !systemOutputIsAirPlay, deviceVolumeMonitor.defaultDeviceUID.map({ !target.contains($0) }) ?? true,
           let device = prioritySortedOutputDevices.first(where: { target.contains($0.uid) && !$0.isAirPlay }),
           setDefaultOutputDevice(device.id) {
            // The monitor reports the new system output a moment later, so it is passed on here.
            reconcileAirPlayMirroring(defaultUID: device.uid)
        } else {
            reconcileAirPlayMirroring()
        }
        if addsAirPlay && connects { connectAirPlayIfNeeded() }
    }

    /// Single keeps one output of the current set; Multi brings back the last set, plus what is playing now.
    func setGlobalOutputMode(_ mode: DeviceSelectionMode, visible: [AudioDevice]) {
        guard mode != globalOutputMode else { return }
        let current = globalTickedUIDs()
        switch mode {
        case .single:
            guard let keep = singleOutput(from: current, visible: visible) else { return }
            setGlobalOutputs(choice(from: [keep], keeping: nil, visible: visible, multi: false))
        case .multi:
            var next = choice(from: current, keeping: settingsManager.appSettings.lastMultiOutputs, visible: visible, multi: true)
            if let last = settingsManager.appSettings.lastMultiOutputs {
                next.mac = next.mac || last.mac
                next.airPlay = next.airPlay || (last.airPlay && hasAirPlayOutput)
                next.devices.formUnion(last.devices)
            } else {
                next.mac = next.mac || builtInOutput != nil
                next.airPlay = next.airPlay || hasAirPlayOutput
            }
            setGlobalOutputs(next)
        }
    }

    /// A click on an output in the Devices list: Single plays on it alone, Multi switches it on or off.
    func tapGlobalOutput(_ uid: String, visible: [AudioDevice]) {
        guard globalOutputMode == .multi else {
            setGlobalOutputs(choice(from: [uid], keeping: nil, visible: visible, multi: false))
            return
        }
        let ticked = globalTickedUIDs()
        let next = ticked.contains(uid) ? ticked.subtracting([uid]) : ticked.union([uid])
        guard !next.isEmpty else { return }
        setGlobalOutputs(choice(from: next, keeping: settingsManager.appSettings.globalOutputs, visible: visible, multi: true))
    }

    /// UIDs everything without an own choice plays on now.
    func globalTickedUIDs() -> Set<String> {
        _ = outputLayersRevision
        let target = managedGlobalTarget(defaultUID: deviceVolumeMonitor.defaultDeviceUID)
        guard target.isEmpty else { return target }
        return deviceVolumeMonitor.defaultDeviceUID.map { [$0] } ?? []
    }

    /// The Connect button in the Devices list: everything plays on the speaker once it is connected.
    func connectAirPlayForEverything(_ name: String? = nil) async {
        let settings = settingsManager.appSettings
        if !settings.playOnAirPlay {
            setGlobalOutputs(settings.multiOutput
                ? AppOutputOverride(mac: settings.mirrorAirPlayToBuiltIn, airPlay: true, devices: settings.globalOutputDevices, multi: true)
                : AppOutputOverride(mac: false, airPlay: true, multi: false), connects: false)
        }
        await airPlayConnector.connect(name)
    }

    /// The outputs the volume keys and the on-screen volume control act on: every one that is playing the global sound,
    /// and the partners of those outputs when an app with its own choice plays on several at once. Without the partners
    /// only one speaker of that app would change.
    var volumeKeyDevices: [AudioDevice] {
        let global = globalTickedUIDs()
        var ticked = global
        for app in apps where !settingsManager.isIgnored(app.persistenceIdentifier) && !followsEverything(identifier: app.persistenceIdentifier) {
            let own = tickedOutputUIDs(identifier: app.persistenceIdentifier)
            if own.count > 1, !own.isDisjoint(with: global) { ticked.formUnion(own) }
        }
        let playing = prioritySortedOutputDevices.filter { ticked.contains($0.uid) }
        guard let index = playing.firstIndex(where: { $0.uid == deviceVolumeMonitor.defaultDeviceUID }) else { return playing }
        return [playing[index]] + playing[..<index] + playing[(index + 1)...]
    }

    /// "Bedroom + MacBook Pro Speakers", for the on-screen volume display.
    var volumeKeyDeviceNames: String {
        let names = volumeKeyDevices.map { DeviceDisplayName.title(for: $0) }
        return names.count > 2 ? "\(names[0]) + \(names.count - 1) more" : names.joined(separator: " + ")
    }

    /// The on-screen volume slider: the first output goes to `sliderFraction`, the others move by the same distance.
    /// Returns how the first output is controlled, or nil when there is none.
    @discardableResult
    func setGroupVolume(sliderFraction: Double) -> VolumeControlTier? {
        let devices = volumeKeyDevices
        let leader = devices.first?.id ?? deviceVolumeMonitor.defaultDeviceID
        guard leader.isValid else { return nil }
        let tier = outputVolumeBackend(for: leader)
        let before = sliderPosition(of: leader), wasSilent = isSilent(leader)
        let muted = deviceVolumeMonitor.muteStates[leader] ?? false
        let silent = sliderFraction <= Self.silentSlider
        if muted != silent { deviceVolumeMonitor.setMute(for: leader, to: silent) }
        deviceVolumeMonitor.setVolume(for: leader, to: VolumeMapping.systemGain(forSliderFraction: sliderFraction, tier: tier))
        moveVolume(of: devices.dropFirst().map(\.id), by: sliderFraction - before, wasSilent: wasSilent, isSilent: silent)
        return tier
    }

    /// Moves the other outputs along with the first one. They go silent with it and come back with it. An output that
    /// the user muted on its own stays muted while the first one is audible.
    func moveVolume(of ids: [AudioDeviceID], by delta: Double, wasSilent: Bool, isSilent: Bool, remembers: Bool = true) {
        for id in ids {
            let muted = deviceVolumeMonitor.muteStates[id] ?? false
            if isSilent || wasSilent, muted != isSilent { deviceVolumeMonitor.setMute(for: id, to: isSilent) }
            guard delta != 0 else { continue }
            let next = groupBalance.next(for: id, current: sliderPosition(of: id), delta: delta, remembers: remembers)
            deviceVolumeMonitor.setVolume(for: id, to: VolumeMapping.systemGain(forSliderFraction: next, tier: outputVolumeBackend(for: id)))
        }
    }

    private static let silentSlider = 0.001

    func isSilent(_ id: AudioDeviceID) -> Bool {
        deviceVolumeMonitor.muteStates[id] ?? false || sliderPosition(of: id) <= Self.silentSlider
    }

    func sliderPosition(of id: AudioDeviceID) -> Double {
        VolumeMapping.sliderFraction(forSystemGain: deviceVolumeMonitor.volumes[id] ?? 0, tier: outputVolumeBackend(for: id))
    }

    /// macOS itself (Control Center, Siri, the keys without Accessibility access) only changes the system output, so
    /// everything that plays together with it, or instead of it, is moved here.
    private func followSystemVolume(of id: AudioDeviceID, from old: Float, to new: Float) {
        guard let followers = systemVolumeFollowers(of: id) else { return }
        let tier = outputVolumeBackend(for: id)
        let before = VolumeMapping.sliderFraction(forSystemGain: old, tier: tier)
        let after = VolumeMapping.sliderFraction(forSystemGain: new, tier: tier)
        moveVolume(of: followers, by: after - before, wasSilent: before <= Self.silentSlider, isSilent: after <= Self.silentSlider)
    }

    private func followSystemMute(of id: AudioDeviceID, muted: Bool) {
        for follower in systemVolumeFollowers(of: id) ?? [] { deviceVolumeMonitor.setMute(for: follower, to: muted) }
    }

    private func systemVolumeFollowers(of id: AudioDeviceID) -> [AudioDeviceID]? {
        guard let uid = outputDevices.first(where: { $0.id == id })?.uid, uid == deviceVolumeMonitor.defaultDeviceUID else { return nil }
        return volumeKeyDevices.map(\.id).filter { $0 != id }
    }

    private var systemOutputIsAirPlay: Bool {
        deviceVolumeMonitor.defaultDeviceUID.flatMap { deviceMonitor.device(for: $0) }?.isAirPlay == true
    }

    /// Where the global choice sends audio, or empty when it has nothing to manage and apps follow the system output:
    /// in Single mode without an AirPlay system output, when macOS was switched to an output outside the choice, or when
    /// the choice is just the system output.
    private func managedGlobalTarget(defaultUID: String?) -> Set<String> {
        let settings = settingsManager.appSettings
        var choice = settings.globalOutputs
        guard let defaultUID, deviceMonitor.device(for: defaultUID)?.isAirPlay != true else {
            return outputTarget(for: choice, defaultUID: defaultUID)
        }
        // macOS is about to remove a speaker that is no longer the system output.
        choice.airPlay = false
        let target = outputTarget(for: choice, defaultUID: defaultUID)
        return settings.multiOutput && target.contains(defaultUID) && target.count > 1 ? target : []
    }

    private func singleOutput(from uids: Set<String>, visible: [AudioDevice]) -> String? {
        if let system = deviceVolumeMonitor.defaultDeviceUID, uids.contains(system) { return system }
        let connected = uids.subtracting([Self.offlineAirPlayUID])
        return visible.first { connected.contains($0.uid) }?.uid ?? connected.sorted().first ?? uids.first
    }

    /// Turns ticked UIDs into roles. Outputs of `old` that are not in `visible` (unplugged or hidden) stay chosen, so a
    /// Bluetooth speaker starts playing again by itself when it comes back.
    private func choice(from ticked: Set<String>, keeping old: AppOutputOverride?, visible: [AudioDevice], multi: Bool) -> AppOutputOverride {
        let visibleUIDs = Set(visible.map(\.uid))
        var result = AppOutputOverride(mac: false, airPlay: false, devices: (old?.devices ?? []).subtracting(visibleUIDs), multi: multi)
        if let old {
            if old.mac, !visible.contains(where: { $0.transportType == .builtIn }) { result.mac = true }
            if old.airPlay, !visible.contains(where: \.isAirPlay) { result.airPlay = true }
        }
        let builtInUID = builtInOutput?.uid
        for uid in ticked {
            if uid == builtInUID {
                result.mac = true
            } else if uid == Self.offlineAirPlayUID || deviceMonitor.device(for: uid)?.isAirPlay == true {
                result.airPlay = true
            } else {
                result.devices.insert(uid)
            }
        }
        return result
    }

    /// Stands in for the preferred AirPlay speaker in an app's output list while macOS does not list it.
    static let offlineAirPlayUID = "homewide.airplay-offline"

    /// Per-app choice of outputs; nil goes back to following everything.
    func setOutputOverride(for app: AudioApp, _ override: AppOutputOverride?) {
        setOutputOverride(identifier: app.persistenceIdentifier, override)
    }

    /// Same, by persistence identifier, so it also works for a pinned app that is not running.
    func setOutputOverride(identifier: String, _ override: AppOutputOverride?) {
        settingsManager.setOutputOverride(override, for: identifier)
        reconcileAirPlayMirroring()
        if override?.airPlay == true { connectAirPlayIfNeeded() }
        if BrowserTab.isTab(identifier) { browserTabs.outputsChanged(for: identifier) }
    }

    func outputOverride(for app: AudioApp) -> AppOutputOverride? {
        settingsManager.outputOverride(for: app.persistenceIdentifier)
    }

    /// What the app plays on right now according to the global switches and its own override.
    func effectiveOutputs(for app: AudioApp) -> AppOutputOverride {
        outputOverride(for: app) ?? settingsManager.appSettings.globalOutputs
    }

    // MARK: Output checklist (popup rows and Settings)

    /// `devices` plus a stand-in for the remembered AirPlay speaker when it is not connected.
    func outputChoices(from devices: [AudioDevice]) -> [AudioDevice] {
        guard !hasAirPlayOutput, let speaker = airPlayConnector.preferredSpeaker else { return devices }
        var offline = AudioDevice(
            id: AudioDeviceID(kAudioObjectUnknown), uid: Self.offlineAirPlayUID, name: "\(speaker) (not connected)",
            icon: NSImage(systemSymbolName: "homepod.mini", accessibilityDescription: speaker), supportsAutoEQ: false
        )
        offline.transportType = .airPlay
        return devices + [offline]
    }

    /// True when the app has no output choice of its own.
    func followsEverything(identifier: String) -> Bool {
        settingsManager.outputOverride(for: identifier) == nil
            && (settingsManager.isMirrored(identifier)
                || (settingsManager.isFollowingDefault(for: identifier) && settingsManager.getDeviceSelectionMode(for: identifier) != .multi))
    }

    /// UIDs to show as ticked for an app: its own choice, else a hand-picked route, else what everything plays on.
    func tickedOutputUIDs(identifier: String) -> Set<String> {
        _ = outputLayersRevision
        if let override = settingsManager.outputOverride(for: identifier) {
            var ticked = outputTarget(for: override)
            if override.airPlay, !hasAirPlayOutput { ticked.insert(Self.offlineAirPlayUID) }
            if !ticked.isEmpty { return ticked }
        } else if !followsEverything(identifier: identifier) {
            if settingsManager.getDeviceSelectionMode(for: identifier) == .multi {
                let picked = (settingsManager.getSelectedDeviceUIDs(for: identifier) ?? []).filter { deviceMonitor.device(for: $0) != nil }
                if !picked.isEmpty { return picked }
            } else if let uid = settingsManager.getDeviceRouting(for: identifier), deviceMonitor.device(for: uid) != nil {
                return [uid]
            }
        }
        return globalTickedUIDs()
    }

    /// Saves a checklist change for one app.
    func setTickedOutputs(identifier: String, to ticked: Set<String>, visible: [AudioDevice], mode: DeviceSelectionMode? = nil) {
        guard !ticked.isEmpty else { return }
        let old = mode == .single ? nil : settingsManager.outputOverride(for: identifier)
        var next = choice(from: ticked, keeping: old, visible: visible, multi: true)
        next.multi = mode.map { $0 == .multi } ?? old?.multi
        setOutputOverride(identifier: identifier, next)
    }

    /// The Single/Multi switch of one app: its own, or the global one while it has no choice of its own.
    func outputMode(identifier: String) -> DeviceSelectionMode {
        _ = outputLayersRevision
        if let override = settingsManager.outputOverride(for: identifier) { return override.isMulti ? .multi : .single }
        if followsEverything(identifier: identifier) { return globalOutputMode }
        return settingsManager.getDeviceSelectionMode(for: identifier) ?? .single
    }

    /// Gives the app its own mode, starting from what it plays on now. Single keeps one of those outputs.
    func setOutputMode(identifier: String, to mode: DeviceSelectionMode, visible: [AudioDevice]) {
        // None of the app's own outputs is connected: only the mode changes, or its headphones would be forgotten.
        if var own = settingsManager.outputOverride(for: identifier), !own.airPlay, !own.devices.isEmpty, outputTarget(for: own).isEmpty {
            own.multi = mode == .multi
            if mode == .single, own.devices.count > 1,
               let keep = settingsManager.devicePriorityOrder.first(where: own.devices.contains) ?? own.devices.min() { own.devices = [keep] }
            setOutputOverride(identifier: identifier, own)
            return
        }
        let ticked = tickedOutputUIDs(identifier: identifier)
        switch mode {
        case .single:
            guard let keep = singleOutput(from: ticked, visible: visible) else { return }
            setTickedOutputs(identifier: identifier, to: [keep], visible: visible, mode: .single)
        case .multi:
            setTickedOutputs(identifier: identifier, to: ticked, visible: visible, mode: .multi)
        }
    }

    /// Drops the app's own choice, including a route picked by hand.
    func followEverything(identifier: String) {
        if settingsManager.outputOverride(for: identifier) == nil, !settingsManager.isMirrored(identifier) {
            if let app = apps.first(where: { $0.persistenceIdentifier == identifier }) {
                setDevice(for: app, deviceUID: nil)
            } else {
                settingsManager.setFollowDefault(for: identifier)
                settingsManager.setDeviceSelectionMode(for: identifier, to: .single)
            }
        }
        setOutputOverride(identifier: identifier, nil)
    }

    /// The Mac's own output: headphones in its socket when macOS plays on them, else the speakers.
    private var builtInOutput: AudioDevice? {
        let builtIn = deviceMonitor.outputDevices.filter { $0.transportType == .builtIn }
        return builtIn.first { $0.uid == deviceVolumeMonitor.defaultDeviceUID } ?? builtIn.first
    }

    /// The connected devices an output choice stands for.
    private func outputTarget(for choice: AppOutputOverride, defaultUID: String? = nil) -> Set<String> {
        var target = choice.devices.filter { deviceMonitor.device(for: $0) != nil }
        if choice.mac, let builtIn = builtInOutput { target.insert(builtIn.uid) }
        if choice.airPlay {
            let airPlay = deviceMonitor.outputDevices.filter(\.isAirPlay)
            let currentDefault = defaultUID ?? deviceVolumeMonitor.defaultDeviceUID
            if let device = airPlay.first(where: { $0.uid == currentDefault }) ?? airPlay.first { target.insert(device.uid) }
        }
        return target
    }

    /// The user picked the speaker in Control Center or System Settings, so it must be heard. A connection this app
    /// made for one app or for a set the user already chose does not change the global choice.
    private func adoptAirPlayChosenInMacOS() {
        var settings = settingsManager.appSettings
        guard !airPlayConnector.isBusy, !settings.playOnAirPlay else { return }
        settings.globalOutputs = settings.multiOutput
            ? AppOutputOverride(mac: settings.mirrorAirPlayToBuiltIn, airPlay: true, devices: settings.globalOutputDevices, multi: true)
            : AppOutputOverride(mac: false, airPlay: true, multi: false)
        settingsManager.appSettings = settings
    }

    private func connectAirPlayIfNeeded(asksForAccess: Bool = true) {
        guard !hasAirPlayOutput, !airPlayConnector.isBusy, let speaker = airPlayConnector.preferredSpeaker else { return }
        Task { await airPlayConnector.connect(speaker, asksForAccess: asksForAccess) }
    }

    /// True when the HomePod is wanted: by the global switch or by an app that is running.
    private var airPlayWanted: Bool {
        settingsManager.appSettings.playOnAirPlay
            || apps.contains { settingsManager.outputOverride(for: $0.persistenceIdentifier)?.airPlay == true }
    }

    /// macOS moves the system output to a Bluetooth or USB device the moment it connects, and that drops the AirPlay
    /// speaker. When the speaker goes away within seconds of another output appearing, it is reconnected.
    /// A speaker the user turned off in macOS (nothing else appeared) stays off.
    private func reconnectAirPlayIfDisplaced() {
        airPlayRestoreTask?.cancel()
        airPlayRestoreTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let self, !self.hasAirPlayOutput, self.airPlayWanted,
                  let connected = self.lastOutputConnectTime, Date().timeIntervalSince(connected) < 8 else { return }
            self.logger.info("[OUTPUT] AirPlay speaker was displaced by a newly connected output, reconnecting it")
            self.connectAirPlayIfNeeded(asksForAccess: false)
        }
    }

    /// Reconciles shortly after device or default-output changes, once macOS has settled.
    private func scheduleOutputLayerReconcile() {
        outputLayerReconcileTask?.cancel()
        outputLayerReconcileTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self else { return }
            self.reconcileAirPlayMirroring()
        }
    }

    /// Output layers. Each app plays on the outputs of its own override, or else on those of the global switches.
    /// Apps with an override are moved to its connected outputs at any time; apps that follow the system output are
    /// moved to the global set (see `managedGlobalTarget`). When none of the chosen outputs is
    /// connected, or the choice becomes "follow", they go back to following the system output. Apps the user routed
    /// by hand are never touched, and the speaker stays connected when it is switched off: it just receives nothing.
    func reconcileAirPlayMirroring(defaultUID overrideDefaultUID: String? = nil) {
        let defaultUID = overrideDefaultUID ?? deviceVolumeMonitor.defaultDeviceUID
        let globalTarget = managedGlobalTarget(defaultUID: defaultUID)

        applyingMirror = true
        defer { applyingMirror = false }
        var reverted = false
        for app in apps {
            let id = app.persistenceIdentifier
            guard !settingsManager.isIgnored(id) else { continue }
            let override = settingsManager.outputOverride(for: id)
            let target = override.map { outputTarget(for: $0, defaultUID: defaultUID) } ?? globalTarget

            let mirrored = settingsManager.isMirrored(id)
            let isCandidate = override != nil
                || (!mirrored && settingsManager.isFollowingDefault(for: id) && getDeviceSelectionMode(for: app) == .single)
            if !target.isEmpty, isCandidate || mirrored {
                if mirrored, outputsMatch(app, target) { continue }
                settingsManager.setMirrored(true, for: id)
                followsDefault.remove(app.id)
                if target.count == 1, let only = target.first {
                    volumeState.setDeviceSelectionMode(for: app.id, to: .single, identifier: id)
                    settingsManager.setDeviceRouting(for: id, deviceUID: only)
                    appDeviceRouting[app.id] = only
                } else {
                    volumeState.setSelectedDeviceUIDs(for: app.id, to: target, identifier: id)
                    volumeState.setDeviceSelectionMode(for: app.id, to: .multi, identifier: id)
                }
                Task { await updateTapForCurrentMode(for: app) }
                let names = target.compactMap { deviceMonitor.device(for: $0)?.name }.sorted().joined(separator: " + ")
                logger.info("[OUTPUT] \(app.name, privacy: .public) now plays on \(names, privacy: .public)")
            } else if mirrored {
                settingsManager.setMirrored(false, for: id)
                settingsManager.setFollowDefault(for: id)
                volumeState.setDeviceSelectionMode(for: app.id, to: .single, identifier: id)
                volumeState.setSelectedDeviceUIDs(for: app.id, to: [], identifier: id)
                followsDefault.insert(app.id)
                appDeviceRouting[app.id] = nil
                reverted = true
                logger.info("[OUTPUT] \(app.name, privacy: .public) back to following the system output")
            }
        }
        if reverted, let defaultUID { routeFollowsDefaultApps(to: defaultUID) }
        outputLayersRevision &+= 1
    }

    private func outputsMatch(_ app: AudioApp, _ target: Set<String>) -> Bool {
        if target.count == 1 {
            return getDeviceSelectionMode(for: app) == .single && !followsDefault.contains(app.id)
                && appDeviceRouting[app.id] == target.first
        }
        return getDeviceSelectionMode(for: app) == .multi && getSelectedDeviceUIDs(for: app) == target
    }

    func setDeviceSyncOffset(deviceUID: String, ms: Int) {
        settingsManager.setDeviceSyncOffsetMs(for: deviceUID, to: OutputSyncPlanner.clampOffset(ms))
        scheduleOutputSyncRefresh(force: true)
    }

    /// Resets one device's offset, or every offset when `deviceUID` is nil.
    func resetDeviceSyncOffset(deviceUID: String?) {
        if let deviceUID {
            settingsManager.setDeviceSyncOffsetMs(for: deviceUID, to: 0)
        } else {
            settingsManager.resetDeviceSyncOffsets()
        }
        scheduleOutputSyncRefresh(force: true)
    }

    // MARK: - Speaker timing

    enum SpeakerTimingState: Equatable { case idle, measuring, failed(String) }

    func timingState(for uid: String) -> SpeakerTimingState { speakerTimingStates[uid] ?? .idle }
    var isMeasuringTiming: Bool { speakerTimingStates.values.contains(.measuring) }

    /// Speakers with a delay of their own that play together with another output now.
    var speakersToAlign: [AudioDevice] {
        guard settingsManager.appSettings.alignAirPlayOutputs else { return [] }
        let together = Set(taps.values.filter { $0.currentDeviceUIDs.count > 1 }.flatMap(\.currentDeviceUIDs))
        return outputDevices.filter {
            $0.isAirPlay ? outputSyncPlan.isActive && outputSyncPlan.delayMsByUID.count > 1 && outputSyncPlan.delayMsByUID[$0.uid] != nil
                : Self.hasOwnDelay($0.transportType) && together.contains($0.uid)
        }
    }

    nonisolated static func hasOwnDelay(_ transport: TransportType) -> Bool {
        [.airPlay, .bluetooth, .bluetoothLE, .hdmi, .displayPort].contains(transport)
    }

    /// nil until the timing of this connection was measured or set by ear.
    func timingCorrectionMs(for uid: String) -> Int? { timingCorrections[uid] }

    private var timingCorrections: [String: Int] {
        let settings = settingsManager.appSettings
        var all = settings.outputCorrectionsMs.merging(bluetoothCorrectionsMs) { $1 }
        if let uid = settings.airPlayCorrectionUID { all[uid] = settings.airPlayCorrectionMs }
        return all
    }

    func setTimingCorrection(_ ms: Int, for uid: String) {
        let ms = min(max(ms, -1000), 1000)
        switch deviceMonitor.device(for: uid)?.transportType {
        case .airPlay:
            var settings = settingsManager.appSettings
            settings.airPlayCorrectionUID = uid
            settings.airPlayCorrectionMs = ms
            settingsManager.appSettings = settings
        case .bluetooth, .bluetoothLE: bluetoothCorrectionsMs[uid] = ms
        default: settingsManager.appSettings.outputCorrectionsMs[uid] = ms
        }
        speakerTimingStates[uid] = nil
        scheduleOutputSyncRefresh(force: true)
    }

    /// Plays short sweeps on this speaker and on a wired one, listens with the Mac's microphone and sets its delay.
    func measureTiming(of speaker: AudioDevice) async {
        guard !isMeasuringTiming else { return }
        let uid = speaker.uid
        // The Mac's own speakers are the reference, also when they are not ticked: a wired output has no delay to speak of.
        let wired: [TransportType] = [.builtIn, .usb, .thunderbolt]
        guard let reference = wired.lazy.compactMap({ kind in self.outputDevices.first { $0.transportType == kind && $0.uid != uid } }).first else {
            speakerTimingStates[uid] = .failed("Needs the Mac's speakers or a wired one to compare with. Use − and + instead")
            return
        }
        speakerTimingStates[uid] = .measuring
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            speakerTimingStates[uid] = .failed("Allow the microphone in System Settings, Privacy & Security")
            return
        }
        // A Mac mini or Mac Studio has no microphone of its own; a USB one (a webcam, for example) works as well.
        // Bluetooth microphones are left out: opening one changes the sound and adds its own delay.
        let microphones = deviceMonitor.inputDevices.filter { [.builtIn, .usb].contains($0.id.readTransportType()) }
        guard let microphone = (microphones.first { $0.id.readTransportType() == .builtIn } ?? microphones.first)?.id else {
            speakerTimingStates[uid] = .failed("No built-in or USB microphone found. Use − and + instead")
            return
        }
        let expected = speaker.id.readOutputLatencyMs() - reference.id.readOutputLatencyMs()
        let referenceUID = reference.uid
        let result = await Task.detached(priority: .userInitiated) {
            Result { try SpeakerDelayMeter.measure(referenceUID: referenceUID, airPlayUID: uid, microphone: microphone, expectedMs: expected) }
        }.value
        // Disconnected meanwhile: the number belongs to a connection that is gone.
        guard deviceMonitor.device(for: uid) != nil else {
            speakerTimingStates[uid] = nil
            return
        }
        switch result {
        case .success(let ms):
            logger.info("[SYNC] Measured \(speaker.name, privacy: .public): \(ms) ms later, reported \(expected) ms")
            setTimingCorrection(ms - expected, for: uid)
        case .failure(let error):
            logger.error("[SYNC] Measuring \(speaker.name, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            speakerTimingStates[uid] = .failed(Self.timingMessage(for: error, speaker: speaker.name, reference: reference.name))
        }
    }

    /// Measures every new connection once, as soon as it plays together with another output. One speaker at a time.
    private func measureNewSpeakers() {
        // Unit tests have made-up outputs and must not open the real microphone.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        guard autoMeasureTask == nil, settingsManager.appSettings.autoSyncOutputs, nextSpeakerToMeasure != nil else { return }
        autoMeasureTask = Task { @MainActor [weak self] in
            // The first seconds after a connection are not steady yet.
            try? await Task.sleep(for: .seconds(4))
            while !Task.isCancelled, let self, let speaker = self.nextSpeakerToMeasure {
                self.autoMeasuredUIDs.insert(speaker.uid)
                self.logger.info("[SYNC] New connection, measuring \(speaker.name, privacy: .public)")
                await self.measureTiming(of: speaker)
            }
            self?.autoMeasureTask = nil
        }
    }

    private var nextSpeakerToMeasure: AudioDevice? {
        // Declined before: do not complain about it on every connection.
        guard ![.denied, .restricted].contains(AVCaptureDevice.authorizationStatus(for: .audio)) else { return nil }
        return speakersToAlign.first {
            Self.shouldMeasure(uid: $0.uid, enabled: settingsManager.appSettings.autoSyncOutputs, correction: timingCorrectionMs(for: $0.uid),
                               tried: autoMeasuredUIDs, isHeadphones: [.bluetooth, .bluetoothLE].contains($0.transportType) && bluetoothDeviceMonitor.isWorn(outputUID: $0.uid))
        }
    }

    /// Headphones are left out: the microphone cannot hear them and the test sounds would play right in the ears.
    nonisolated static func shouldMeasure(uid: String, enabled: Bool, correction: Int?, tried: Set<String>, isHeadphones: Bool) -> Bool {
        enabled && correction == nil && !tried.contains(uid) && !isHeadphones
    }

    /// The next connection of this output has a delay of its own.
    private func forgetTiming(of uid: String) {
        bluetoothCorrectionsMs[uid] = nil
        autoMeasuredUIDs.remove(uid)
        speakerTimingStates[uid] = nil
    }

    func syncAirPlay(ms: Int?) {
        let speakers = speakersToAlign
        if let ms, let speaker = speakers.first(where: \.isAirPlay) ?? speakers.first {
            setTimingCorrection(ms, for: speaker.uid)
        } else if ms == nil {
            Task { for speaker in speakers { await measureTiming(of: speaker) } }
        }
    }

    static func timingMessage(for error: Error, speaker: String, reference: String) -> String {
        switch error as? SpeakerDelayMeter.Failure {
        case .notHeard(let isSpeaker): "Couldn't hear \(isSpeaker ? speaker : reference). Turn it up and try again"
        case .unstable: "Too much other sound. Pause it and try again"
        case .noMicrophone: "The microphone didn't start. Try again"
        case .outputUnavailable, nil: "The speakers didn't start. Try again"
        }
    }

    /// Gain of every output without a volume control of its own. Used where it plays together with others: each output
    /// then gets its own copy of the sound, so its slider and mute button work there too.
    private var softwareGains: [String: Float] {
        Dictionary(outputDevices.filter { outputVolumeBackend(for: $0.id) == .software }
            .map { ($0.uid, deviceVolumeMonitor.outputProcessingGain(for: $0.id)) }, uniquingKeysWith: { _, new in new })
    }

    /// At once for a smooth slider; the plan follows for outputs that are rebuilt later.
    private func pushSoftwareGain(of id: AudioDeviceID, uid: String) {
        guard outputVolumeBackend(for: id) == .software else { return }
        let gain = deviceVolumeMonitor.outputProcessingGain(for: id)
        for tap in taps.values where tap.currentDeviceUIDs.count > 1 { tap.setOutputGain(gain, for: uid) }
        scheduleOutputSyncRefresh()
    }

    /// Recomputes the plan (debounced) and pushes it to every tap when it changed.
    /// Identical inputs are skipped unless `force` (device events can change latency without changing inputs).
    private func scheduleOutputSyncRefresh(force: Bool = false) {
        outputSyncCoordinator.latencyCorrectionMs = timingCorrections
        outputSyncCoordinator.softwareGains = softwareGains
        updateOutputSyncUnavailableReason()
        let key = OutputSyncInputKey(
            routed: Set(taps.values.flatMap(\.currentDeviceUIDs)),
            enabled: settingsManager.appSettings.alignAirPlayOutputs,
            offsets: settingsManager.deviceSyncOffsetsMs,
            gains: outputSyncCoordinator.softwareGains
        )
        // A Bluetooth speaker or TV that was not measured yet does not change the plan.
        measureNewSpeakers()
        if !force, key == lastOutputSyncInputs { return }
        lastOutputSyncInputs = key

        outputSyncCoordinator.scheduleRefresh({ [weak self] in
            guard let self else { return (routed: [], enabled: false, offsets: [:]) }
            return (
                routed: Set(self.taps.values.flatMap(\.currentDeviceUIDs)),
                enabled: self.settingsManager.appSettings.alignAirPlayOutputs,
                offsets: self.settingsManager.deviceSyncOffsetsMs
            )
        }, apply: { [weak self] plan in
            await self?.applyOutputSyncPlan(plan)
        })
    }

    private func applyOutputSyncPlan(_ plan: OutputSyncPlan) async {
        outputSyncPlan = plan
        logger.info("[SYNC] Plan active=\(plan.isActive) delays=\(plan.delayMsByUID, privacy: .public)")
        // One tap at a time; a failure in one tap never blocks the others.
        for tap in Array(taps.values) {
            do {
                try await tap.applyOutputSyncPlan(plan)
            } catch {
                logger.error("[SYNC] Failed to apply plan for \(tap.app.name): \(error.localizedDescription)")
            }
        }
        updateOutputSyncUnavailableReason()
        measureNewSpeakers()
    }

    private func updateOutputSyncUnavailableReason() {
        var reason: String?
        let degraded = outputSyncPlan.isActive ? taps.values.filter(\.outputSyncDegraded) : []
        if !degraded.isEmpty {
            let uids = Set(degraded.flatMap(\.currentDeviceUIDs))
            let names = uids.sorted().map { deviceMonitor.device(for: $0)?.name ?? $0 }.joined(separator: ", ")
            reason = "Couldn't align \(names); playing without delay alignment."
        }
        if reason != outputSyncUnavailableReason { outputSyncUnavailableReason = reason }
    }

    // MARK: - Settings Reset

    /// Resets all persisted settings and synchronizes in-memory engine state.
    /// Active taps are kept alive but reverted to defaults (unity volume, unmuted, flat EQ).
    func handleSettingsReset() {
        // 1. Clear persisted state
        settingsManager.resetAllSettings()

        // 2. Clear in-memory routing and tracking state
        appliedPIDs.removeAll()
        appDeviceRouting.removeAll()
        followsDefault.removeAll()

        // 3. Clear cached per-app audio state
        volumeState.resetAll()

        // 4. Refresh output state caches so software-backed devices reset to defaults.
        deviceVolumeMonitor.refreshOutputDeviceStates()

        // 5. Push defaults to all active taps
        for tap in taps.values {
            applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
            tap.updateEQSettings(.flat)
            tap.updateAutoEQProfile(nil)
            tap.updateLoudnessCompensation(volume: effectiveLoudnessVolume(for: tap), enabled: false)
        }

        // 6. Re-apply from clean settings (re-establishes routing to system default)
        applyPersistedSettings()

        logger.info("Settings reset: engine state synchronized")
    }

    func setVolume(for app: AudioApp, to volume: Float) {
        volumeState.setVolume(for: app.id, to: volume, identifier: app.persistenceIdentifier)
        if let deviceUID = appDeviceRouting[app.id] {
            ensureTapExists(for: app, deviceUID: deviceUID)
        }
        if let tap = taps[app.id] {
            tap.volume = effectiveVolume(for: app.id, deviceUIDs: tap.currentDeviceUIDs)
            if settingsManager.appSettings.loudnessCompensationEnabled {
                tap.updateLoudnessCompensation(
                    volume: effectiveLoudnessVolume(for: tap),
                    enabled: true
                )
            }
        }
    }

    func getVolume(for app: AudioApp) -> Float {
        volumeState.getVolume(for: app.id)
    }

    // MARK: - Boost

    func setBoost(for app: AudioApp, to boost: BoostLevel) {
        volumeState.setBoost(for: app.id, to: boost, identifier: app.persistenceIdentifier)
        if let tap = taps[app.id] {
            tap.volume = effectiveVolume(for: app.id, deviceUIDs: tap.currentDeviceUIDs)
        }
    }

    func getBoost(for app: AudioApp) -> BoostLevel {
        volumeState.getBoost(for: app.id)
    }

    /// Effective gain for ProcessTapController: app volume × boost, plus optional
    /// single-device software output gain for software-backed devices.
    /// Single-device-routed apps on `.software`-backed devices always receive the
    /// device's software gain; multi-destination routing keeps `appGain` alone
    /// because per-device software gain has no unambiguous meaning across fan-out.
    /// Outputs an app is moving to right now.
    private var nextOutputs: [pid_t: [String]] = [:]

    /// Moves an app to other outputs without a loud moment: an output without a volume control of its own would play at
    /// full volume until the app's own volume is lowered, so that comes first.
    private func move(_ tap: any ProcessTapControlling, to uids: [String], _ switchOutputs: () async throws -> Void) async throws {
        let pid = tap.app.id
        nextOutputs[pid] = uids
        tap.volume = effectiveVolume(for: pid, deviceUIDs: tap.currentDeviceUIDs)
        defer { if nextOutputs[pid] == uids { nextOutputs[pid] = nil } }
        do {
            try await switchOutputs()
        } catch {
            if nextOutputs[pid] == uids { nextOutputs[pid] = nil }
            tap.volume = effectiveVolume(for: pid, deviceUIDs: tap.currentDeviceUIDs)
            throw error
        }
    }

    /// While an app moves, the lower of the volumes for its old and its new outputs.
    private func effectiveVolume(for pid: pid_t, deviceUIDs: [String]? = nil) -> Float {
        let now = volume(for: pid, on: deviceUIDs)
        return nextOutputs[pid].map { min(now, volume(for: pid, on: $0)) } ?? now
    }

    private func volume(for pid: pid_t, on deviceUIDs: [String]?) -> Float {
        let appGain = volumeState.getVolume(for: pid) * volumeState.getBoost(for: pid).rawValue

        guard let resolvedUIDs = deviceUIDs, resolvedUIDs.count == 1,
              let primaryUID = resolvedUIDs.first,
              let device = deviceMonitor.device(for: primaryUID),
              outputVolumeBackend(for: device.id) == .software else {
            return appGain
        }

        return appGain * deviceVolumeMonitor.outputProcessingGain(for: device.id)
    }

    /// Estimated listening level for loudness compensation: device volume × per-app slider.
    /// Does not include boost (intentional amplification beyond reference).
    /// The compensator's phon estimation clamps to [0,1] so values > 1 are treated as reference.
    private func effectiveLoudnessVolume(for tap: any ProcessTapControlling) -> Float {
        tap.currentDeviceVolume * volumeState.getVolume(for: tap.app.id)
    }

    private func applyTapOutputState(to tap: any ProcessTapControlling, for pid: pid_t, deviceUIDs: [String]? = nil) {
        // Called after every switch/creation: the routed device set may have changed.
        defer { scheduleOutputSyncRefresh() }
        let resolvedUIDs = deviceUIDs ?? tap.currentDeviceUIDs
        tap.volume = effectiveVolume(for: pid, deviceUIDs: resolvedUIDs)
        tap.isMuted = volumeState.getMute(for: pid)

        if let primaryUID = resolvedUIDs.first,
           let device = deviceMonitor.device(for: primaryUID) {
            tap.currentDeviceVolume = deviceVolumeMonitor.volumes[device.id] ?? 1.0
            tap.isDeviceMuted = deviceVolumeMonitor.muteStates[device.id] ?? false
        } else {
            tap.currentDeviceVolume = 1.0
            tap.isDeviceMuted = false
        }
    }

    private func refreshAllTapOutputStates() {
        for tap in taps.values {
            applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: tap.currentDeviceUIDs)
        }
    }

    func toggleMute(for app: AudioApp) {
        let current = volumeState.getMute(for: app.id)
        setMute(for: app, to: !current)
    }

    func currentVolume(for app: AudioApp) -> Float {
        volumeState.getVolume(for: app.id)
    }

    func isMuted(for app: AudioApp) -> Bool {
        volumeState.getMute(for: app.id)
    }

    func isAudibleNow(bundleID: String) -> Bool {
        guard let app = apps.first(where: { $0.bundleID == bundleID }) else {
            return false
        }
        return app.processObjectIDs.contains { $0.readProcessIsRunning() }
    }

    func setMute(for app: AudioApp, to muted: Bool) {
        volumeState.setMute(for: app.id, to: muted, identifier: app.persistenceIdentifier)
        taps[app.id]?.isMuted = muted
    }

    func getMute(for app: AudioApp) -> Bool {
        volumeState.getMute(for: app.id)
    }

    /// Update EQ settings for an app
    func setEQSettings(_ settings: EQSettings, for app: AudioApp) {
        guard let tap = taps[app.id] else { return }
        tap.updateEQSettings(settings)
        settingsManager.setEQSettings(settings, for: app.persistenceIdentifier)
    }

    /// Get EQ settings for an app
    func getEQSettings(for app: AudioApp) -> EQSettings {
        return settingsManager.getEQSettings(for: app.persistenceIdentifier)
    }

    // MARK: - Per-Device AutoEQ

    func getAutoEQProfile(for deviceUID: String) -> AutoEQProfile? {
        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return nil }
        return autoEQProfileManager.profile(for: selection.profileID)
    }

    func setAutoEQProfile(for deviceUID: String, profileID: String?) {
        if let profileID {
            settingsManager.setAutoEQSelection(for: deviceUID, to: AutoEQSelection(profileID: profileID, isEnabled: true))
        } else {
            settingsManager.setAutoEQSelection(for: deviceUID, to: nil)
        }
        applyAutoEQToTaps(for: deviceUID)
    }

    func setAutoEQEnabled(for deviceUID: String, enabled: Bool) {
        guard var selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return }
        selection.isEnabled = enabled
        settingsManager.setAutoEQSelection(for: deviceUID, to: selection)
        applyAutoEQToTaps(for: deviceUID)
    }

    func getAutoEQSelection(for deviceUID: String) -> AutoEQSelection? {
        settingsManager.getAutoEQSelection(for: deviceUID)
    }

    var autoEQPreampEnabled: Bool {
        settingsManager.autoEQPreampEnabled
    }

    func setAutoEQPreampEnabled(_ enabled: Bool) {
        settingsManager.autoEQPreampEnabled = enabled
        for tap in taps.values {
            tap.setAutoEQPreampEnabled(enabled)
        }
    }

    func setLoudnessCompensationEnabled(_ enabled: Bool) {
        for tap in taps.values {
            tap.updateLoudnessCompensation(volume: effectiveLoudnessVolume(for: tap), enabled: enabled)
        }
    }

    func setLoudnessEqualizationEnabled(_ enabled: Bool) {
        var settings = LoudnessEqualizerSettings()
        settings.enabled = enabled
        for tap in taps.values {
            tap.updateLoudnessEqualization(settings)
        }
    }

    /// Apply AutoEQ profile to all taps currently routed to the given device.
    private func applyAutoEQToTaps(for deviceUID: String) {
        for tap in taps.values {
            guard tap.currentDeviceUID == deviceUID else { continue }
            applyAutoEQToTap(tap)
        }
    }

    /// Synchronous in-memory AutoEQ profile lookup. nil = not yet cached.
    private func autoEQProfileForActivation(deviceUID: String) -> AutoEQProfile? {
        guard let device = deviceMonitor.device(for: deviceUID), device.supportsAutoEQ else { return nil }
        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID), selection.isEnabled else { return nil }
        return autoEQProfileManager.profile(for: selection.profileID)
    }

    private func tapInitialState(forApp app: AudioApp, primaryDeviceUID: String, deviceVolume: Float) -> TapInitialState {
        var loudnessEqSettings = LoudnessEqualizerSettings()
        loudnessEqSettings.enabled = settingsManager.appSettings.loudnessEqualizationEnabled
        return TapInitialState(
            eqSettings: settingsManager.getEQSettings(for: app.persistenceIdentifier),
            autoEQProfile: autoEQProfileForActivation(deviceUID: primaryDeviceUID),
            autoEQPreampEnabled: settingsManager.autoEQPreampEnabled,
            loudnessVolume: deviceVolume * volumeState.getVolume(for: app.id),
            loudnessCompensationEnabled: settingsManager.appSettings.loudnessCompensationEnabled,
            loudnessEqualizerSettings: loudnessEqSettings,
            outputSyncPlan: outputSyncCoordinator.currentPlan
        )
    }

    /// Skips AutoEQ entirely for devices that don't support it (speakers, HDMI, etc.).
    /// If the profile isn't loaded yet, triggers an async fetch and applies when ready.
    private func applyAutoEQToTap(_ tap: any ProcessTapControlling) {
        guard let deviceUID = tap.currentDeviceUID else { return }

        // Skip AutoEQ for non-headphone devices (or if device not found in monitor)
        guard let device = deviceMonitor.device(for: deviceUID) else {
            logger.debug("AutoEQ skip for \(tap.app.name): device \(deviceUID) not found in monitor")
            return
        }
        guard device.supportsAutoEQ else {
            tap.updateAutoEQProfile(nil)
            logger.debug("AutoEQ skip for \(tap.app.name): \(device.name) doesn't support AutoEQ")
            return
        }

        guard let selection = settingsManager.getAutoEQSelection(for: deviceUID),
              selection.isEnabled else {
            tap.updateAutoEQProfile(nil)
            logger.debug("AutoEQ skip for \(tap.app.name): no selection or disabled for \(device.name)")
            return
        }

        // Try in-memory first (instant)
        if let profile = autoEQProfileManager.profile(for: selection.profileID) {
            tap.updateAutoEQProfile(profile)
            return
        }

        // Profile not loaded yet — fetch asynchronously
        tap.updateAutoEQProfile(nil)
        Task { @MainActor in
            guard let profile = await autoEQProfileManager.resolveProfile(for: selection.profileID) else { return }
            // Verify tap still exists and is still routed to the same device
            guard tap.currentDeviceUID == deviceUID else { return }
            guard let latestSelection = settingsManager.getAutoEQSelection(for: deviceUID),
                  latestSelection.profileID == selection.profileID,
                  latestSelection.isEnabled else { return }
            tap.updateAutoEQProfile(profile)
        }
    }

    /// Sets the system default output device, routes followsDefault apps, and registers
    /// an echo so the resulting CoreAudio callback is consumed rather than treated as
    /// an external change.
    /// UI code should call this instead of `deviceVolumeMonitor.setDefaultDevice` directly.
    @discardableResult
    func setDefaultOutputDevice(_ deviceID: AudioDeviceID) -> Bool {
        guard deviceVolumeMonitor.setDefaultDevice(deviceID) else { return false }
        if let uid = deviceMonitor.outputDevices.first(where: { $0.id == deviceID })?.uid {
            outputEchoTracker.increment(uid)
            lastConfirmedDefaultUID = uid
            displacedDefault = nil
            routeFollowsDefaultApps(to: uid)
        }
        return true
    }

    /// A route picked by hand replaces the app's output choice; otherwise the next reconcile would undo it.
    private func endOutputLayerControl(of app: AudioApp) {
        guard !applyingMirror else { return }
        settingsManager.setMirrored(false, for: app.persistenceIdentifier)
        settingsManager.setOutputOverride(nil, for: app.persistenceIdentifier)
        outputLayersRevision &+= 1
    }

    /// Sets the output device for an app.
    /// - Parameters:
    ///   - app: The app to route
    ///   - deviceUID: The device UID to route to, or nil to follow system default
    func setDevice(for app: AudioApp, deviceUID: String?) {
        endOutputLayerControl(of: app)
        // One device means one device: leave multi mode, or the app would keep playing on its old set.
        let wasMulti = volumeState.getDeviceSelectionMode(for: app.id) == .multi
        if wasMulti {
            volumeState.setDeviceSelectionMode(for: app.id, to: .single, identifier: app.persistenceIdentifier)
        }
        if let deviceUID = deviceUID {
            // Explicit device selection - stop following default
            followsDefault.remove(app.id)
            // Defensive: re-persist routing even if in-memory state matches,
            // to guard against settings file corruption or incomplete prior writes
            settingsManager.setDeviceRouting(for: app.persistenceIdentifier, deviceUID: deviceUID)

            // If transitioning from follows-default to explicit and tap has a stream-specific
            // source, refresh to mixdown so it won't go stale when the default changes later.
            if let tap = taps[app.id], tap.tapSourceDeviceUID != nil {
                Task {
                    do {
                        try await tap.refreshTapSource(nil)
                        self.applyTapOutputState(to: tap, for: app.id)
                    } catch {
                        self.logger.error("Failed to refresh tap source for \(app.name): \(error)")
                    }
                }
            }

            guard wasMulti || appDeviceRouting[app.id] != deviceUID else { return }
            appDeviceRouting[app.id] = deviceUID
        } else {
            // "System Audio" selected - follow default
            followsDefault.insert(app.id)
            settingsManager.setFollowDefault(for: app.persistenceIdentifier)

            // Route to current default (if available)
            guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                // No default available yet - routing will happen when default becomes available
                // via handleDefaultDeviceChanged callback
                logger.warning("No default device available for \(app.name), will route when available")
                return
            }
            guard wasMulti || appDeviceRouting[app.id] != defaultUID else { return }
            appDeviceRouting[app.id] = defaultUID
        }

        // Switch tap if needed
        guard let targetUID = appDeviceRouting[app.id] else { return }
        let preferredTapSourceUID = preferredTapSourceDeviceUID(forOutputUIDs: [targetUID], isFollowsDefault: followsDefault.contains(app.id))
        if let tap = taps[app.id] {
            Task {
                do {
                    try await self.move(tap, to: [targetUID]) { try await tap.switchDevice(to: targetUID, preferredTapSourceDeviceUID: preferredTapSourceUID) }
                    self.applyTapOutputState(to: tap, for: app.id, deviceUIDs: [targetUID])
                    self.applyAutoEQToTap(tap)
                    self.logger.debug("Switched \(app.name) to device: \(targetUID)")
                } catch {
                    self.logger.error("Failed to switch device for \(app.name): \(error.localizedDescription)")
                }
            }
        } else {
            ensureTapExists(for: app, deviceUID: targetUID)
        }
    }

    func getDeviceUID(for app: AudioApp) -> String? {
        appDeviceRouting[app.id]
    }

    /// Returns true if the app follows system default device
    func isFollowingDefault(for app: AudioApp) -> Bool {
        followsDefault.contains(app.id)
    }

    // MARK: - Multi-Device Selection

    /// Gets the device selection mode for an app
    func getDeviceSelectionMode(for app: AudioApp) -> DeviceSelectionMode {
        volumeState.getDeviceSelectionMode(for: app.id)
    }

    /// Sets the device selection mode for an app.
    /// Triggers tap reconfiguration when mode changes.
    func setDeviceSelectionMode(for app: AudioApp, to mode: DeviceSelectionMode) {
        endOutputLayerControl(of: app)
        let previousMode = volumeState.getDeviceSelectionMode(for: app.id)
        volumeState.setDeviceSelectionMode(for: app.id, to: mode, identifier: app.persistenceIdentifier)

        guard previousMode != mode else { return }

        Task {
            await updateTapForCurrentMode(for: app)
        }
    }

    /// Gets the selected device UIDs for multi-mode
    func getSelectedDeviceUIDs(for app: AudioApp) -> Set<String> {
        volumeState.getSelectedDeviceUIDs(for: app.id)
    }

    /// Sets the selected device UIDs for multi-mode.
    /// Triggers tap reconfiguration when in multi mode.
    func setSelectedDeviceUIDs(for app: AudioApp, to uids: Set<String>) {
        endOutputLayerControl(of: app)
        let previousUIDs = volumeState.getSelectedDeviceUIDs(for: app.id)
        volumeState.setSelectedDeviceUIDs(for: app.id, to: uids, identifier: app.persistenceIdentifier)

        guard previousUIDs != uids,
              getDeviceSelectionMode(for: app) == .multi else { return }

        Task {
            await updateTapForCurrentMode(for: app)
        }
    }

    /// Updates tap configuration based on current mode and selected devices.
    /// One update per app at a time: a request during a running one makes it check again at the end, so quick
    /// changes never rebuild the same tap concurrently and the last choice wins.
    private func updateTapForCurrentMode(for app: AudioApp) async {
        await withExclusiveTapUpdate(for: app) { await self.moveTapToCurrentOutputs(for: app) }
    }

    private func withExclusiveTapUpdate(for app: AudioApp, _ operation: () async -> Void) async {
        guard tapUpdateRunning.insert(app.id).inserted else {
            tapUpdateQueued.insert(app.id)
            return
        }
        await operation()
        while tapUpdateQueued.remove(app.id) != nil {
            await moveTapToCurrentOutputs(for: app)
        }
        tapUpdateRunning.remove(app.id)
    }

    private func moveTapToCurrentOutputs(for app: AudioApp) async {
        if appsOnCall.contains(app.id) {
            if let tap = taps.removeValue(forKey: app.id) {
                await tap.invalidateAsync()
                scheduleOutputSyncRefresh()
            }
            return
        }
        let mode = getDeviceSelectionMode(for: app)

        let deviceUIDs: [String]
        switch mode {
        case .single:
            if isFollowingDefault(for: app), let defaultUID = deviceVolumeMonitor.defaultDeviceUID {
                deviceUIDs = [defaultUID]
            } else if let deviceUID = appDeviceRouting[app.id] {
                deviceUIDs = [deviceUID]
            } else if let defaultUID = deviceVolumeMonitor.defaultDeviceUID {
                deviceUIDs = [defaultUID]
            } else {
                logger.warning("No device available for \(app.name) in single mode")
                return
            }

        case .multi:
            let selectedUIDs = getSelectedDeviceUIDs(for: app).sorted()
            if selectedUIDs.isEmpty {
                return
            }
            deviceUIDs = selectedUIDs
        }

        // Update or create tap with the device set
        if let tap = taps[app.id] {
            // Tap exists - update devices
            if tap.currentDeviceUIDs != deviceUIDs {
                do {
                    let preferredTapSourceUID = preferredTapSourceDeviceUID(forOutputUIDs: deviceUIDs, isFollowsDefault: followsDefault.contains(app.id))
                    try await move(tap, to: deviceUIDs) { try await tap.updateDevices(to: deviceUIDs, preferredTapSourceDeviceUID: preferredTapSourceUID) }
                    applyTapOutputState(to: tap, for: app.id, deviceUIDs: deviceUIDs)
                    applyAutoEQToTap(tap)
                    logger.debug("Updated \(app.name) to \(deviceUIDs.count) device(s)")
                } catch {
                    logger.error("Failed to update devices for \(app.name): \(error.localizedDescription)")
                    // A failed move leaves a dead tap and the app would play around it. Start over on the wanted outputs.
                    taps.removeValue(forKey: app.id)
                    await tap.invalidateAsync()
                    ensureTapWithDevices(for: apps.first { $0.id == app.id } ?? app, deviceUIDs: deviceUIDs)
                }
            }
        } else {
            // No tap exists - create one
            ensureTapWithDevices(for: app, deviceUIDs: deviceUIDs)
        }
    }

    /// Creates a tap with the specified device UIDs
    private func ensureTapWithDevices(for app: AudioApp, deviceUIDs: [String]) {
        guard !deviceUIDs.isEmpty else { return }
        guard taps[app.id] == nil, !appsOnCall.contains(app.id) else { return }
        guard permission.status == .authorized else { return }

        let preferredTapSourceUID = preferredTapSourceDeviceUID(forOutputUIDs: deviceUIDs, isFollowsDefault: followsDefault.contains(app.id))
        do {
            let tap = try tapFactory(app, deviceUIDs, preferredTapSourceUID)
            applyTapOutputState(to: tap, for: app.id, deviceUIDs: deviceUIDs)

            let initial = tapInitialState(
                forApp: app,
                primaryDeviceUID: deviceUIDs[0],
                deviceVolume: tap.currentDeviceVolume
            )
            try tap.activate(initial: initial)
            taps[app.id] = tap
            scheduleOutputSyncRefresh()

            // Catalog AutoEQ may not have been cached yet — kick off async resolve.
            if initial.autoEQProfile == nil {
                applyAutoEQToTap(tap)
            }

            logger.debug("Created tap for \(app.name) on \(deviceUIDs.count) device(s)")
        } catch {
            logger.error("Failed to create tap for \(app.name): \(error.localizedDescription)")
        }
    }

    /// Lets go of an app while it is on a call, and takes it back shortly after. Calls restart their sound when a
    /// device changes, so a short gap is not the end.
    private func updateCalls() {
        for app in apps where app.isOnCall {
            callEndTasks.removeValue(forKey: app.id)?.cancel()
            guard appsOnCall.insert(app.id).inserted else { continue }
            logger.info("[CALL] \(app.name, privacy: .public) is on a call, its sound is left alone")
            Task { await updateTapForCurrentMode(for: app) }
        }
        for pid in appsOnCall where callEndTasks[pid] == nil && apps.first(where: { $0.id == pid })?.isOnCall != true {
            callEndTasks[pid] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }
                self.callEndTasks.removeValue(forKey: pid)
                self.appsOnCall.remove(pid)
                self.appliedPIDs.remove(pid)
                self.logger.info("[CALL] Call of PID \(pid) ended")
                self.applyPersistedSettings()
            }
        }
    }

    func applyPersistedSettings() {
        guard permission.status == .authorized else { return }
        updateCalls()
        reconcileAirPlayMirroring()

        // Warm the AutoEQ cache for every (app, device) selection so that subsequent
        // tap activations can apply correction synchronously inside activate(initial:)
        // instead of falling back to the async resolve path. Imported profiles are
        // already loaded by AutoEQProfileManager.init.
        let selectedProfileIDs: Set<String> = Set(apps.compactMap { app -> String? in
            let deviceUID = appDeviceRouting[app.id] ?? deviceVolumeMonitor.defaultDeviceUID
            guard let deviceUID, let selection = settingsManager.getAutoEQSelection(for: deviceUID) else { return nil }
            return selection.isEnabled ? selection.profileID : nil
        })
        let manager = autoEQProfileManager
        Task { @MainActor in
            for id in selectedProfileIDs where manager.profile(for: id) == nil {
                _ = await manager.resolveProfile(for: id)
            }
        }

        for app in apps {
            guard !appliedPIDs.contains(app.id) else { continue }
            guard !settingsManager.isIgnored(app.persistenceIdentifier) else { continue }

            // Load saved device selection mode (single vs multi)
            let savedMode = volumeState.loadSavedDeviceSelectionMode(for: app.id, identifier: app.persistenceIdentifier)
            let mode = savedMode ?? .single

            // Load saved volume, mute, and boost state
            let savedVolume = volumeState.loadSavedVolume(for: app.id, identifier: app.persistenceIdentifier)
            let savedMute = volumeState.loadSavedMute(for: app.id, identifier: app.persistenceIdentifier)
            _ = volumeState.loadSavedBoost(for: app.id, identifier: app.persistenceIdentifier)

            // Handle multi-device mode
            if mode == .multi {
                if let savedUIDs = volumeState.loadSavedSelectedDeviceUIDs(for: app.id, identifier: app.persistenceIdentifier),
                   !savedUIDs.isEmpty {
                    // Filter to currently available devices, maintaining deterministic order
                    let availableUIDs = savedUIDs.filter { deviceMonitor.device(for: $0) != nil }
                        .sorted()  // Deterministic ordering
                    if !availableUIDs.isEmpty {
                        logger.debug("Restoring multi-device mode for \(app.name) with \(availableUIDs.count) device(s)")
                        ensureTapWithDevices(for: app, deviceUIDs: availableUIDs)
                        // Its row needs an output even though there is no tap.
                        if appsOnCall.contains(app.id) { appDeviceRouting[app.id] = availableUIDs[0] }

                        // Mark as applied if tap created successfully
                        guard taps[app.id] != nil else { continue }
                        // Set primary device routing so the UI row renders
                        appDeviceRouting[app.id] = availableUIDs[0]
                        appliedPIDs.insert(app.id)

                        // Apply volume (with boost) and mute
                        if savedVolume != nil {
                            if let tap = taps[app.id] {
                                applyTapOutputState(to: tap, for: app.id, deviceUIDs: availableUIDs)
                            }
                        }
                        if let muted = savedMute, muted {
                            taps[app.id]?.isMuted = true
                        }
                        continue  // Skip single-device path
                    }
                    // All saved devices unavailable - fall through to single-device mode
                    logger.debug("All multi-mode devices unavailable for \(app.name), falling back to single mode")
                }
            }

            // Single-device mode (or multi-mode fallback)
            let deviceUID: String
            if settingsManager.isFollowingDefault(for: app.persistenceIdentifier) {
                // App follows system default (new app or explicitly set to follow)
                followsDefault.insert(app.id)
                guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                    logger.warning("No default device available for \(app.name), deferring setup")
                    continue
                }
                deviceUID = defaultUID
                logger.debug("App \(app.name) follows system default: \(deviceUID)")
            } else if let savedDeviceUID = settingsManager.getDeviceRouting(for: app.persistenceIdentifier),
                      deviceMonitor.device(for: savedDeviceUID) != nil {
                // Explicit device routing exists and device is available
                deviceUID = savedDeviceUID
                logger.debug("Applying saved device routing to \(app.name): \(deviceUID)")
            } else {
                // Saved device temporarily unavailable: fall back to system default for now
                // Don't persist - keep original device preference for when it reconnects
                followsDefault.insert(app.id)
                guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else {
                    logger.warning("No default device for \(app.name), deferring setup")
                    continue
                }
                deviceUID = defaultUID
                logger.debug("App \(app.name) device temporarily unavailable, using default: \(deviceUID)")
            }
            appDeviceRouting[app.id] = deviceUID

            // If a tap already exists but is on the wrong device (e.g., app reappeared
            // after the default changed while it was absent), switch it.
            if let existingTap = taps[app.id], existingTap.currentDeviceUIDs != [deviceUID] {
                let preferredSource = preferredTapSourceDeviceUID(forOutputUIDs: [deviceUID], isFollowsDefault: followsDefault.contains(app.id))
                Task {
                    do {
                        try await self.move(existingTap, to: [deviceUID]) { try await existingTap.switchDevice(to: deviceUID, preferredTapSourceDeviceUID: preferredSource) }
                        self.applyTapOutputState(to: existingTap, for: app.id, deviceUIDs: [deviceUID])
                        self.applyAutoEQToTap(existingTap)
                    } catch {
                        self.logger.error("Failed to re-route \(app.name) to \(deviceUID): \(error.localizedDescription)")
                    }
                }
                appliedPIDs.insert(app.id)
                continue
            }

            // Always create tap for audio apps (always-on strategy)
            ensureTapExists(for: app, deviceUID: deviceUID)

            // Only mark as applied if tap was successfully created
            // This allows retry on next applyPersistedSettings() call if tap failed
            guard taps[app.id] != nil else { continue }
            appliedPIDs.insert(app.id)

            if savedVolume != nil {
                let effective = effectiveVolume(for: app.id, deviceUIDs: [deviceUID])
                let displayPercent = Int(effective * 100)
                logger.debug("Applying saved volume \(displayPercent)% (with boost) to \(app.name)")
                taps[app.id]?.volume = effective
            }

            if let muted = savedMute, muted {
                logger.debug("Applying saved mute state to \(app.name)")
                taps[app.id]?.isMuted = true
            }
        }
    }

    private func ensureTapExists(for app: AudioApp, deviceUID: String) {
        guard taps[app.id] == nil, !appsOnCall.contains(app.id) else { return }
        guard permission.status == .authorized else { return }

        let preferredTapSourceUID = preferredTapSourceDeviceUID(forOutputUIDs: [deviceUID], isFollowsDefault: followsDefault.contains(app.id))
        do {
            let tap = try tapFactory(app, [deviceUID], preferredTapSourceUID)
            applyTapOutputState(to: tap, for: app.id, deviceUIDs: [deviceUID])

            let initial = tapInitialState(
                forApp: app,
                primaryDeviceUID: deviceUID,
                deviceVolume: tap.currentDeviceVolume
            )
            try tap.activate(initial: initial)
            taps[app.id] = tap
            scheduleOutputSyncRefresh()

            // Catalog AutoEQ may not have been cached yet — kick off async resolve.
            // Imported profiles always hit the synchronous path above.
            if initial.autoEQProfile == nil {
                applyAutoEQToTap(tap)
            }

            logger.debug("Created tap for \(app.name)")
        } catch {
            logger.error("Failed to create tap for \(app.name): \(error.localizedDescription)")
        }
    }

    /// Restores the default to `lastConfirmedDefaultUID` (what the user/FineTune intended).
    /// Falls back to highest-priority device if the confirmed device is gone.
    private func restoreConfirmedDefault() {
        if let restoreUID = lastConfirmedDefaultUID,
           let device = deviceMonitor.device(for: restoreUID),
           isAliveCheck(device.id) {
            if deviceVolumeMonitor.defaultDeviceUID != restoreUID {
                if deviceVolumeMonitor.setDefaultDevice(device.id) {
                    outputEchoTracker.increment(restoreUID)
                    logger.info("Restored default → \(device.name)")
                }
            }
            routeFollowsDefaultApps(to: restoreUID)
        } else {
            reEvaluateOutputDefault()
        }
    }

    /// Ensures system default matches highest-priority alive connected device.
    /// Routes followsDefault apps and switches their taps if default changes.
    /// Returns the resolved target UID.
    @discardableResult
    private func reEvaluateOutputDefault(excluding: String? = nil) -> String? {
        guard let target = Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            excluding: excluding,
            isAlive: isAliveCheck
        ) else { return nil }

        let currentDefault = deviceVolumeMonitor.defaultDeviceUID
        if target.uid != currentDefault {
            if deviceVolumeMonitor.setDefaultDevice(target.id) {
                outputEchoTracker.increment(target.uid)
                logger.info("System default → \(target.name)")
            }
        }

        lastConfirmedDefaultUID = target.uid
        routeFollowsDefaultApps(to: target.uid)
        return target.uid
    }

    /// Ensures system default input matches highest-priority alive connected input device.
    /// Returns the resolved target UID.
    @discardableResult
    private func reEvaluateInputDefault(excluding: String? = nil) -> String? {
        guard let target = Self.resolveHighestPriority(
            priorityOrder: settingsManager.inputDevicePriorityOrder,
            connectedDevices: inputDevices,
            excluding: excluding,
            isAlive: isAliveCheck
        ) else { return nil }

        if target.uid != deviceVolumeMonitor.defaultInputDeviceUID {
            if deviceVolumeMonitor.setDefaultInputDevice(target.id) {
                inputEchoTracker.increment(target.uid)
                logger.info("Default input → \(target.name)")
            }
        }
        return target.uid
    }

    /// Routes all followsDefault apps to the given device UID and switches their taps.
    /// Early-exits if all apps are already routed to the target (avoids unnecessary tap switches).
    private func routeFollowsDefaultApps(to targetUID: String) {
        guard !followsDefault.allSatisfy({ appDeviceRouting[$0] == targetUID }) else { return }

        for pid in followsDefault {
            appDeviceRouting[pid] = targetUID
        }

        var tapsToSwitch: [(app: AudioApp, tap: any ProcessTapControlling)] = []
        for app in apps {
            guard followsDefault.contains(app.id), let tap = taps[app.id] else { continue }
            tapsToSwitch.append((app, tap))
        }
        guard !tapsToSwitch.isEmpty else { return }

        Task {
            for (app, tap) in tapsToSwitch {
                do {
                    let preferredTapSourceUID = self.preferredTapSourceDeviceUID(forOutputUIDs: [targetUID], isFollowsDefault: true)
                    try await self.move(tap, to: [targetUID]) { try await tap.switchDevice(to: targetUID, preferredTapSourceDeviceUID: preferredTapSourceUID) }
                    self.applyTapOutputState(to: tap, for: app.id, deviceUIDs: [targetUID])
                    self.applyAutoEQToTap(tap)
                } catch {
                    self.logger.error("Failed to switch \(app.name) to \(targetUID): \(error.localizedDescription)")
                }
            }
        }
    }

    /// Called when device disappears - updates routing and switches taps immediately
    private func handleDeviceDisconnected(_ deviceUID: String, name deviceName: String) {
        // Clean up alive watcher — use UID lookup since device is already removed from monitor
        removeAliveWatcher(forUID: deviceUID)
        forgetTiming(of: deviceUID)

        // If we were waiting for macOS to auto-switch to this device, cancel — it's gone
        if case .pendingAutoSwitch(let uid, let task) = outputPriorityState, uid == deviceUID {
            task.cancel()
            outputPriorityState = .stable
        }

        // Snapshot before async callbacks can update it
        let wasDefaultOutput = deviceUID == deviceVolumeMonitor.defaultDeviceUID
        let justLeftByMacOS = previousDefault.map { $0.uid == deviceUID && Date().timeIntervalSince($0.date) < 2 } ?? false
        // An AirPlay speaker has its own reconnect.
        if wasDefaultOutput || lastConfirmedDefaultUID == deviceUID || justLeftByMacOS, SettingsManager.airPlaySessionKey(deviceUID) == nil {
            displacedDefault = (deviceUID, Date())
        }

        // Use priority-based fallback (resolve checks isDeviceAlive internally)
        let fallbackDevice = Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            excluding: deviceUID,
            isAlive: isAliveCheck
        )

        var affectedApps: [AudioApp] = []
        var singleModeTapsToSwitch: [(tap: any ProcessTapControlling, fallbackUID: String)] = []
        var multiModeTapsToUpdate: [(tap: any ProcessTapControlling, remainingUIDs: [String])] = []

        // Iterate over taps instead of apps - apps list may be empty if disconnected device
        // was the system default (CoreAudio removes app from process list when output disappears)
        for tap in taps.values {
            let app = tap.app
            let mode = getDeviceSelectionMode(for: app)

            // Check if this tap uses the disconnected device
            guard tap.currentDeviceUIDs.contains(deviceUID) else { continue }

            affectedApps.append(app)

            if mode == .multi && tap.currentDeviceUIDs.count > 1 {
                // Multi-device mode: remove disconnected device, keep others
                let remainingUIDs = tap.currentDeviceUIDs.filter { $0 != deviceUID }.sorted()
                if !remainingUIDs.isEmpty {
                    multiModeTapsToUpdate.append((tap: tap, remainingUIDs: remainingUIDs))
                    // Update in-memory selection to remove disconnected device (don't persist)
                    var currentSelection = volumeState.getSelectedDeviceUIDs(for: app.id)
                    currentSelection.remove(deviceUID)
                    volumeState.setSelectedDeviceUIDs(for: app.id, to: currentSelection, identifier: nil)
                    continue
                }
                // All devices gone in multi-mode, fall through to single-device fallback
            }

            // Single-device mode (or multi-mode with no remaining devices): switch to fallback
            if let fallback = fallbackDevice {
                appDeviceRouting[app.id] = fallback.uid
                // Set to follow default in-memory (UI shows "System Audio")
                // Don't persist - original device preference stays in settings for reconnection
                followsDefault.insert(app.id)
                singleModeTapsToSwitch.append((tap: tap, fallbackUID: fallback.uid))
            } else {
                logger.error("No fallback device available for \(app.name)")
            }
        }

        // Execute device switches
        if !singleModeTapsToSwitch.isEmpty || !multiModeTapsToUpdate.isEmpty {
            Task {
                // Handle single-mode switches — source device is dead, skip crossfade
                for (tap, fallbackUID) in singleModeTapsToSwitch {
                    await self.withExclusiveTapUpdate(for: tap.app) { do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(forOutputUIDs: [fallbackUID], isFollowsDefault: true)
                        try await self.move(tap, to: [fallbackUID]) { try await tap.switchDevice(to: fallbackUID, preferredTapSourceDeviceUID: preferredTapSourceUID, sourceDeviceDead: true) }
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: [fallbackUID])
                        self.applyAutoEQToTap(tap)
                    } catch {
                        self.logger.error("Failed to switch \(tap.app.name) to fallback: \(error.localizedDescription)")
                    } }
                }

                // Handle multi-mode updates (remove disconnected device from aggregate)
                // Source device is dead, skip crossfade
                for (tap, remainingUIDs) in multiModeTapsToUpdate {
                    await self.withExclusiveTapUpdate(for: tap.app) { do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(forOutputUIDs: remainingUIDs, isFollowsDefault: self.followsDefault.contains(tap.app.id))
                        try await self.move(tap, to: remainingUIDs) { try await tap.updateDevices(to: remainingUIDs, preferredTapSourceDeviceUID: preferredTapSourceUID, sourceDeviceDead: true) }
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: remainingUIDs)
                        self.logger.debug("Removed \(deviceName) from \(tap.app.name) multi-device output")
                    } catch {
                        self.logger.error("Failed to update \(tap.app.name) devices: \(error.localizedDescription)")
                    } }
                }
            }
        }

        if !affectedApps.isEmpty {
            let fallbackName = fallbackDevice?.name ?? "none"
            logger.info("\(deviceName) disconnected, \(affectedApps.count) app(s) affected")
            if settingsManager.appSettings.showDeviceDisconnectAlerts {
                showDisconnectNotification(deviceName: deviceName, fallbackName: fallbackName, affectedApps: affectedApps)
            }
        }

        // If the disconnected device was the system default, override to priority fallback
        if wasDefaultOutput {
            reEvaluateOutputDefault(excluding: deviceUID)
        }
    }

    /// Called when a device appears - switches pinned apps back to their preferred device
    private static func isBluetooth(_ device: AudioDevice) -> Bool {
        [.bluetooth, .bluetoothLE].contains(device.id.readTransportType())
    }

    private func handleDeviceConnected(_ deviceUID: String, name deviceName: String) {
        // Register newly connected device in priority list
        settingsManager.ensureDeviceInPriority(deviceUID, connectedUIDs: Set(outputDevices.map(\.uid)),
                                               aboveBuiltIn: deviceMonitor.device(for: deviceUID).map(Self.isBluetooth) ?? false)

        var affectedApps: [AudioApp] = []
        var tapsToSwitch: [any ProcessTapControlling] = []

        // Iterate over taps for consistency with handleDeviceDisconnected
        for tap in taps.values {
            let app = tap.app

            // Skip apps that are PERSISTED as following default - they don't have explicit device preferences
            // Note: in-memory followsDefault may include temporarily displaced apps, so check persisted state
            guard !settingsManager.isFollowingDefault(for: app.persistenceIdentifier) else { continue }

            // Check if this app was pinned to the reconnected device (from persisted settings)
            let persistedUID = settingsManager.getDeviceRouting(for: app.persistenceIdentifier)
            guard persistedUID == deviceUID else { continue }

            // App was pinned to this device - switch it back
            guard appDeviceRouting[app.id] != deviceUID else { continue }

            affectedApps.append(app)
            appDeviceRouting[app.id] = deviceUID
            // Remove from followsDefault since we're restoring explicit routing
            followsDefault.remove(app.id)
            tapsToSwitch.append(tap)
        }

        if !tapsToSwitch.isEmpty {
            Task {
                for tap in tapsToSwitch {
                    do {
                        let preferredTapSourceUID = self.preferredTapSourceDeviceUID(forOutputUIDs: [deviceUID], isFollowsDefault: false)
                        try await self.move(tap, to: [deviceUID]) { try await tap.switchDevice(to: deviceUID, preferredTapSourceDeviceUID: preferredTapSourceUID) }
                        self.applyTapOutputState(to: tap, for: tap.app.id, deviceUIDs: [deviceUID])
                        self.applyAutoEQToTap(tap)
                    } catch {
                        self.logger.error("Failed to switch \(tap.app.name) back to \(deviceName): \(error.localizedDescription)")
                    }
                }
            }
        }

        // Second pass: restore multi-device apps that had this device in their selection
        var multiModeTapsToUpdate: [any ProcessTapControlling] = []
        for tap in taps.values {
            let app = tap.app
            guard settingsManager.getDeviceSelectionMode(for: app.persistenceIdentifier) == .multi else { continue }
            guard let persistedUIDs = settingsManager.getSelectedDeviceUIDs(for: app.persistenceIdentifier),
                  persistedUIDs.contains(deviceUID) else { continue }
            let currentUIDs = volumeState.getSelectedDeviceUIDs(for: app.id)
            guard !currentUIDs.contains(deviceUID) else { continue }

            // Add the reconnected device back to in-memory selection
            var updatedUIDs = currentUIDs
            updatedUIDs.insert(deviceUID)
            volumeState.setSelectedDeviceUIDs(for: app.id, to: updatedUIDs, identifier: app.persistenceIdentifier)
            multiModeTapsToUpdate.append(tap)
        }

        if !multiModeTapsToUpdate.isEmpty {
            Task {
                for tap in multiModeTapsToUpdate {
                    await self.updateTapForCurrentMode(for: tap.app)
                }
            }
            logger.info("\(deviceName) reconnected, restored to \(multiModeTapsToUpdate.count) multi-device app(s)")
        }

        if !affectedApps.isEmpty {
            logger.info("\(deviceName) reconnected, switched \(affectedApps.count) app(s) back")
            if settingsManager.appSettings.showDeviceDisconnectAlerts {
                showReconnectNotification(deviceName: deviceName, affectedApps: affectedApps)
            }
        }

        // Only override the default if the newly connected device IS the highest-priority
        // device (i.e., a higher-priority device just came back). If a lower-priority device
        // connects while the user is on a higher-priority device, respect the current default —
        // the user chose it. We still enter PENDING_AUTOSWITCH to guard against macOS
        // auto-switching to the new device.
        let currentDefault = deviceVolumeMonitor.defaultDeviceUID
        let isNewDeviceHigherPriority = (deviceUID == Self.resolveHighestPriority(
            priorityOrder: settingsManager.devicePriorityOrder,
            connectedDevices: outputDevices,
            isAlive: isAliveCheck
        )?.uid)

        // If this device is present but not alive, watch for it to become alive
        if let device = deviceMonitor.device(for: deviceUID),
           !isAliveCheck(device.id) {
            installAliveWatcher(deviceID: device.id, uid: deviceUID, name: deviceName)
        }

        // Moving the output away from an AirPlay speaker disconnects it, so a speaker in use keeps the output.
        // Apps still reach the new device through their own output choice.
        let keepsAirPlay = airPlayWanted && currentDefault.flatMap { deviceMonitor.device(for: $0) }?.isAirPlay == true

        if displacedDefault?.uid == deviceUID, !keepsAirPlay, let device = deviceMonitor.device(for: deviceUID), isAliveCheck(device.id) {
            displacedDefault = nil
            lastConfirmedDefaultUID = deviceUID
            logger.info("[OUTPUT] \(deviceName, privacy: .public) is back and gets the sound again")
            restoreConfirmedDefault()
        } else if isNewDeviceHigherPriority, deviceUID != currentDefault, !keepsAirPlay {
            // A higher-priority device reconnected — switch to it
            reEvaluateOutputDefault()
        } else if !isNewDeviceHigherPriority, currentDefault == deviceUID {
            // macOS already auto-switched to the lower-priority device — restore
            // what the user was on (not highest priority — they may have chosen a mid-priority device)
            restoreConfirmedDefault()
        }

        // Cancel any existing PENDING_AUTOSWITCH before entering a new one.
        if case .pendingAutoSwitch(_, let oldTask) = outputPriorityState {
            oldTask.cancel()
            outputPriorityState = .stable
        }

        // Always enter PENDING_AUTOSWITCH for the newly connected device.
        // macOS may auto-switch to it multiple times during BT firmware handshake.
        // Without this grace period, auto-switches would be treated as "genuine user change".
        let transport = deviceMonitor.device(for: deviceUID)?.id.readTransportType()
        let timeout = (transport == .bluetooth || transport == .bluetoothLE)
            ? btAutoSwitchGracePeriod
            : autoSwitchGracePeriod

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled else { return }
            self.outputPriorityState = .stable
            self.logger.debug("Auto-switch grace period expired, no macOS switch detected")
        }

        lastAutoSwitchOverrideTime = nil
        outputPriorityState = .pendingAutoSwitch(
            connectedDeviceUID: deviceUID,
            timeoutTask: timeoutTask
        )
        logger.debug("Entered PENDING_AUTOSWITCH for \(deviceName) (\(timeout)s grace)")
    }

    // MARK: - Alive Watchers

    /// Installs a one-shot HAL listener for kAudioDevicePropertyDeviceIsAlive on a device
    /// that is present but not yet alive. When the device becomes alive, re-runs
    /// handleDeviceConnected so priority is re-evaluated. Self-removes after firing or timeout.
    private func installAliveWatcher(deviceID: AudioDeviceID, uid: String, name: String) {
        guard aliveWatchers[deviceID] == nil else { return }

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )

        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAliveCheck(deviceID) else { return }
                self.logger.info("Device became alive: \(name) (\(uid)), re-evaluating priority")
                self.removeAliveWatcher(deviceID)
                self.handleDeviceConnected(uid, name: name)
            }
        }

        let status = AudioObjectAddPropertyListenerBlock(deviceID, &address, .main, block)
        guard status == noErr else {
            logger.warning("Failed to install alive watcher for \(name) (\(deviceID)): \(status)")
            return
        }

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled else { return }
            self.logger.debug("Alive watcher timed out for \(name) (\(uid))")
            self.removeAliveWatcher(deviceID)
        }

        aliveWatchers[deviceID] = (uid: uid, block: block, timeout: timeoutTask)
        logger.debug("Installed alive watcher for \(name) (\(uid))")
    }

    /// Removes a one-shot alive watcher by device ID, cleaning up the HAL listener and timeout.
    private func removeAliveWatcher(_ deviceID: AudioDeviceID) {
        guard let watcher = aliveWatchers.removeValue(forKey: deviceID) else { return }
        watcher.timeout.cancel()

        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceIsAlive,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectRemovePropertyListenerBlock(deviceID, &address, .main, watcher.block)
        if status != noErr && status != OSStatus(kAudioHardwareBadObjectError) {
            logger.warning("Failed to remove alive watcher for device \(deviceID): \(status)")
        }
    }

    /// Removes a one-shot alive watcher by device UID. Used during disconnect when the
    /// device is already removed from the monitor's list and device(for:) returns nil.
    private func removeAliveWatcher(forUID uid: String) {
        guard let (deviceID, _) = aliveWatchers.first(where: { $0.value.uid == uid }) else { return }
        removeAliveWatcher(deviceID)
    }

    private func showReconnectNotification(deviceName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Audio Device Reconnected"
        content.body = "\"\(deviceName)\" is back. \(affectedApps.count) app(s) switched back."
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "device-reconnect-\(deviceName)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().post(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    private func showDisconnectNotification(deviceName: String, fallbackName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Audio Device Disconnected"
        content.body = "\"\(deviceName)\" disconnected. \(affectedApps.count) app(s) switched to \(fallbackName)"
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "device-disconnect-\(deviceName)",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().post(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    /// Called when system default output device changes - switches apps that follow default
    private func handleDefaultDeviceChanged(_ newDefaultUID: String) {
        // State machine: if we're waiting for macOS to auto-switch after a device connect,
        // check whether this change is the expected auto-switch or user intent.
        if case .pendingAutoSwitch(let pendingUID, let timeoutTask) = outputPriorityState {
            // Check echoes FIRST — FineTune's own changes (UI, restoreConfirmedDefault)
            // create echoes. Consuming before Case 1 ensures FineTune UI changes aren't
            // mistaken for macOS auto-switches.
            if outputEchoTracker.consume(newDefaultUID) {
                return
            }

            if newDefaultUID == pendingUID {
                // Settling heuristic: if >1s since last override, BT auto-switches have
                // settled. This is likely the user changing via System Settings — accept it.
                // BT auto-switches happen within ms; user actions take >1s.
                if let lastOverride = lastAutoSwitchOverrideTime,
                   Date().timeIntervalSince(lastOverride) > 1.0 {
                    timeoutTask.cancel()
                    outputPriorityState = .stable
                    lastConfirmedDefaultUID = newDefaultUID
                    displacedDefault = nil
                    lastAutoSwitchOverrideTime = nil
                    routeFollowsDefaultApps(to: newDefaultUID)
                    let deviceName = deviceMonitor.device(for: newDefaultUID)?.name ?? newDefaultUID
                    logger.info("Accepted user change to \(deviceName) (settled >1s)")
                    return
                }

                // Case 1: macOS auto-switched to the newly connected device — restore what
                // the user was on. Re-enter PENDING_AUTOSWITCH for further auto-switches.
                timeoutTask.cancel()
                restoreConfirmedDefault()
                lastAutoSwitchOverrideTime = Date()
                let transport = deviceMonitor.device(for: pendingUID)?.id.readTransportType()
                let timeout = (transport == .bluetooth || transport == .bluetoothLE)
                    ? btAutoSwitchGracePeriod
                    : autoSwitchGracePeriod
                let newTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, !Task.isCancelled else { return }
                    self.outputPriorityState = .stable
                    self.lastAutoSwitchOverrideTime = nil
                    self.logger.debug("Auto-switch grace period expired after override")
                }
                outputPriorityState = .pendingAutoSwitch(
                    connectedDeviceUID: pendingUID,
                    timeoutTask: newTimeoutTask
                )
                return
            }

            // Case 3: Genuine user intent (different device, not our echo) — respect it.
            timeoutTask.cancel()
            outputPriorityState = .stable
            lastAutoSwitchOverrideTime = nil
        }

        // Suppress echo from our own priority-based override (when not in pendingAutoSwitch)
        if outputEchoTracker.consume(newDefaultUID) {
            return
        }

        // If any echo counter is pending, another override is in flight — skip interim routing
        if outputEchoTracker.hasPending {
            logger.debug("Skipping followsDefault routing — echo pending")
            return
        }

        // Check if the new default device is known and alive.
        guard let newDevice = deviceMonitor.device(for: newDefaultUID) else {
            // Device not yet in monitor's list (e.g., BT device default-changed before device-list
            // notification). Defer — the upcoming handleDeviceConnected will enforce priority.
            logger.debug("Default changed to unknown device \(newDefaultUID), deferring to device list refresh")
            return
        }

        let newDeviceIsAlive = isAliveCheck(newDevice.id)

        if !newDeviceIsAlive {
            // Dead device became default (race with disconnect) — override to priority fallback
            reEvaluateOutputDefault()
        } else {
            // Genuine change to a live device — route followsDefault apps
            if let old = lastConfirmedDefaultUID, old != newDefaultUID { previousDefault = (old, Date()) }
            // Right after an unplug this is macOS falling back; later it is the user choosing.
            if let displaced = displacedDefault, Date().timeIntervalSince(displaced.date) > 3 { displacedDefault = nil }
            lastConfirmedDefaultUID = newDefaultUID
            if newDevice.isAirPlay { adoptAirPlayChosenInMacOS() }
            reconcileAirPlayMirroring(defaultUID: newDefaultUID)
            routeFollowsDefaultApps(to: newDefaultUID)

            let affectedApps = apps.filter { followsDefault.contains($0.id) }
            if !affectedApps.isEmpty {
                let deviceName = deviceMonitor.device(for: newDefaultUID)?.name ?? "Default Output"
                logger.info("Default changed to \(deviceName), \(affectedApps.count) app(s) following")
                if settingsManager.appSettings.showDeviceDisconnectAlerts {
                    showDefaultChangedNotification(newDeviceName: deviceName, affectedApps: affectedApps)
                }
            }
        }
    }

    private func showDefaultChangedNotification(newDeviceName: String, affectedApps: [AudioApp]) {
        let content = UNMutableNotificationContent()
        content.title = "Default Audio Device Changed"
        content.body = "\(affectedApps.count) app(s) switched to \"\(newDeviceName)\""
        content.sound = nil

        let request = UNNotificationRequest(
            identifier: "default-device-changed",
            content: content,
            trigger: nil
        )

        UNUserNotificationCenter.current().post(request) { [weak self] error in
            if let error {
                self?.logger.error("Failed to show notification: \(error.localizedDescription)")
            }
        }
    }

    /// Returns the preferred tap source device UID for stream-specific capture.
    /// Only follows-default apps use stream-specific taps (multichannel preserved, tap always
    /// valid because the app switches device when default changes). Explicitly-routed apps
    /// always use stereo mixdown (nil) — their tap never goes stale when the default changes.
    private func preferredTapSourceDeviceUID(forOutputUIDs outputUIDs: [String], isFollowsDefault: Bool) -> String? {
        guard isFollowsDefault else { return nil }
        guard let defaultUID = deviceVolumeMonitor.defaultDeviceUID else { return nil }
        return outputUIDs.contains(defaultUID) ? defaultUID : nil
    }

    private func cleanupStaleTaps() {
        let activePIDs = Set(apps.map { $0.id })
        let stalePIDs = Set(taps.keys).subtracting(activePIDs)

        // Cancel cleanup for PIDs that reappeared — but only if bundleID matches.
        // PID reuse by a different app should not rescue the old tap.

        for pid in activePIDs {
            guard let task = pendingCleanup[pid] else { continue }

            let reappearedApp = apps.first { $0.id == pid }
            let existingTap = taps[pid]

            if let reappearedApp, let existingTap,
               reappearedApp.bundleID != existingTap.app.bundleID {
                // PID was reused by a different app — let the old tap be destroyed
                logger.debug("PID \(pid) reused by different app (\(reappearedApp.bundleID ?? "nil") vs \(existingTap.app.bundleID ?? "nil")), not cancelling cleanup")
                continue
            }

            pendingCleanup.removeValue(forKey: pid)
            task.cancel()
            // Don't remove from appliedPIDs — the tap is still alive and the aggregate
            // device is still running. The process just transiently stopped audio I/O
            // during a device change (kAudioProcessPropertyIsRunning flicker).
            // Device routing is already handled by routeFollowsDefaultApps (follows-default)
            // or stays put (explicit routing). Re-processing would cause an unnecessary
            // crossfade that interrupts audio.
            logger.debug("Cancelled pending cleanup for PID \(pid) - app reappeared")
        }

        // Schedule cleanup for newly stale PIDs (with grace period)
        for pid in stalePIDs {
            guard pendingCleanup[pid] == nil else { continue }  // Already pending

            pendingCleanup[pid] = Task { @MainActor in
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled else { return }

                // Double-check still stale
                let currentPIDs = Set(self.apps.map { $0.id })
                guard !currentPIDs.contains(pid) else {
                    self.pendingCleanup.removeValue(forKey: pid)
                    return
                }

                // Now safe to cleanup
                if let tap = self.taps.removeValue(forKey: pid) {
                    tap.invalidate()
                    self.logger.debug("Cleaned up stale tap for PID \(pid)")
                    self.scheduleOutputSyncRefresh()
                }
                self.appDeviceRouting.removeValue(forKey: pid)
                self.followsDefault.remove(pid)
                self.appliedPIDs.remove(pid)  // Allow re-initialization if app resumes
                self.pendingCleanup.removeValue(forKey: pid)
            }
        }

        // Include pending PIDs in cleanup exclusion to avoid premature state cleanup
        let pidsToKeep = activePIDs.union(Set(pendingCleanup.keys))
        appliedPIDs = appliedPIDs.intersection(pidsToKeep)
        followsDefault = followsDefault.intersection(pidsToKeep)
        volumeState.cleanup(keeping: pidsToKeep)
    }

    /// An app can start playing through a new process (a browser restarts its audio helper) while its tap is still
    /// alive. The tap only captures the processes it was made for, so without this the new sound skips every setting.
    private func adoptNewSoundProcesses(in apps: [AudioApp]) {
        for app in apps {
            guard let tap = taps[app.id], tap.app.persistenceIdentifier == app.persistenceIdentifier,
                  !Set(app.processObjectIDs).isSubset(of: tap.app.processObjectIDs) else { continue }
            logger.info("[OUTPUT] \(app.name, privacy: .public) plays through a new process, reconnecting it")
            Task { await withExclusiveTapUpdate(for: app) { await self.recreateTap(for: app.id) } }
        }
    }

    /// Debounced stale tap cleanup — coalesces rapid app-list changes into a single cleanup pass.
    private func scheduleStaleCleanup() {
        staleCleanupTask?.cancel()
        staleCleanupTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self.cleanupStaleTaps()
        }
    }

    // MARK: - Tap Health Monitor

    /// Starts a periodic health check that recreates unresponsive taps.
    /// Checks every 2 seconds; after 3 consecutive misses (~6s), the tap is presumed dead.
    private func startHealthMonitor() {
        guard healthMonitorTask == nil else { return }
        healthMonitorTask = Task { @MainActor [weak self] in
            var consecutiveMisses: [pid_t: Int] = [:]
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, let self else { return }

                // Skip entirely when no taps exist — avoids unnecessary work at idle (#176)
                guard !self.taps.isEmpty else { continue }

                let now = Date()

                for (pid, tap) in self.taps {
                    // Skip muted apps — no callbacks while muted isn't a health signal
                    guard !tap.isMuted else { continue }

                    // Skip PIDs in recovery cooldown to prevent recreation thrashing
                    if let cooldownEnd = self.tapRecoveryCooldownUntil[pid], now < cooldownEnd {
                        continue
                    }

                    guard tap.isHealthCheckEligible(minActiveSeconds: 5.0) else { continue }

                    // Only health-check apps that are actively streaming (isRunning=true).
                    // Paused apps have no callbacks, which is normal — not a health signal.
                    let isActivelyStreaming = self.processMonitor.activeApps.contains { $0.id == pid }
                    guard isActivelyStreaming else {
                        consecutiveMisses[pid] = 0
                        continue
                    }

                    if tap.hasRecentAudioCallback(within: 3.0) {
                        consecutiveMisses[pid] = 0
                    } else {
                        let misses = (consecutiveMisses[pid] ?? 0) + 1
                        consecutiveMisses[pid] = misses

                        if misses >= 3 {
                            self.logger.warning("Tap for PID \(pid) unresponsive (\(misses) misses), recreating")
                            consecutiveMisses[pid] = 0
                            await self.recreateTap(for: pid)
                        }
                    }
                }

                // Prune entries for PIDs no longer tracked
                consecutiveMisses = consecutiveMisses.filter { self.taps[$0.key] != nil }
                self.tapRecoveryCooldownUntil = self.tapRecoveryCooldownUntil.filter { self.taps[$0.key] != nil }
            }
        }
    }

    private func stopHealthMonitor() {
        healthMonitorTask?.cancel()
        healthMonitorTask = nil
    }

    /// Tears down and recreates a tap for a given PID, preserving routing and settings.
    /// Async: awaits full CoreAudio resource teardown before creating the replacement tap
    /// to prevent orphaned IO procs from accumulating (issue #176).
    private func recreateTap(for pid: pid_t) async {
        guard let oldTap = taps.removeValue(forKey: pid) else { return }
        scheduleOutputSyncRefresh()
        let deviceUIDs = oldTap.currentDeviceUIDs
        await oldTap.invalidateAsync()

        // Set cooldown to prevent thrashing
        tapRecoveryCooldownUntil[pid] = Date().addingTimeInterval(20)

        // Find the current AudioApp entry for this PID
        guard let app = apps.first(where: { $0.id == pid }) else {
            logger.debug("No active app for PID \(pid), skipping tap recreation")
            appliedPIDs.remove(pid)
            return
        }

        // Allow re-initialization
        appliedPIDs.remove(pid)

        // Re-route to the same device(s), preserving multi-device routing
        if deviceUIDs.count > 1 {
            ensureTapWithDevices(for: app, deviceUIDs: deviceUIDs)
            if taps[app.id] != nil {
                appDeviceRouting[app.id] = deviceUIDs[0]
            }
        } else if let deviceUID = deviceUIDs.first {
            ensureTapExists(for: app, deviceUID: deviceUID)
        }

        // Mark as applied to avoid redundant re-processing in applyPersistedSettings
        if taps[pid] != nil {
            appliedPIDs.insert(pid)
        }

        // Restore mute state
        if let muted = volumeState.loadSavedMute(for: pid, identifier: app.persistenceIdentifier), muted {
            taps[pid]?.isMuted = true
        }
    }

    /// Recreates the aggregate at the device's new rate for every tap on a BT output that changed
    /// sample rate (A2DP↔SCO), so each tap's IOProc re-rates to match. Falls back to a full tap
    /// recreate if the in-controller recreation throws.
    private func handleBTDeviceSampleRateChanged(uid: String, newRate: Double) async {
        logger.info("[RATE] BT output \(uid, privacy: .public) → \(newRate, format: .fixed(precision: 0)) Hz — recreating affected taps (clean dip)")
        let affected = taps.filter { $0.value.currentDeviceUIDs.contains(uid) }
        for (pid, tap) in affected {
            do {
                logger.info("[RATE] Recreating tap for PID \(pid)")
                try await tap.recreateForOutputRateChange()
            } catch {
                logger.error("[RATE] Recreate failed for PID \(pid): \(error.localizedDescription) — falling back to full recreate")
                await recreateTap(for: pid)
            }
        }
        // Latency in ms depends on the sample rate: re-plan after the rebuild.
        scheduleOutputSyncRefresh(force: true)
    }

    // MARK: - Input Device Lock

    /// Handles changes to the default input device.
    /// Uses state machine to distinguish auto-switch (from device connection) vs user action.
    private func handleDefaultInputDeviceChanged(_ newDefaultInputUID: String) {
        // State machine: if we're waiting for macOS to auto-switch after input device connect,
        // check whether this change is the expected auto-switch or user intent.
        if case .pendingAutoSwitch(let pendingUID, let timeoutTask) = inputPriorityState {
            if newDefaultInputUID == pendingUID, settingsManager.appSettings.lockInputDevice {
                // Case 1: macOS auto-switched to the newly connected device — restore locked device.
                // Re-enter PENDING_AUTOSWITCH because macOS may auto-switch multiple times.
                timeoutTask.cancel()
                restoreLockedInputDevice()
                let transport = deviceMonitor.inputDevice(for: pendingUID)?.id.readTransportType()
                let timeout = (transport == .bluetooth || transport == .bluetoothLE)
                    ? btAutoSwitchGracePeriod
                    : autoSwitchGracePeriod
                let newTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard let self, !Task.isCancelled else { return }
                    self.inputPriorityState = .stable
                    self.logger.debug("Input auto-switch grace period expired after override")
                }
                inputPriorityState = .pendingAutoSwitch(
                    connectedDeviceUID: pendingUID,
                    timeoutTask: newTimeoutTask
                )
                return
            }
            // Case 2: Our own echo from the override. Consume without disrupting state machine.
            if inputEchoTracker.consume(newDefaultInputUID) {
                return
            }
            // Case 3: Genuine user intent — respect it.
            timeoutTask.cancel()
            inputPriorityState = .stable
        }

        // Suppress echo from our own input device override (when not in pendingAutoSwitch)
        if inputEchoTracker.consume(newDefaultInputUID) {
            return
        }

        // If any input echo counter is pending, skip routing
        if inputEchoTracker.hasPending {
            logger.debug("Skipping input routing — echo pending")
            return
        }

        // If lock is disabled, let system control input freely
        guard settingsManager.appSettings.lockInputDevice else { return }

        // Restore the locked device — any change outside FineTune's UI is either
        // macOS auto-switch or System Settings, and the lock should hold either way.
        // Users change the lock via FineTune's UI (setLockedInputDevice).
        guard let lockedUID = settingsManager.lockedInputDeviceUID else { return }
        if newDefaultInputUID != lockedUID {
            restoreLockedInputDevice()
        }
    }

    /// Restores the locked input device, or falls back to built-in mic if unavailable.
    private func restoreLockedInputDevice() {
        guard let lockedUID = settingsManager.lockedInputDeviceUID,
              let lockedDevice = deviceMonitor.inputDevice(for: lockedUID) else {
            // No locked device or it's unavailable - fall back to built-in
            lockToBuiltInMicrophone()
            return
        }

        // Don't restore if already on the locked device
        guard deviceVolumeMonitor.defaultInputDeviceUID != lockedUID else { return }

        logger.info("Restoring locked input device: \(lockedDevice.name)")
        if deviceVolumeMonitor.setDefaultInputDevice(lockedDevice.id) {
            inputEchoTracker.increment(lockedDevice.uid)
        }
    }

    /// Locks the input device to the built-in microphone.
    /// This is a fallback — does NOT update preferredInputDeviceUID.
    private func lockToBuiltInMicrophone() {
        guard let builtInMic = deviceMonitor.inputDevices.first(where: {
            $0.id.readTransportType() == .builtIn
        }) else {
            logger.warning("No built-in microphone found")
            return
        }

        applyInputDeviceLock(builtInMic)
    }

    /// Applies input device lock without changing the user's preferred device.
    /// Used for fallback scenarios (disconnect, built-in mic recovery).
    private func applyInputDeviceLock(_ device: AudioDevice) {
        logger.info("Locking input device to: \(device.name)")
        settingsManager.setLockedInputDeviceUID(device.uid)
        if deviceVolumeMonitor.setDefaultInputDevice(device.id) {
            inputEchoTracker.increment(device.uid)
        }
    }

    /// Called when the user toggles lockInputDevice ON in settings.
    /// Captures the current default input device as the locked and preferred device.
    func handleInputLockEnabled() {
        guard let currentUID = deviceVolumeMonitor.defaultInputDeviceUID,
              let device = deviceMonitor.inputDevice(for: currentUID) else {
            return
        }
        logger.info("Input lock enabled, locking to current default: \(device.name)")
        settingsManager.setLockedInputDeviceUID(device.uid)
        settingsManager.setPreferredInputDeviceUID(device.uid)
    }

    /// Called when user explicitly selects an input device (via FineTune UI).
    /// Persists the choice and applies the change.
    func setLockedInputDevice(_ device: AudioDevice) {
        logger.info("User locked input device to: \(device.name)")

        // Persist the choice — both current lock and preferred (user intent)
        settingsManager.setLockedInputDeviceUID(device.uid)
        settingsManager.setPreferredInputDeviceUID(device.uid)

        // Apply the change
        if deviceVolumeMonitor.setDefaultInputDevice(device.id) {
            inputEchoTracker.increment(device.uid)
        }
    }

    /// Called when an input device connects — restores locked/preferred device and guards against auto-switch.
    private func handleInputDeviceConnected(_ deviceUID: String, name deviceName: String) {
        guard settingsManager.appSettings.lockInputDevice else { return }

        // If the reconnected device is the user's preferred device, restore the lock to it
        if let preferredUID = settingsManager.preferredInputDeviceUID,
           deviceUID == preferredUID,
           settingsManager.lockedInputDeviceUID != preferredUID,
           let device = deviceMonitor.inputDevice(for: deviceUID) {
            logger.info("Preferred input device reconnected: \(deviceName), restoring lock")
            settingsManager.setLockedInputDeviceUID(device.uid)
        }

        // Restore the user's locked device (not priority-based — lock overrides priority)
        restoreLockedInputDevice()

        // Cancel any existing PENDING_AUTOSWITCH before entering a new one
        if case .pendingAutoSwitch(_, let oldTask) = inputPriorityState {
            oldTask.cancel()
        }

        // Always enter PENDING_AUTOSWITCH — macOS may auto-switch to the newly connected
        // device multiple times during BT handshake, even if we just restored the lock.
        let transport = deviceMonitor.inputDevice(for: deviceUID)?.id.readTransportType()
        let timeout = (transport == .bluetooth || transport == .bluetoothLE)
            ? btAutoSwitchGracePeriod
            : autoSwitchGracePeriod

        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard let self, !Task.isCancelled else { return }
            self.inputPriorityState = .stable
            self.logger.debug("Input auto-switch grace period expired, no macOS switch detected")
        }

        inputPriorityState = .pendingAutoSwitch(
            connectedDeviceUID: deviceUID,
            timeoutTask: timeoutTask
        )
    }

    /// Handles input device disconnect — uses priority fallback, then built-in mic.
    private func handleInputDeviceDisconnected(_ deviceUID: String) {
        // If we were waiting for macOS to auto-switch to this device, cancel — it's gone
        if case .pendingAutoSwitch(let uid, let task) = inputPriorityState, uid == deviceUID {
            task.cancel()
            inputPriorityState = .stable
        }

        // Snapshot before async callbacks can update it
        let wasDefaultInput = deviceUID == deviceVolumeMonitor.defaultInputDeviceUID

        let priorityFallback = Self.resolveHighestPriority(
            priorityOrder: settingsManager.inputDevicePriorityOrder,
            connectedDevices: inputDevices,
            excluding: deviceUID,
            isAlive: isAliveCheck
        )

        // If the disconnected device was the default input, override to priority fallback
        if wasDefaultInput {
            reEvaluateInputDefault(excluding: deviceUID)
        }

        // If the locked device disconnected, update the lock to the fallback (or built-in mic)
        guard settingsManager.appSettings.lockInputDevice,
              settingsManager.lockedInputDeviceUID == deviceUID else { return }

        if let fallbackDevice = priorityFallback {
            logger.info("Locked input device disconnected, falling back to priority: \(fallbackDevice.name)")
            if wasDefaultInput {
                // Default already switched above, just update the lock setting
                settingsManager.setLockedInputDeviceUID(fallbackDevice.uid)
            } else {
                applyInputDeviceLock(fallbackDevice)
            }
        } else {
            logger.info("Locked input device disconnected, falling back to built-in mic")
            lockToBuiltInMicrophone()
        }
    }
}

// MARK: - URLHandlerEngine Conformance

extension AudioEngine: URLHandlerEngine {}
