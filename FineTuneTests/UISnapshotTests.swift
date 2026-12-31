// FineTuneTests/UISnapshotTests.swift
//
// Renders the real SwiftUI views of the app to PNG files with mock data, in light and dark.
// Each test writes <FT_SNAPSHOT_DIR>/<scene>-<light|dark>.png, and does nothing (passes) when
// FT_SNAPSHOT_DIR is not set. No screen capture, no permissions, no audio. See SNAPSHOT-HOWTO.md.

import AppKit
import AudioToolbox
import SwiftUI
import Testing
@testable import FineTune

private let popupWidth: CGFloat = MenuBarPopupSize.comfortable.dimensions.width

@Suite("UI snapshots", .serialized)
@MainActor
struct UISnapshotTests {

    // MARK: - Helpers

    /// Wraps content in the same padded dark-glass container the popup uses, for component scenes.
    private func popupSurface<C: View>(width: CGFloat = popupWidth, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) { content() }
            .padding(MenuBarPopupSize.comfortable.dimensions.contentPadding)
            .frame(width: width)
            .darkGlassBackground()
    }

    private func finish(_ results: [UISnapshot.Result], _ scene: String, minimumVariation: Double = 0.004) {
        UISnapshot.expectNotBlank(results, scene: scene, minimumVariation: minimumVariation)
    }

    private func popupScene(
        _ scene: String,
        size: MenuBarPopupSize = .comfortable,
        permission: AudioCapturePermissionStatus = .authorized,
        withApps: Bool = true,
        drive: (@MainActor (NSHostingView<AnyView>, SnapshotWorld) async -> Void)? = nil
    ) async throws {
        guard UISnapshot.isEnabled else { return }
        var all: [UISnapshot.Result] = []
        for appearance in SnapshotAppearance.allCases {
            let world = SnapshotWorld(appearance: appearance, permissionStatus: permission)
            defer { world.cleanUp() }
            world.installStandardDevices()
            if withApps { world.installStandardApps() }
            var s = world.settings.appSettings
            s.popupSize = size
            world.settings.updateAppSettings(s)

            let results = try await UISnapshot.render(
                scene: scene,
                sizing: .width(size.dimensions.width),
                appearances: [appearance],
                settle: .milliseconds(500),
                prepare: { host, _, _ in
                    // The test host's own activation refresh can overwrite the injected state; pin it.
                    world.permission.status = permission
                    if let drive { await drive(host, world) }
                },
                content: { _ in world.makePopup().background(Color(white: appearance == .dark ? 0.2 : 0.86)) }
            )
            all += results
        }
        finish(all, scene)
    }

    // MARK: - Menu bar popup (the real MenuBarPopupView)

    @Test("popup: main (output devices, apps)")
    func popupMain() async throws {
        try await popupScene("popup-main")
    }

    @Test("popup: compact size")
    func popupCompact() async throws {
        try await popupScene("popup-compact", size: .compact)
    }

    @Test("popup: spacious size")
    func popupSpacious() async throws {
        try await popupScene("popup-spacious", size: .spacious)
    }

    @Test("popup: permission banner (denied)")
    func popupPermissionDenied() async throws {
        try await popupScene("popup-permission-denied", permission: .denied, withApps: false)
    }

    @Test("popup: permission banner (not asked yet)")
    func popupPermissionUnknown() async throws {
        try await popupScene("popup-permission-unknown", permission: .unknown, withApps: false)
    }

    @Test("popup: no apps playing")
    func popupEmpty() async throws {
        try await popupScene("popup-empty-apps", withApps: false)
    }

    /// Opens the options of one app through its output button.
    private func openOptions(_ host: NSHostingView<AnyView>, index: Int = 0) async {
        if !SnapshotDriver.press(any: ["Outputs for"], in: host, exact: false, index: index) {
            Issue.record("Could not open an app's options. Elements: \(SnapshotDriver.dump(host).prefix(60))")
        }
        await UISnapshot.pump(.milliseconds(700))
    }

    @Test("popup: an app's speakers and boost open")
    func popupAppOptions() async throws {
        try await popupScene("popup-app-options") { host, world in
            // Room for the open options without scrolling.
            for uid in [SnapshotWorld.Dev.display, SnapshotWorld.Dev.usb] { world.settings.toggleOutputDeviceHidden(uid: uid) }
            for info in world.settings.getPinnedAppInfo() { world.engine.unpinApp(info.persistenceIdentifier) }
            await UISnapshot.pump(.milliseconds(300))
            await openOptions(host)
        }
    }

    @Test("popup: a browser's tabs, one with speakers of its own")
    func popupTabs() async throws {
        try await popupScene("popup-tabs", withApps: false) { _, world in
            for uid in [SnapshotWorld.Dev.display, SnapshotWorld.Dev.usb] { world.settings.toggleOutputDeviceHidden(uid: uid) }
            for info in world.settings.getPinnedAppInfo() { world.engine.unpinApp(info.persistenceIdentifier) }
            let link = TabLink()
            let tabs = BrowserTabs(link: link, findBrowser: { _ in "com.google.Chrome" }, makePlayer: { _ in nil })
            world.engine.browserTabs = tabs
            tabs.attach(world.engine)
            link.onOpen?(1, 1)
            await UISnapshot.pump(.milliseconds(200))
            link.onMessage?(1, TabMessage(type: "state", id: "7.0", title: "Lofi beats to work to, live all day and all night", site: "youtube.com", playing: true, volume: 0.6))
            link.onMessage?(1, TabMessage(type: "state", id: "8.0", title: "Morning news", site: "news.example", playing: false, volume: 1))
            world.engine.setOutputOverride(identifier: "homewide.tab.com.google.Chrome.7.0", AppOutputOverride(mac: false, airPlay: true))
            await UISnapshot.pump(.milliseconds(500))
        }
    }

    @Test("popup: several speakers for everything")
    func popupMulti() async throws {
        try await popupScene("popup-multi") { _, world in
            world.playOnHomePodAndMac()
            await UISnapshot.pump(.milliseconds(500))
        }
    }

    @Test("settings: Speakers tab")
    func settingsSpeakers() async throws {
        try await settingsScene("settings-speakers") { world in
            AnyView(SpeakersTab(audioEngine: world.engine, deviceVolumeMonitor: world.volumeMonitor))
        }
    }

    @Test("settings: Equalizer tab")
    func settingsEqualizer() async throws {
        try await settingsScene("settings-equalizer") { world in AnyView(EqualizerTab(audioEngine: world.engine)) }
    }

    @Test("debug: accessibility tree probe")
    func axProbe() async throws {
        guard UISnapshot.isEnabled, ProcessInfo.processInfo.environment["FT_SNAPSHOT_AXPROBE"] != nil else { return }
        var lines: [String] = []
        let world = SnapshotWorld(appearance: .dark)
        world.installStandardDevices(); world.installStandardApps()
        _ = try await UISnapshot.render(scene: "axprobe", sizing: .width(popupWidth), appearances: [.dark], prepare: { host, window, _ in
            lines.append("enabled before: \(NSApp.isAccessibilityEnabled())")
            let els0 = SnapshotDriver.elements(in: host)
            lines.append("elements before: \(els0.count)")
            NSApp.accessibilitySetValue(true as NSNumber, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
            NSApp.accessibilitySetValue(true as NSNumber, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
            await UISnapshot.pump(.milliseconds(800))
            let els = SnapshotDriver.elements(in: host)
            lines.append("elements after: \(els.count)")
            lines.append("pressed settings: \(SnapshotDriver.press(any: ["Settings"], in: host))")
            await UISnapshot.pump(.milliseconds(800))
            lines.append("== after ==")
            lines += SnapshotDriver.dump(host)
            for e in els.prefix(400) {
                lines.append("\(type(of: e)) :: \(SnapshotDriver.texts(of: e))")
            }
        }, content: { _ in world.makePopup() })
        try lines.joined(separator: "\n").write(to: UISnapshot.outputDirectory!.appendingPathComponent("axprobe.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: - Rows

    @Test("rows: app rows (volume, mute, boost, two outputs, long name, EQ open, inactive)")
    func rowsApps() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "rows-apps", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            world.installStandardDevices()
            world.installStandardApps()
            return AppRowsScene(world: world)
        }
        finish(results, "rows-apps")
    }

    @Test("rows: output device rows")
    func rowsOutputDevices() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "rows-output-devices", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            world.installStandardDevices()
            return popupSurface {
                SectionHeader(title: "Output Devices")
                ForEach(Array(world.outputs.enumerated()), id: \.element.uid) { index, device in
                    DeviceRow(
                        device: device,
                        isDefault: index == 0,
                        volume: world.volumeProvider.volumes[device.id] ?? 1,
                        isMuted: world.volumeProvider.muteStates[device.id] ?? false,
                        volumeBackend: world.volumeProvider.tiers[device.id] ?? .hardware,
                        onSetDefault: {}, onVolumeChange: { _ in }, onMuteToggle: {},
                        autoEQProfileName: index == 2 ? "Beats Studio Pro" : nil,
                        autoEQEnabled: index == 2,
                        onAutoEQToggle: device.supportsAutoEQ ? { _ in } : nil,
                        autoEQProfileManager: device.supportsAutoEQ ? world.profileManager : nil,
                        onAutoEQSelect: device.supportsAutoEQ ? { _ in } : nil,
                        onAutoEQImport: device.supportsAutoEQ ? {} : nil,
                        onAutoEQToggleFavorite: device.supportsAutoEQ ? { _ in } : nil,
                        isFocused: index == 3,
                        syncDelayMs: index == 1 ? 120 : nil
                    )
                }
            }
        }
        finish(results, "rows-output-devices")
    }

    @Test("rows: input device rows")
    func rowsInputDevices() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "rows-input-devices", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            world.installStandardDevices()
            return popupSurface {
                SectionHeader(title: "Input Devices")
                ForEach(Array(world.inputs.enumerated()), id: \.element.uid) { index, device in
                    InputDeviceRow(
                        device: device, isDefault: index == 0,
                        volume: [0.7, 0.4, 1.0][index], isMuted: index == 1,
                        onSetDefault: {}, onVolumeChange: { _ in }, onMuteToggle: {},
                        isFocused: index == 2
                    )
                }
            }
        }
        finish(results, "rows-input-devices")
    }

    @Test("rows: paired Bluetooth devices")
    func rowsPairedBluetooth() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "rows-paired-bluetooth", sizing: .width(popupWidth)) { _ in
            popupSurface {
                SectionHeader(title: "Paired Bluetooth")
                PairedDeviceRow(device: PairedBluetoothDevice(id: "aa", name: "Sony WH-1000XM5",
                                                              icon: SnapshotIcons.symbol("headphones")),
                                isConnecting: false, errorMessage: nil, onConnect: {})
                PairedDeviceRow(device: PairedBluetoothDevice(id: "bb", name: "AirPods Pro",
                                                              icon: SnapshotIcons.symbol("airpodspro")),
                                isConnecting: true, errorMessage: nil, onConnect: {})
                PairedDeviceRow(device: PairedBluetoothDevice(id: "cc", name: "Robin's Beats Studio Pro Wireless Headphones (Bluetooth)",
                                                              icon: SnapshotIcons.symbol("headphones")),
                                isConnecting: false, errorMessage: "Connection failed", onConnect: {})
            }
        }
        finish(results, "rows-paired-bluetooth")
    }

    @Test("rows: edit mode rows (device priority, hide/pin apps)")
    func rowsEditMode() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "rows-edit-mode", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            world.installStandardDevices()
            world.installStandardApps()
            return popupSurface {
                SectionHeader(title: "Output Devices")
                ForEach(Array(world.outputs.prefix(4).enumerated()), id: \.element.uid) { index, device in
                    DeviceEditRow(
                        device: device, priorityIndex: index, isDefault: index == 0, isInputDevice: false,
                        deviceCount: 4, isExpanded: index == 1, isHidden: index == 3,
                        onReorder: { _ in }, onToggleExpand: {}, onToggleHidden: {}
                    ) {
                        if index == 1 {
                            DeviceDetailSheet(
                                device: device, transportType: .airPlay, autoDetectedTier: .hardware,
                                currentOverride: nil, onOverrideChange: { _ in }, onDismiss: {}
                            )
                        }
                    }
                }
                SectionHeader(title: "Apps")
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 4), GridItem(.flexible(), spacing: 4)], spacing: 4) {
                    ForEach(Array(world.apps.prefix(6).enumerated()), id: \.element.id) { index, app in
                        AppEditRow(icon: app.icon, name: app.name, isIgnored: index == 2, isPinned: index == 0,
                                   onToggleVisibility: {}, onTogglePin: {})
                    }
                }
            }
        }
        finish(results, "rows-edit-mode")
    }

    // MARK: - Panels and sheets

    @Test("EQ panel")
    func eqPanel() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "eq-panel", sizing: .width(popupWidth)) { _ in
            EQPanelScene()
        }
        finish(results, "eq-panel")
    }

    @Test("device detail sheet")
    func deviceDetailSheet() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "device-detail-sheet", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            world.installStandardDevices()
            let bt = world.outputs[2]
            let usb = world.outputs[4]
            return popupSurface {
                DeviceDetailSheet(device: bt, transportType: .bluetooth, autoDetectedTier: .hardware,
                                  currentOverride: nil, onOverrideChange: { _ in }, onDismiss: {})
                DeviceDetailSheet(device: world.outputs[1], transportType: .airPlay, autoDetectedTier: .hardware,
                                  currentOverride: .software, onOverrideChange: { _ in }, onDismiss: {},
                                  syncOffsetMs: 40, appliedSyncDelayMs: 120, syncDelayClamped: false,
                                  onSyncOffsetChange: { _ in }, onSyncOffsetReset: {})
                DeviceDetailSheet(device: usb, transportType: .usb, autoDetectedTier: .software,
                                  currentOverride: nil, onOverrideChange: { _ in }, onDismiss: {})
            }
        }
        finish(results, "device-detail-sheet")
    }

    @Test("AutoEQ picker button and search panel")
    func autoEQ() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "autoeq-panel", sizing: .width(popupWidth)) { appearance in
            let world = SnapshotWorld(appearance: appearance)
            let favorites = Set(world.profileManager.catalogEntries.prefix(4).map(\.id))
            return AutoEQScene(manager: world.profileManager, favorites: favorites)
        }
        finish(results, "autoeq-panel")
    }

    @Test("permission banner")
    func permissionBanner() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "permission-banner", sizing: .width(popupWidth)) { appearance in
            let denied = AudioRecordingPermission(); denied.status = .denied
            let unknown = AudioRecordingPermission(); unknown.status = .unknown
            return popupSurface {
                SectionHeader(title: "Apps")
                PermissionBannerView(permission: unknown)
                Divider()
                PermissionBannerView(permission: denied)
            }
        }
        finish(results, "permission-banner")
    }

    @Test("AirPlay helper row and sync offset")
    func airPlayHelper() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "airplay-helper", sizing: .width(popupWidth)) { _ in
            popupSurface {
                AirPlayHelperRow(onOpenSoundSettings: {})
                Divider()
                SyncOffsetControl(offsetMs: 40, appliedDelayMs: 120, isClamped: false, onChange: { _ in }, onReset: {})
                SyncOffsetControl(offsetMs: 0, appliedDelayMs: nil, isClamped: false, onChange: { _ in }, onReset: {})
            }
        }
        finish(results, "airplay-helper")
    }

    @Test("controls gallery (sliders, toggles, buttons, pickers, segmented controls, badges)")
    func controlsGallery() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "controls-gallery", sizing: .width(popupWidth)) { _ in
            ControlsGalleryScene()
        }
        finish(results, "controls-gallery")
    }

    // MARK: - Settings window

    private func settingsScene(_ scene: String, _ build: @escaping (SnapshotWorld) -> AnyView) async throws {
        guard UISnapshot.isEnabled else { return }
        var all: [UISnapshot.Result] = []
        for appearance in SnapshotAppearance.allCases {
            let world = SnapshotWorld(appearance: appearance)
            defer { world.cleanUp() }
            world.installStandardDevices()
            world.installStandardApps()
            all += try await UISnapshot.render(
                scene: scene, sizing: .fixed(CGSize(width: 720, height: 560)), appearances: [appearance],
                settle: .milliseconds(500)
            ) { _ in
                build(world)
                    .frame(width: 720, height: 560)
                    .preferredColorScheme(appearance.colorScheme)
            }
        }
        finish(all, scene)
    }

    @Test("settings: whole window (first tab)")
    func settingsRoot() async throws {
        try await settingsScene("settings-window") { world in
            AnyView(SettingsRootView(
                settings: world.settings, audioEngine: world.engine, deviceVolumeMonitor: world.volumeMonitor,
                accessibility: world.accessibility, mediaKeyStatus: world.mediaKeyStatus,
                mediaKeyMonitor: world.mediaKeyMonitor, shortcutsRegistry: world.shortcutsRegistry,
                updateManager: world.updateManager))
        }
    }

    @Test("settings: General tab")
    func settingsGeneral() async throws {
        try await settingsScene("settings-general") { world in
            AnyView(GeneralTab(settings: world.settings, audioEngine: world.engine, updateManager: world.updateManager, onResetAll: {}))
        }
    }

    @Test("settings: Audio tab")
    func settingsAudio() async throws {
        try await settingsScene("settings-audio") { world in
            AnyView(AudioTab(settings: world.settings, audioEngine: world.engine, deviceVolumeMonitor: world.volumeMonitor))
        }
    }

    @Test("settings: Shortcuts tab")
    func settingsShortcuts() async throws {
        try await settingsScene("settings-shortcuts") { world in
            AnyView(ShortcutsTab(settings: world.settings, accessibility: world.accessibility,
                                 mediaKeyStatus: world.mediaKeyStatus, mediaKeyMonitor: world.mediaKeyMonitor,
                                 shortcutsRegistry: world.shortcutsRegistry))
        }
    }

    @Test("settings: Report tab")
    func settingsReport() async throws {
        try await settingsScene("settings-report") { _ in AnyView(ReportTab()) }
    }

    @Test("settings: About tab")
    func settingsAbout() async throws {
        try await settingsScene("settings-about") { _ in AnyView(AboutTab()) }
    }

    // MARK: - HUD

    private func hudScene(_ scene: String, _ build: @escaping () -> AnyView) async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: scene, sizing: .natural) { _ in
            // The HUD floats over arbitrary content; give it a wallpaper-like gradient to sit on.
            ZStack {
                LinearGradient(colors: [Color(red: 0.25, green: 0.45, blue: 0.75), Color(red: 0.85, green: 0.55, blue: 0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                build().padding(32)
            }
            .fixedSize()
        }
        finish(results, scene)
    }

    @Test("HUD: Tahoe style")
    func hudTahoe() async throws {
        try await hudScene("hud-tahoe") { AnyView(TahoeStyleHUD(sliderFraction: 0.62, mute: false, deviceName: "MacBook Pro Speakers")) }
    }

    @Test("HUD: Tahoe style muted")
    func hudTahoeMuted() async throws {
        try await hudScene("hud-tahoe-muted") { AnyView(TahoeStyleHUD(sliderFraction: 0.4, mute: true, deviceName: "MacBook Pro Speakers")) }
    }

    @Test("HUD: Tahoe style long device name")
    func hudTahoeLong() async throws {
        try await hudScene("hud-tahoe-long-name") {
            AnyView(TahoeStyleHUD(sliderFraction: 0.85, mute: false,
                                  deviceName: "Robin's Beats Studio Pro Wireless Headphones (Bluetooth)"))
        }
    }

    @Test("HUD: Classic style")
    func hudClassic() async throws {
        try await hudScene("hud-classic") { AnyView(ClassicStyleHUD(sliderFraction: 0.62, mute: false)) }
    }

    @Test("HUD: Classic style muted")
    func hudClassicMuted() async throws {
        try await hudScene("hud-classic-muted") { AnyView(ClassicStyleHUD(sliderFraction: 0.4, mute: true)) }
    }

    // MARK: - Menu bar icon

    @Test("menu bar icon styles")
    func menuBarIcons() async throws {
        guard UISnapshot.isEnabled else { return }
        let results = try await UISnapshot.render(scene: "menubar-icons", sizing: .natural) { _ in
            MenuBarIconsScene()
        }
        // Small icons on a flat strip: a low variation is expected.
        finish(results, "menubar-icons", minimumVariation: 0.0005)
    }
}

// MARK: - Scene views

/// Several app rows laid out like the popup's apps section, driven by the mock engine.
private struct AppRowsScene: View {
    let world: SnapshotWorld
    @State private var expandedID: String? = "com.apple.Safari"

    var body: some View {
        let devices = world.outputs
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SectionHeader(title: "Apps")
            ForEach(Array(world.apps.enumerated()), id: \.element.id) { index, app in
                if app.id == 3106 {
                    InactiveAppRow(
                        appInfo: PinnedAppInfo(persistenceIdentifier: app.persistenceIdentifier, displayName: app.name, bundleID: app.bundleID),
                        icon: app.icon, volume: 0.9, devices: devices, selectedDeviceUID: SnapshotWorld.Dev.usb,
                        isFollowingDefault: false, defaultDeviceUID: SnapshotWorld.Dev.speakers,
                        deviceSelectionMode: .single, isMuted: false, boost: .x1,
                        onBoostChange: { _ in }, onVolumeChange: { _ in }, onMuteChange: { _ in },
                        onDeviceSelected: { _ in }, onEQChange: { _ in },
                        isEQExpanded: false, onEQToggle: {}
                    )
                } else {
                    AppRow(
                        app: app,
                        volume: world.engine.getVolume(for: app),
                        audioLevel: world.taps[app.id]?.audioLevel ?? 0,
                        devices: devices,
                        selectedDeviceUID: world.engine.getDeviceUID(for: app) ?? SnapshotWorld.Dev.speakers,
                        selectedDeviceUIDs: world.engine.getSelectedDeviceUIDs(for: app),
                        isFollowingDefault: index == 1,
                        defaultDeviceUID: SnapshotWorld.Dev.speakers,
                        deviceSelectionMode: world.engine.getDeviceSelectionMode(for: app),
                        isMuted: world.engine.getMute(for: app),
                        boost: world.engine.getBoost(for: app),
                        onVolumeChange: { _ in }, onMuteChange: { _ in }, onDeviceSelected: { _ in },
                        eqSettings: EQSettings(bandGains: [4, 3, 1, 0, -1, 0, 1, 2, 3, 2], isEnabled: true),
                        userPresets: [UserEQPreset(id: UUID(), name: "My Bass Boost",
                                                   settings: EQSettings(bandGains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0], isEnabled: true),
                                                   createdAt: Date())],
                        isEQExpanded: expandedID == app.persistenceIdentifier,
                        onEQToggle: {},
                        isFocused: index == 3
                    )
                }
            }
        }
        .padding(MenuBarPopupSize.comfortable.dimensions.contentPadding)
        .frame(width: popupWidth)
        .darkGlassBackground()
    }
}

