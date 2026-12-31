// FineTune/Utilities/URLHandler.swift
import AppKit
import Foundation
import os

/// Protocol for the AudioEngine surface that URLHandler depends on.
/// Extracted for testability (allows mock injection).
@MainActor
protocol URLHandlerEngine {
    var apps: [AudioApp] { get }
    var settingsManager: SettingsManager { get }
    func setVolume(for app: AudioApp, to volume: Float)
    func getVolume(for app: AudioApp) -> Float
    func setMute(for app: AudioApp, to muted: Bool)
    func getMute(for app: AudioApp) -> Bool
    func setDevice(for app: AudioApp, deviceUID: String?)
    func setVolumeForInactive(identifier: String, to volume: Float)
    func setMuteForInactive(identifier: String, to muted: Bool)
    func getMuteForInactive(identifier: String) -> Bool
    // AirPlay sync (Homewide)
    var outputDevices: [AudioDevice] { get }
    func setDeviceSyncOffset(deviceUID: String, ms: Int)
    func resetDeviceSyncOffset(deviceUID: String?)
    func syncAirPlay(ms: Int?)
    func setAlignAirPlayOutputs(_ enabled: Bool)
    func setGlobalOutputs(_ choice: AppOutputOverride)
    func setOutputOverride(identifier: String, _ override: AppOutputOverride?)
}

