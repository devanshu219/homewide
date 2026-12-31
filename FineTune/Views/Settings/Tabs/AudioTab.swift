// FineTune/Views/Settings/Tabs/AudioTab.swift
import SwiftUI

@MainActor
struct AudioTab: View {
    @Bindable var settings: SettingsManager
    @Bindable var audioEngine: AudioEngine
    @Bindable var deviceVolumeMonitor: DeviceVolumeMonitor

    /// Memoized sorted output devices for the system-sounds picker.
    @State private var sortedOutputDevices: [AudioDevice] = []

    private var unifiedLoudnessToggleBinding: Binding<Bool> {
        Binding(
            get: {
                settings.appSettings.loudnessCompensationEnabled
                    && settings.appSettings.loudnessEqualizationEnabled
            },
            set: { isEnabled in
                settings.appSettings.setUnifiedLoudnessEnabled(isEnabled)
            }
        )
    }

    var body: some View {
        Form {
            volumeSection
            devicesSection
            airPlaySection
        }
        .formStyle(.grouped)
        .onAppear { updateSortedDevices() }
        .onChange(of: audioEngine.outputDevices) { _, _ in updateSortedDevices() }
        .onChange(of: settings.appSettings.lockInputDevice) { oldValue, newValue in
            if !oldValue && newValue {
                audioEngine.handleInputLockEnabled()
            }
        }
        .onChange(of: settings.appSettings.loudnessCompensationEnabled) { _, newValue in
            audioEngine.setLoudnessCompensationEnabled(newValue)
        }
        .onChange(of: settings.appSettings.loudnessEqualizationEnabled) { _, newValue in
            audioEngine.setLoudnessEqualizationEnabled(newValue)
        }
    }

    // MARK: - Volume

    private var volumeSection: some View {
        SettingsSection("Volume") {
            SettingsRow(
                "Default Volume",
                description: "Initial volume for new apps"
            ) {
                VolumeSlider(
                    $settings.appSettings.defaultNewAppVolume,
                    range: 0.1...1.0,
                    width: 280
                )
            }
            SettingsRow(
                "Loudness Compensation",
                description: "Boost low frequencies at low volume"
            ) {
                Toggle("", isOn: unifiedLoudnessToggleBinding)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
        }
    }

    // MARK: - Devices

    private var devicesSection: some View {
        SettingsSection("Devices") {
            SettingsRow(
                "Lock Input Device",
                description: "Prevent auto-switching when devices connect"
            ) {
                Toggle("", isOn: $settings.appSettings.lockInputDevice)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
            }
            SettingsRow(
                "System Sounds",
                description: "Where alerts and effects play"
            ) {
                SystemSoundsDevicePicker(
                    devices: sortedOutputDevices,
                    deviceIconOverrides: audioEngine.settingsManager.deviceIconOverrides,
                    selectedDeviceUID: deviceVolumeMonitor.systemDeviceUID,
                    defaultDeviceUID: deviceVolumeMonitor.defaultDeviceUID,
                    isFollowingDefault: deviceVolumeMonitor.isSystemFollowingDefault,
                    onDeviceSelected: { deviceUID in
                        if let device = sortedOutputDevices.first(where: { $0.uid == deviceUID }) {
                            deviceVolumeMonitor.setSystemDeviceExplicit(device.id)
                        }
                    },
                    onSelectFollowDefault: {
                        deviceVolumeMonitor.setSystemFollowDefault()
                    }
                )
            }
            SettingsRow(
                "Alert Volume",
                description: "Volume for alerts and notifications"
            ) {
                VolumeSlider(
                    Binding(
                        get: { deviceVolumeMonitor.alertVolume },
                        set: { deviceVolumeMonitor.setAlertVolume($0) }
                    ),
                    range: 0...1,
                    width: 280
                )
            }
            .task {
                // macOS does not announce alert volume changes.
                while !Task.isCancelled {
                    deviceVolumeMonitor.refreshAlertVolume()
                    try? await Task.sleep(for: .seconds(2))
                }
            }
        }
    }

    // MARK: - AirPlay speakers

    private var airPlaySection: some View {
        SettingsSection("Sync and AirPlay") {
            SettingsRow(
                "Measure the delay automatically",
                description: "The first time a HomePod, Bluetooth speaker or TV plays together with another output, soft test sounds play for 13 seconds and the microphone measures the delay"
            ) {
                Toggle("", isOn: $settings.appSettings.autoSyncOutputs)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityLabel("Measure the delay automatically")
            }
            SettingsRow(
                "Sync offsets",
                description: "Set for each speaker on the Speakers page"
            ) {
                Button("Reset all sync offsets") {
                    audioEngine.resetDeviceSyncOffset(deviceUID: nil)
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .disabled(audioEngine.settingsManager.deviceSyncOffsetsMs.isEmpty)
            }
            if let reason = audioEngine.outputSyncUnavailableReason {
                Label {
                    Text(reason)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(DesignTokens.Colors.mutedIndicator)
                        .accessibilityHidden(true)
                }
                .accessibilityElement(children: .combine)
            }
            if !audioEngine.hasAirPlayOutput {
                AirPlayHelperRow(
                    onOpenSoundSettings: { SoundSettingsLink.open() },
                    speakerName: audioEngine.airPlayConnector.preferredSpeaker,
                    isBusy: audioEngine.airPlayConnector.isBusy,
                    message: audioEngine.airPlayConnector.errorMessage,
                    onConnect: {
                        let connector = audioEngine.airPlayConnector
                        Task {
                            if let connector, connector.preferredSpeaker == nil { await connector.refreshSpeakers() }
                            else { await connector?.connect() }
                        }
                    }
                )
            }
        }
    }

    private func updateSortedDevices() {
        sortedOutputDevices = audioEngine.prioritySortedOutputDevices
    }
}
