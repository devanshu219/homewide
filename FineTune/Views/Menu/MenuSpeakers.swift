// FineTune/Views/Menu/MenuSpeakers.swift
import AudioToolbox
import SwiftUI

/// The volume of everything that plays, and every speaker with its own switch.
struct MenuSpeakerGroup: View {
    let engine: AudioEngine
    let speakers: [AudioDevice]
    let focused: PopupKeyboardNavModel.RowID?

    var body: some View {
        let ticked = engine.globalTickedUIDs()
        let playing = engine.volumeKeyDevices
        let isMuted = !playing.isEmpty && playing.allSatisfy { engine.isSilent($0.id) }
        VStack(alignment: .leading, spacing: 2) {
            MenuVolumeRow(
                name: "Main",
                value: playing.first.map { engine.sliderPosition(of: $0.id) } ?? 0,
                isMuted: isMuted,
                onChange: { engine.setGroupVolume(sliderFraction: $0) },
                onMute: { for device in playing { engine.deviceVolumeMonitor.setMute(for: device.id, to: !isMuted) } }
            )
            .disabled(playing.isEmpty)
            Divider().padding(.vertical, 4)
            ForEach(speakers) { speaker in
                MenuSpeakerRow(
                    engine: engine, speaker: speaker, visible: speakers,
                    isOn: ticked.contains(speaker.uid),
                    // With one speaker the main slider already is its slider.
                    showsSlider: ticked.contains(speaker.uid) && ticked.count > 1,
                    isFocused: focused == .device(uid: speaker.uid)
                )
                .id(PopupKeyboardNavModel.RowID.device(uid: speaker.uid))
            }
            MenuAirPlayRows(engine: engine, connected: speakers)
            MenuOtherSpeakers(engine: engine, connected: speakers)
            if !engine.speakersToAlign.isEmpty { MenuSyncRow(engine: engine) }
        }
        .padding(MenuStyle.rowPadding)
        .menuGroup()
        .onAppear { engine.airPlayConnector.browser.start() }
        .onDisappear { engine.airPlayConnector.browser.stop() }
    }
}

/// Every AirPlay speaker and TV on the network that is not connected. macOS plays on one of them at a time.
private struct MenuAirPlayRows: View {
    let engine: AudioEngine
    let connected: [AudioDevice]

    var body: some View {
        let connector = engine.airPlayConnector!
        let playing = connected.filter(\.isAirPlay).map(\.name)
        let others = connector.knownSpeakers.filter { name in !playing.contains { SoundSettingsAirPlay.isSameSpeaker($0, name) } }
        ForEach(others, id: \.self) { name in
            MenuConnectRow(name: name, symbol: connector.symbol(for: name), isBusy: connector.phase == .connecting(name),
                           message: connector.failedSpeaker == name ? connector.errorMessage : nil) {
                Task { await engine.connectAirPlayForEverything(name) }
            }
            .disabled(connector.isBusy)
        }
        if connector.browser.isDenied {
            Text("To see every AirPlay speaker and TV, turn on Homewide in System Settings > Privacy & Security > Local Network.")
                .font(.caption).foregroundStyle(MenuStyle.secondaryText).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct MenuSpeakerRow: View {
    let engine: AudioEngine
    let speaker: AudioDevice
    let visible: [AudioDevice]
    let isOn: Bool
    let showsSlider: Bool
    let isFocused: Bool
    @State private var isHovered = false

    private var name: String { DeviceDisplayName.title(for: speaker) }

    var body: some View {
        let volume = engine.sliderPosition(of: speaker.id)
        let isMuted = engine.deviceVolumeMonitor.muteStates[speaker.id] ?? false
        VStack(spacing: 0) {
            Button { engine.tapGlobalOutput(speaker.uid, visible: visible) } label: {
                HStack(spacing: 8) {
                    MenuSpeakerIcon(symbol: engine.menuSymbol(for: speaker), isOn: isOn)
                    Text(name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if !showsSlider {
                        Text(isMuted ? "Muted" : volume.formatted(.percent.precision(.fractionLength(0))))
                            .font(.callout).monospacedDigit()
                            .foregroundStyle(MenuStyle.secondaryText)
                    }
                }
                .frame(minHeight: 36)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(name)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .help(name)
            if showsSlider {
                MenuVolumeRow(
                    name: name, value: volume, isMuted: isMuted, isFocused: isFocused,
                    onChange: { engine.setSpeakerVolume(speaker.id, sliderFraction: $0) },
                    onMute: { engine.deviceVolumeMonitor.setMute(for: speaker.id, to: !isMuted) }
                )
                .padding(.bottom, 4)
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isFocused || isHovered ? MenuStyle.hover : .clear)
                .padding(.horizontal, -4)
        }
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.accentColor, lineWidth: 2).padding(.horizontal, -4)
            }
        }
        .onHover { isHovered = $0 }
    }
}

struct MenuSpeakerIcon: View {
    let symbol: String
    let isOn: Bool

    var body: some View {
        Image(systemName: symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(isOn ? .white : .primary)
            .frame(width: MenuStyle.iconColumn, height: MenuStyle.iconColumn)
            .background(isOn ? Color.accentColor : MenuStyle.badge, in: Circle())
            .accessibilityHidden(true)
    }
}

/// A speaker that is not connected right now.
struct MenuConnectRow: View {
    let name: String
    let symbol: String
    let isBusy: Bool
    let message: String?
    var action = "Connect"
    let onConnect: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            MenuSpeakerIcon(symbol: symbol, isOn: false)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).lineLimit(1).truncationMode(.middle)
                if let message {
                    Text(message).font(.caption).foregroundStyle(MenuStyle.secondaryText).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if isBusy {
                ProgressView().controlSize(.small)
            } else {
                Button(action, action: onConnect).controlSize(.small).accessibilityLabel("\(action) \(name)")
            }
        }
        .frame(minHeight: 36)
    }
}

/// Speakers macOS knows but does not play on: paired Bluetooth devices, and a search in System Settings.
private struct MenuOtherSpeakers: View {
    let engine: AudioEngine
    let connected: [AudioDevice]
    @State private var isExpanded = false