private struct EQPanelScene: View {
    @State private var settings = EQSettings(bandGains: [4, 3, 1, 0, -1, 0, 1, 2, 3, 2], isEnabled: true)
    @State private var flat = EQSettings()
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            EQPanelView(
                settings: $settings,
                userPresets: [UserEQPreset(id: UUID(), name: "My Bass Boost",
                                           settings: EQSettings(bandGains: [6, 5, 3, 1, 0, 0, 0, 0, 0, 0], isEnabled: true),
                                           createdAt: Date())],
                onPresetSelected: { _ in }, onUserPresetSelected: { _ in }, onSettingsChanged: { _ in },
                onSavePreset: { _, _ in }, onDeleteUserPreset: { _ in }, onRenameUserPreset: { _, _ in }
            )
            Divider()
            EQPanelView(
                settings: $flat, userPresets: [],
                onPresetSelected: { _ in }, onUserPresetSelected: { _ in }, onSettingsChanged: { _ in },
                onSavePreset: { _, _ in }, onDeleteUserPreset: { _ in }, onRenameUserPreset: { _, _ in }
            )
        }
        .padding(MenuBarPopupSize.comfortable.dimensions.contentPadding)
        .frame(width: popupWidth)
        .darkGlassBackground()
    }
}

private struct AutoEQScene: View {
    let manager: AutoEQProfileManager
    let favorites: Set<String>
    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack {
                Text("AutoEQ button states").font(DesignTokens.Typography.caption)
                Spacer()
                AutoEQPicker(profileManager: manager, profileName: nil, selection: nil, favoriteIDs: favorites,
                             onSelect: { _ in }, onImport: {}, onToggleFavorite: { _ in }, importError: nil)
                AutoEQPicker(profileManager: manager, profileName: "Beats Studio Pro",
                             selection: AutoEQSelection(profileID: "x", isEnabled: true), favoriteIDs: favorites,
                             onSelect: { _ in }, onImport: {}, onToggleFavorite: { _ in }, importError: nil,
                             isCorrectionEnabled: true, onCorrectionToggle: { _ in })
            }
            Divider()
            AutoEQSearchPanel(
                profileManager: manager, favoriteIDs: favorites, selectedProfileID: nil,
                onSelect: { _ in }, onDismiss: {}, onImport: {}, onToggleFavorite: { _ in },
                importErrorMessage: nil, isCorrectionEnabled: false, onCorrectionToggle: { _ in },
                preampEnabled: true, onPreampToggle: {}
            )
            .frame(width: 260)
        }
        .padding(MenuBarPopupSize.comfortable.dimensions.contentPadding)
        .frame(width: popupWidth, alignment: .leading)
        .darkGlassBackground()
    }
}

