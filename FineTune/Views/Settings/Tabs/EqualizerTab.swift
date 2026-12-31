// FineTune/Views/Settings/Tabs/EqualizerTab.swift
import SwiftUI
import UniformTypeIdentifiers

/// The equalizer of each app, and the correction for headphones and speakers.
@MainActor
struct EqualizerTab: View {
    @Bindable var audioEngine: AudioEngine
    @Bindable private var navigation = SettingsNavigation.shared
    @State private var importError: String?

    private var settings: SettingsManager { audioEngine.settingsManager }

    var body: some View {
        let apps = audioEngine.displayableApps
        let selected = apps.first { $0.id == navigation.equalizerAppID } ?? apps.first
        Form {
            SettingsSection("Equalizer for one app") {
                if let selected {
                    Picker("App", selection: Binding(get: { selected.id }, set: { navigation.equalizerAppID = $0 })) {
                        ForEach(apps) { Text($0.displayName).tag($0.id) }
                    }
                    EqualizerEditor(audioEngine: audioEngine, item: selected).id(selected.id)
                } else {
                    Text("Play something first. The app then shows up here.").foregroundStyle(.secondary)
                }
            }
            let devices = audioEngine.prioritySortedOutputDevices.filter(\.supportsAutoEQ)
            if !devices.isEmpty {
                SettingsSection("Headphone correction") {
                    ForEach(devices) { correction($0) }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func correction(_ device: AudioDevice) -> some View {
        let selection = audioEngine.getAutoEQSelection(for: device.uid)
        let profile = selection.flatMap {
            audioEngine.autoEQProfileManager.profile(for: $0.profileID)?.name ?? audioEngine.autoEQProfileManager.catalogEntry(for: $0.profileID)?.name
        }
        return SettingsRow(DeviceDisplayName.title(for: device), description: profile ?? "No correction") {
            AutoEQPicker(
                profileManager: audioEngine.autoEQProfileManager,
                profileName: profile,
                selection: selection,
                favoriteIDs: settings.favoriteAutoEQProfileIDs,
                onSelect: { audioEngine.setAutoEQProfile(for: device.uid, profileID: $0?.id) },
                onImport: { importProfile(for: device.uid) },
                onToggleFavorite: { id in
                    if settings.isAutoEQFavorite(id: id) { settings.unfavoriteAutoEQProfile(id: id) } else { settings.favoriteAutoEQProfile(id: id) }
                },
                importError: importError,
                isCorrectionEnabled: selection?.isEnabled ?? false,
                onCorrectionToggle: { audioEngine.setAutoEQEnabled(for: device.uid, enabled: $0) },
                preampEnabled: audioEngine.autoEQPreampEnabled,
                onPreampToggle: { audioEngine.setAutoEQPreampEnabled(!audioEngine.autoEQPreampEnabled) }
            )
        }
    }

    private func importProfile(for uid: String) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.plainText]
        panel.message = "Select an AutoEQ ParametricEQ.txt file"
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                if let profile = audioEngine.autoEQProfileManager.importProfile(from: url, name: url.deletingPathExtension().lastPathComponent) {
                    audioEngine.setAutoEQProfile(for: uid, profileID: profile.id)
                    importError = nil
                } else {
                    importError = "Could not read this file. It must be a ParametricEQ.txt from AutoEQ."
                }
            }
        }
    }
}

private struct EqualizerEditor: View {
    let audioEngine: AudioEngine
    let item: DisplayableApp
    @State private var equalizer = EQSettings()

    private var presets: SettingsManager { audioEngine.settingsManager }

    var body: some View {
        EQPanelView(
            settings: $equalizer,
            userPresets: presets.getUserPresets(),
            onPresetSelected: { apply($0.settings.bandGains) },
            onUserPresetSelected: { apply($0.settings.bandGains) },
            onSettingsChanged: save,
            onSavePreset: { presets.createUserPreset(name: $0, settings: $1) },
            onDeleteUserPreset: { presets.deleteUserPreset(id: $0) },
            onRenameUserPreset: { presets.updateUserPreset(id: $0, name: $1) }
        )
        .onAppear {
            if case .active(let app) = item { equalizer = audioEngine.getEQSettings(for: app) }
            else { equalizer = audioEngine.getEQSettingsForInactive(identifier: item.id) }
        }
    }

    /// A preset changes the bands only; whether the equalizer is on stays as it was.
    private func apply(_ gains: [Float]) {
        equalizer.bandGains = gains
        save(equalizer)
    }

    private func save(_ settings: EQSettings) {
        if case .active(let app) = item { audioEngine.setEQSettings(settings, for: app) }
        else { audioEngine.setEQSettingsForInactive(settings, identifier: item.id) }
    }
}