    var body: some View {
        let bluetooth = engine.bluetoothDeviceMonitor
        let names = Set(connected.map(\.name))
        // Compared by name: Bluetooth and Core Audio report a new connection at different moments.
        let paired = bluetooth.isBluetoothOn ? bluetooth.pairedDevices.filter { !names.contains($0.name) } : []
        let connector = engine.airPlayConnector!
        VStack(alignment: .leading, spacing: 0) {
            Button { withAnimation(DesignTokens.Animation.expand) { isExpanded.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("Other speakers")
                    Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Spacer()
                }
                .font(.callout)
                .foregroundStyle(MenuStyle.secondaryText)
                .frame(height: MenuStyle.target)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                ForEach(paired) { device in
                    MenuConnectRow(name: device.name, symbol: "headphones", isBusy: bluetooth.connectingIDs.contains(device.id),
                                   message: bluetooth.connectionErrors[device.id]) { bluetooth.connect(device: device) }
                }
                if !engine.hasAirPlayOutput {
                    MenuConnectRow(name: "HomePod or AirPlay", symbol: "airplayaudio", isBusy: connector.phase == .scanning,
                                   message: connector.failedSpeaker == nil ? connector.errorMessage : nil, action: "Find") {
                        Task { await connector.refreshSpeakers() }
                    }
                } else if paired.isEmpty {
                    Text(bluetooth.isBluetoothOn ? "Every known speaker is connected." : "Turn on Bluetooth to see more speakers.")
                        .font(.callout).foregroundStyle(MenuStyle.secondaryText).padding(.vertical, 4)
                }
            }
        }
    }
}

/// Shown only while speakers with different delays play together.
private struct MenuSyncRow: View {
    let engine: AudioEngine

    var body: some View {
        let speakers = engine.speakersToAlign
        let failure = speakers.lazy.compactMap { speaker -> String? in
            if case .failed(let message) = engine.timingState(for: speaker.uid) { return message }
            return nil
        }.first
        HStack(spacing: 8) {
            Text(engine.isMeasuringTiming ? "Playing soft test sounds, 13 seconds" : failure ?? "Hear an echo?")
                .font(.callout)
                .foregroundStyle(MenuStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if engine.isMeasuringTiming {
                ProgressView().controlSize(.small)
            } else {
                Button("Sync now") {
                    Task { for speaker in speakers { await engine.measureTiming(of: speaker) } }
                }
                .controlSize(.small)
                .help("Plays soft test sounds and listens with the microphone")
            }
        }
        .frame(minHeight: MenuStyle.target)
    }
}

extension AudioEngine {
    /// The user's own icon for a device, else the one that fits its name and connection.
    func menuSymbol(for device: AudioDevice) -> String {
        settingsManager.getDeviceIconOverride(for: device.uid)
            ?? AudioDeviceID.iconSymbol(forName: device.name, transport: device.transportType)
    }

    /// One speaker's own slider. Moving it also unmutes it.
    func setSpeakerVolume(_ id: AudioDeviceID, sliderFraction: Double) {
        if sliderFraction > 0, deviceVolumeMonitor.muteStates[id] == true { deviceVolumeMonitor.setMute(for: id, to: false) }
        deviceVolumeMonitor.setVolume(for: id, to: VolumeMapping.systemGain(forSliderFraction: sliderFraction, tier: outputVolumeBackend(for: id)))
    }
}
