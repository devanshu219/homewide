// FineTune/Views/Settings/SettingsRootView.swift
import SwiftUI

/// Which Settings page is showing, so the popup can open a certain one.
@Observable
@MainActor
final class SettingsNavigation {
    static let shared = SettingsNavigation()
    var section: SettingsRootView.Section = .general
    /// The app whose equalizer the menu asked for.
    var equalizerAppID: String?
}

@MainActor
struct SettingsRootView: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine
    @Bindable var deviceVolumeMonitor: DeviceVolumeMonitor
    @Bindable var accessibility: AccessibilityPermissionService
    @Bindable var mediaKeyStatus: MediaKeyStatus
    let mediaKeyMonitor: MediaKeyMonitor
    let shortcutsRegistry: ShortcutsRegistry
    @ObservedObject var updateManager: UpdateManager

    enum Section: String, Hashable, CaseIterable, Identifiable {
        case general, speakers, equalizer, audio, shortcuts, report, about
        var id: Self { self }
    }

    @Bindable private var navigation = SettingsNavigation.shared

    var body: some View {
        TabView(selection: $navigation.section) {
            GeneralTab(
                settings: settings,
                audioEngine: audioEngine,
                updateManager: updateManager,
                onResetAll: {
                    audioEngine.handleSettingsReset()
                    deviceVolumeMonitor.setSystemFollowDefault()
                }
            )
            .tabItem { Label("General", systemImage: "gearshape") }
            .tag(Section.general)

            SpeakersTab(audioEngine: audioEngine, deviceVolumeMonitor: deviceVolumeMonitor)
                .tabItem { Label("Speakers", systemImage: "hifispeaker") }
                .tag(Section.speakers)

            EqualizerTab(audioEngine: audioEngine)
                .tabItem { Label("Equalizer", systemImage: "slider.vertical.3") }
                .tag(Section.equalizer)

            AudioTab(
                settings: settings,
                audioEngine: audioEngine,
                deviceVolumeMonitor: deviceVolumeMonitor
            )
            .tabItem { Label("Audio", systemImage: "speaker.wave.2") }
            .tag(Section.audio)

            ShortcutsTab(
                settings: settings,
                accessibility: accessibility,
                mediaKeyStatus: mediaKeyStatus,
                mediaKeyMonitor: mediaKeyMonitor,
                shortcutsRegistry: shortcutsRegistry
            )
            .tabItem { Label("Shortcuts", systemImage: "command") }
            .tag(Section.shortcuts)

            ReportTab()
                .tabItem { Label("Report", systemImage: "exclamationmark.bubble") }
                .tag(Section.report)

            AboutTab()
                .tabItem { Label("About", systemImage: "info.circle") }
                .tag(Section.about)
        }
        .frame(width: 720, height: 560)
        .preferredColorScheme(settings.appSettings.appearance.swiftUIColorScheme)
        .background(WindowAppearanceBridge(appearance: settings.appSettings.appearance.nsAppearance))
        .background(WindowTitleBridge(title: "Homewide Settings"))
        // Open on the active Space (also over a full-screen app) and in front. See SettingsWindowSpaceBridge.
        .background(SettingsWindowSpaceBridge())
    }
}