private struct ControlsGalleryScene: View {
    @State private var slider = 0.65
    @State private var boosted = 1.4
    @State private var mode = DeviceSelectionMode.single
    @State private var multi = DeviceSelectionMode.multi
    @State private var percent = 72
    @State private var hud = HUDStyle.tahoe
    @State private var icon = MenuBarIconStyle.speaker
    @State private var theme = AppearancePreference.system
    @State private var size = MenuBarPopupSize.comfortable
    @State private var settingsVolume: Float = 0.6
    @State private var toggleOn = true
    @State private var toggleOff = false
    @State private var picker = 1

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            Group {
                Text("Sliders and meters").font(DesignTokens.Typography.caption)
                LiquidGlassSlider(value: $slider)
                LiquidGlassSlider(value: $boosted, in: 0...2, showUnityMarker: true)
                HStack(spacing: 12) {
                    VUMeter(level: 0.7)
                    VUMeter(level: 0.2, isMuted: true)
                    EditablePercentage(percentage: $percent, range: 0...100)
                    BoostChevrons(level: .x2, onTap: {})
                    BoostChevrons(level: .x1, onTap: {})
                }
            }
            Divider()
            Group {
                Text("Buttons and badges").font(DesignTokens.Typography.caption)
                HStack(spacing: 12) {
                    MuteButton(isMuted: false, levelFraction: 0.8, action: {})
                    MuteButton(isMuted: true, action: {})
                    InputMuteButton(isMuted: false, action: {})
                    InputMuteButton(isMuted: true, action: {})
                    DeviceBadge(icon: SnapshotIcons.symbol("laptopcomputer"), isSelected: true)
                    DeviceBadge(icon: SnapshotIcons.symbol("headphones"), isSelected: false)
                    ModeToggle(mode: $mode)
                    ModeToggle(mode: $multi)
                }
                HStack(spacing: 12) {
                    Button("Default") {}
                    Button("Bordered") {}.buttonStyle(.bordered)
                    Button("Prominent") {}.buttonStyle(.borderedProminent).tint(.accentColor)
                    Button("Plain") {}.buttonStyle(.plain)
                    Button("Small") {}.controlSize(.small)
                    Button("Disabled") {}.disabled(true)
                }
            }
            Divider()
            Group {
                Text("System controls").font(DesignTokens.Typography.caption)
                HStack(spacing: 16) {
                    Toggle("On", isOn: $toggleOn)
                    Toggle("Off", isOn: $toggleOff)
                    Toggle("Checkbox", isOn: $toggleOn).toggleStyle(.checkbox)
                    Picker("Menu", selection: $picker) { Text("One").tag(0); Text("Two").tag(1) }.frame(width: 140)
                }
                Picker("Segmented", selection: $picker) { Text("One").tag(0); Text("Two").tag(1); Text("Three").tag(2) }
                    .pickerStyle(.segmented)
                Slider(value: $slider)
                VolumeSlider($settingsVolume)
            }
            Divider()
            Group {
                Text("Settings pickers").font(DesignTokens.Typography.caption)
                HUDStyleSegmentedControl(selection: $hud)
                IconStyleSegmentedControl(selection: $icon)
                ThemeTilePicker(selection: $theme)
                PopupSizeTilePicker(selection: $size)
                HStack {
                    AboutLinkChip(label: "Website", icon: "globe", hoverIcon: "safari", hoverColor: .accentColor,
                                  url: URL(string: "https://example.com")!, isPrimary: true)
                    AboutLinkChip(label: "Support", icon: "heart", hoverIcon: "heart.fill", hoverColor: .pink,
                                  url: URL(string: "https://example.com")!)
                }
            }
        }
        .padding(MenuBarPopupSize.comfortable.dimensions.contentPadding)
        .frame(width: popupWidth, alignment: .leading)
        .darkGlassBackground()
    }
}