/// Handles URL scheme actions (homewide://...)
@MainActor
final class URLHandler {
    private let audioEngine: any URLHandlerEngine
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "Homewide", category: "URLHandler")

    init(audioEngine: any URLHandlerEngine) {
        self.audioEngine = audioEngine
    }
    
    func handleURL(_ url: URL) {
        logger.info("Received URL: \(url.absoluteString)")
        
        guard url.scheme == "homewide" else {
            logger.warning("Unknown URL scheme: \(url.scheme ?? "nil")")
            return
        }
        
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = components?.host
        let queryItems = components?.queryItems ?? []
      
        switch host {
        // Volume actions
        case "set-volumes":
            handleSetVolumes(queryItems: queryItems)
        case "step-volume":
            handleStepVolume(queryItems: queryItems)
        // Mute actions
        case "set-mute":
            handleSetMute(queryItems: queryItems)
        case "toggle-mute":
            handleToggleMute(queryItems: queryItems)
        // Other actions
        case "set-device":
            handleSetDevice(queryItems: queryItems)
        case "reset":
            handleReset(queryItems: queryItems)
        // AirPlay sync actions
        case "set-sync-offset":
            handleSetSyncOffset(queryItems: queryItems)
        case "reset-sync-offset":
            handleResetSyncOffset(queryItems: queryItems)
        case "sync-airplay":
            handleSyncAirPlay(queryItems: queryItems)
        case "set-airplay-align":
            handleSetAirPlayAlign(queryItems: queryItems)
        case "set-outputs":
            handleSetOutputs(queryItems: queryItems)
        // The menu itself, for Shortcuts and tests
        case "toggle-menu":
            MenuBarPopupController().toggle()
        default:
            logger.warning("Unknown URL action: \(host ?? "nil")")
        }
    }
    
    // MARK: - Volume Actions

    /// Set volumes for one or more apps
    /// URL format: finetune://set-volumes?app=com.a&volume=100&app=com.b&volume=50
    /// Volume is percentage: 0-100 (gain only, boost is per-app and set separately)
    private func handleSetVolumes(queryItems: [URLQueryItem]) {
        var pairs: [(identifier: String, volume: Int)] = []
        var currentApp: String?

        // Parse app/volume pairs in order
        for item in queryItems {
            switch item.name.lowercased() {
            case "app":
                currentApp = item.value
            case "volume":
                guard let app = currentApp else {
                    logger.warning("set-volumes: volume parameter without preceding app")
                    continue
                }
                guard let volumeStr = item.value,
                      let volume = Int(volumeStr),
                      (0...100).contains(volume) else {
                    logger.warning("set-volumes: invalid volume '\(item.value ?? "nil")' for app \(app) (valid range: 0-100)")
                    currentApp = nil
                    continue
                }
                pairs.append((app, volume))
                currentApp = nil
            default:
                continue
            }
        }

        // Warn about trailing app without volume
        if let trailing = currentApp {
            logger.warning("set-volumes: trailing app '\(trailing)' without volume parameter")
        }

        guard !pairs.isEmpty else {
            logger.error("set-volumes: No valid app/volume pairs found")
            return
        }

        for (identifier, volumePercent) in pairs {
            // Linear conversion: volume=100 → gain 1.0
            let gain = Float(volumePercent) / 100.0

            if let app = findApp(by: identifier) {
                audioEngine.setVolume(for: app, to: gain)
                logger.info("Set volume for \(app.name) to \(volumePercent)%")
            } else {
                // App not active - persist for when it launches
                audioEngine.setVolumeForInactive(identifier: identifier, to: gain)
                logger.info("Set volume for inactive app \(identifier) to \(volumePercent)%")
            }
        }
    }

    /// Step volume up or down for an app
    /// URL format: finetune://step-volume?app=com.a&direction=up (or down)
    /// Steps by 5% slider position
    private func handleStepVolume(queryItems: [URLQueryItem]) {
        guard let appIdentifier = queryItems.first(where: { $0.name == "app" })?.value else {
            logger.error("step-volume: missing app parameter")
            return
        }

        guard let direction = queryItems.first(where: { $0.name == "direction" })?.value else {
            logger.error("step-volume: missing direction parameter (use 'up' or 'down')")
            return
        }

        guard let app = findApp(by: appIdentifier) else {
            logger.warning("step-volume: app not found '\(appIdentifier)'")
            return
        }

        let currentGain = audioEngine.getVolume(for: app)
        let stepAmount: Double = 0.05 // 5% slider position
        var sliderPosition = VolumeMapping.gainToSlider(currentGain)

        switch direction.lowercased() {
        case "up", "+":
            sliderPosition = min(1.0, sliderPosition + stepAmount)
        case "down", "-":
            sliderPosition = max(0.0, sliderPosition - stepAmount)
        default:
            logger.error("step-volume: invalid direction '\(direction)'. Use 'up' or 'down'")
            return
        }

        let newGain = VolumeMapping.sliderToGain(sliderPosition)
        audioEngine.setVolume(for: app, to: newGain)
        let newPercent = Int(round(newGain * 100))
        logger.info("Stepped volume \(direction) for \(app.name) to \(newPercent)%")
    }

    // MARK: - Mute Actions

    /// Set mute state for one or more apps
    /// URL format: finetune://set-mute?app=com.a&muted=true&app=com.b&muted=false
    private func handleSetMute(queryItems: [URLQueryItem]) {
        var pairs: [(identifier: String, muted: Bool)] = []
        var currentApp: String?

        for item in queryItems {
            switch item.name.lowercased() {
            case "app":
                currentApp = item.value
            case "muted":
                guard let app = currentApp else {
                    logger.warning("set-mute: muted parameter without preceding app")
                    continue
                }
                guard let mutedStr = item.value,
                      let muted = parseBool(mutedStr) else {
                    logger.warning("set-mute: invalid muted value '\(item.value ?? "nil")' for app \(app)")
                    currentApp = nil
                    continue
                }
                pairs.append((app, muted))
                currentApp = nil
            default:
                continue
            }
        }

        // Warn about trailing app without muted value
        if let trailing = currentApp {
            logger.warning("set-mute: trailing app '\(trailing)' without muted parameter")
        }

        guard !pairs.isEmpty else {
            logger.error("set-mute: No valid app/muted pairs found")
            return
        }

        for (identifier, muted) in pairs {
            if let app = findApp(by: identifier) {
                audioEngine.setMute(for: app, to: muted)
                logger.info("Set mute for \(app.name) to \(muted)")
            } else {
                audioEngine.setMuteForInactive(identifier: identifier, to: muted)
                logger.info("Set mute for inactive app \(identifier) to \(muted)")
            }
        }
    }

    /// Toggle mute state for apps
    /// URL format: finetune://toggle-mute?app=com.a&app=com.b
    private func handleToggleMute(queryItems: [URLQueryItem]) {
        let identifiers = queryItems
            .filter { $0.name.lowercased() == "app" }
            .compactMap { $0.value }

        guard !identifiers.isEmpty else {
            logger.error("toggle-mute: No app identifiers provided")
            return
        }

        for identifier in identifiers {
            if let app = findApp(by: identifier) {
                let current = audioEngine.getMute(for: app)
                audioEngine.setMute(for: app, to: !current)
                logger.info("Toggled mute for \(app.name) to \(!current)")
            } else {
                let current = audioEngine.getMuteForInactive(identifier: identifier)
                audioEngine.setMuteForInactive(identifier: identifier, to: !current)
                logger.info("Toggled mute for inactive app \(identifier) to \(!current)")
            }
        }
    }

    // MARK: - Other Actions

    /// Set output device for an app
    /// URL format: finetune://set-device?app=com.a&device=<deviceUID>
    private func handleSetDevice(queryItems: [URLQueryItem]) {
        guard let appIdentifier = queryItems.first(where: { $0.name == "app" })?.value else {
            logger.error("set-device: missing app parameter")
            return
        }

        guard let deviceUID = queryItems.first(where: { $0.name == "device" })?.value else {
            logger.error("set-device: missing device parameter")
            return
        }

        guard let app = findApp(by: appIdentifier) else {
            logger.warning("set-device: app not found '\(appIdentifier)'")
            return
        }

        audioEngine.setDevice(for: app, deviceUID: deviceUID)
        logger.info("Routed \(app.name) to device \(deviceUID)")
    }

    /// Reset apps to 100% volume and unmute
    /// URL format: finetune://reset?app=com.a&app=com.b or finetune://reset (all apps)
    private func handleReset(queryItems: [URLQueryItem]) {
        let identifiers = queryItems
            .filter { $0.name.lowercased() == "app" }
            .compactMap { $0.value }

        if identifiers.isEmpty {
            // Reset all active apps to 100% and unmute
            let apps = audioEngine.apps
            for app in apps {
                audioEngine.setVolume(for: app, to: 1.0)
                audioEngine.setMute(for: app, to: false)
            }
            logger.info("Reset all \(apps.count) apps to 100% (unmuted)")
        } else {
            for identifier in identifiers {
                if let app = findApp(by: identifier) {
                    audioEngine.setVolume(for: app, to: 1.0)
                    audioEngine.setMute(for: app, to: false)
                    logger.info("Reset \(app.name) to 100% (unmuted)")
                } else {
                    audioEngine.setVolumeForInactive(identifier: identifier, to: 1.0)
                    audioEngine.setMuteForInactive(identifier: identifier, to: false)
                    logger.info("Reset inactive app \(identifier) to 100% (unmuted)")
                }
            }
        }
    }

    // MARK: - AirPlay Sync Actions

    /// Set the manual sync offset for one or more output devices.
    /// URL format: homewide://set-sync-offset?device=<uid-or-name>&ms=<int>[&device=...&ms=...]
    /// Ordered device/ms pairs, parsed like set-volumes. ms is clamped to -2000...3000 and 0 clears the offset.
    /// `device` matches the UID exactly first, then a case-insensitive name, then the friendly
    /// title (for example "AirPlay speaker"). A pair with a missing or non-numeric ms is ignored.
    private func handleSetSyncOffset(queryItems: [URLQueryItem]) {
        var pairs: [(device: String, ms: Int)] = []
        var currentDevice: String?

        for item in queryItems {
            switch item.name.lowercased() {
            case "device":
                if let previous = currentDevice {
                    logger.warning("set-sync-offset: device '\(previous)' without ms parameter")
                }
                currentDevice = item.value
            case "ms":
                guard let device = currentDevice else {
                    logger.warning("set-sync-offset: ms parameter without preceding device")
                    continue
                }
                guard let msStr = item.value, let ms = Int(msStr) else {
                    logger.warning("set-sync-offset: invalid ms '\(item.value ?? "nil")' for device \(device)")
                    currentDevice = nil
                    continue
                }
                pairs.append((device, ms))
                currentDevice = nil
            default:
                continue
            }
        }

        if let trailing = currentDevice {
            logger.warning("set-sync-offset: trailing device '\(trailing)' without ms parameter")
        }

        guard !pairs.isEmpty else {
            logger.error("set-sync-offset: No valid device/ms pairs found")
            return
        }

        for (identifier, ms) in pairs {
            guard let device = findDevice(by: identifier) else {
                logger.warning("set-sync-offset: device not found '\(identifier)'")
                continue
            }
            let clamped = SyncOffsetFormat.clamp(ms)
            audioEngine.setDeviceSyncOffset(deviceUID: device.uid, ms: clamped)
            logger.info("Set sync offset for \(device.name) to \(clamped) ms")
        }
    }

    /// Clear the manual sync offset for one device, or for every device.
    /// URL format: homewide://reset-sync-offset?device=<uid-or-name> or homewide://reset-sync-offset (all)
    /// Listens and sets the timing of the AirPlay speaker, or sets it to `ms` for this connection.
    private func handleSyncAirPlay(queryItems: [URLQueryItem]) {
        guard let text = queryItems.first(where: { $0.name == "ms" })?.value else {
            audioEngine.syncAirPlay(ms: nil)
            return
        }
        guard let ms = SyncOffsetFormat.parse(text) else {
            logger.error("sync-airplay: ms is not a whole number")
            return
        }
        audioEngine.syncAirPlay(ms: ms)
    }

    private func handleResetSyncOffset(queryItems: [URLQueryItem]) {
        let identifiers = queryItems
            .filter { $0.name.lowercased() == "device" }
            .compactMap { $0.value }

        if identifiers.isEmpty {
            audioEngine.resetDeviceSyncOffset(deviceUID: nil)
            logger.info("Reset all sync offsets")
            return
        }

        for identifier in identifiers {
            guard let device = findDevice(by: identifier) else {
                logger.warning("reset-sync-offset: device not found '\(identifier)'")
                continue
            }
            audioEngine.resetDeviceSyncOffset(deviceUID: device.uid)
            logger.info("Reset sync offset for \(device.name)")
        }
    }

    /// Turn AirPlay delay alignment on or off.
    /// URL format: homewide://set-airplay-align?enabled=<true|false|1|0|yes|no|toggle>
    private func handleSetAirPlayAlign(queryItems: [URLQueryItem]) {
        guard let value = queryItems.first(where: { $0.name.lowercased() == "enabled" })?.value else {
            logger.error("set-airplay-align: missing enabled parameter")
            return
        }

        let enabled: Bool
        if value.lowercased() == "toggle" {
            enabled = !audioEngine.settingsManager.appSettings.alignAirPlayOutputs
        } else if let parsed = parseBool(value) {
            enabled = parsed
        } else {
            logger.error("set-airplay-align: invalid enabled value '\(value)'")
            return
        }
        audioEngine.setAlignAirPlayOutputs(enabled)
        logger.info("Set AirPlay alignment to \(enabled)")
    }

    /// Choose where audio plays: the Mac speakers, the AirPlay speaker, or both. Without `app` it sets the global
    /// choice; with `app` it sets that app's own choice, and `reset=1` takes the app back to the global choice.
    /// More than one output means Multi, one means Single. Each `device` (UID or name) adds another output such as a Bluetooth speaker; an empty `device=` removes
    /// them all, and leaving it out keeps them.
    /// URL format: homewide://set-outputs?mac=<bool>&airplay=<bool>[&device=<uid or name>...][&app=<bundle id>[&reset=1]]
    private func handleSetOutputs(queryItems: [URLQueryItem]) {
        func value(_ name: String) -> String? { queryItems.first { $0.name.lowercased() == name }?.value }
        let global = audioEngine.settingsManager.appSettings
        let app = value("app")
        // A closed app can be set up in advance, as long as it is installed or already has a choice.
        if let app, !BrowserTab.isTab(app), findApp(by: app) == nil, audioEngine.settingsManager.outputOverride(for: app) == nil,
           NSWorkspace.shared.urlForApplication(withBundleIdentifier: app) == nil {
            logger.error("set-outputs: app not found '\(app)'")
            return
        }
        if let app, value("reset").flatMap(parseBool) == true {
            audioEngine.setOutputOverride(identifier: app, nil)
            logger.info("Reset outputs for \(app)")
            return
        }
        let current = app.flatMap { audioEngine.settingsManager.outputOverride(for: $0) }
            ?? global.globalOutputs
        let mac = value("mac").flatMap(parseBool) ?? current.mac
        let airPlay = value("airplay").flatMap(parseBool) ?? current.airPlay
        let requested = queryItems.filter { $0.name.lowercased() == "device" }.map { $0.value ?? "" }
        var devices = requested.isEmpty ? current.devices : []
        for identifier in requested where !identifier.isEmpty {
            guard let device = findDevice(by: identifier) else {
                logger.error("set-outputs: device not found '\(identifier)'")
                return
            }
            devices.insert(device.uid)
        }
        guard mac || airPlay || !devices.isEmpty else {
            logger.error("set-outputs: at least one output must stay on")
            return
        }
        let choice = AppOutputOverride(mac: mac, airPlay: airPlay, devices: devices)
        if let app {
            audioEngine.setOutputOverride(identifier: app, choice)
        } else {
            audioEngine.setGlobalOutputs(choice)
        }
        logger.info("Set outputs mac=\(mac) airplay=\(airPlay) devices=\(devices.count) for \(app ?? "everything")")
    }

    // MARK: - Helpers

    /// Find an output device by UID (exact), then case-insensitive name, then friendly title.
    private func findDevice(by identifier: String) -> AudioDevice? {
        let devices = audioEngine.outputDevices
        if let exact = devices.first(where: { $0.uid == identifier }) { return exact }
        if let byName = devices.first(where: { $0.name.caseInsensitiveCompare(identifier) == .orderedSame }) { return byName }
        return devices.first { DeviceDisplayName.title(for: $0).caseInsensitiveCompare(identifier) == .orderedSame }
    }

    /// Find an app by bundle ID or persistence identifier
    private func findApp(by identifier: String) -> AudioApp? {
        audioEngine.apps.first { $0.persistenceIdentifier == identifier }
    }

    /// Parse boolean from string (supports true/false, 1/0, yes/no)
    private func parseBool(_ value: String) -> Bool? {
        switch value.lowercased() {
        case "true", "1", "yes": return true
        case "false", "0", "no": return false
        default: return nil
        }
    }
}