private struct MenuBarIconsScene: View {
    private struct Entry: Identifiable { let id: String; let image: MenuBarIconImage }

    private var entries: [Entry] {
        [
            Entry(id: "Default", image: .asset("MenuBarIcon")),
            Entry(id: "Speaker high", image: MenuBarIconState.speakerVolume(.high).image),
            Entry(id: "Speaker mid", image: MenuBarIconState.speakerVolume(.mid).image),
            Entry(id: "Speaker low", image: MenuBarIconState.speakerVolume(.low).image),
            Entry(id: "Muted", image: MenuBarIconState.speakerMuted.image),
            Entry(id: "Device", image: .systemSymbol("headphones")),
            Entry(id: "Waveform", image: .systemSymbol("waveform")),
            Entry(id: "Equalizer", image: .systemSymbol("slider.vertical.3"))
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Natural size, as in the menu bar (22x18 canvas) on a 24 pt bar.
            HStack(spacing: 10) {
                ForEach(entries) { entry in icon(entry.image, scale: 1) }
            }
            .padding(.horizontal, 12)
            .frame(height: 24)
            .background(.bar)
            // Magnified, with captions.
            HStack(alignment: .top, spacing: 14) {
                ForEach(entries) { entry in
                    VStack(spacing: 6) {
                        icon(entry.image, scale: 4)
                        Text(entry.id).font(.caption2).foregroundStyle(.secondary)
                    }
                    .frame(width: 92)
                }
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private func icon(_ image: MenuBarIconImage, scale: CGFloat) -> some View {
        if let ns = image.nsImage() {
            Image(nsImage: ns)
                .renderingMode(.template)
                .resizable()
                .frame(width: ns.size.width * scale, height: ns.size.height * scale)
                .foregroundStyle(.primary)
        } else {
            Image(systemName: "questionmark.square.dashed")
                .frame(width: 22 * scale, height: 18 * scale)
        }
    }
}
