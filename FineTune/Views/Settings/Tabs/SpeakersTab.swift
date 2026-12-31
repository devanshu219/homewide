// FineTune/Views/Settings/Tabs/SpeakersTab.swift
import SwiftUI

/// Order, names shown, icons and timing of the speakers, the microphones, and which apps the menu lists.
@MainActor
struct SpeakersTab: View {
    @Bindable var audioEngine: AudioEngine
    @Bindable var deviceVolumeMonitor: DeviceVolumeMonitor

    var body: some View {
        Form {
            SettingsSection("Speakers") {
                DeviceOrderList(audioEngine: audioEngine, deviceVolumeMonitor: deviceVolumeMonitor, isInput: false)
                SpeakerTimingRows(audioEngine: audioEngine)
            }
            SettingsSection("Microphones") {
                VStack(spacing: 0) {
                    ForEach(microphones) { device in
                        InputDeviceRow(
                            device: device,
                            isDefault: device.id == deviceVolumeMonitor.defaultInputDeviceID,
                            volume: deviceVolumeMonitor.inputVolumes[device.id] ?? 1,
                            isMuted: deviceVolumeMonitor.inputMuteStates[device.id] ?? false,
                            onSetDefault: { audioEngine.setLockedInputDevice(device) },
                            onVolumeChange: { deviceVolumeMonitor.setInputVolume(for: device.id, to: $0) },
                            onMuteToggle: {
                                deviceVolumeMonitor.setInputMute(for: device.id, to: !(deviceVolumeMonitor.inputMuteStates[device.id] ?? false))
                            },
                            iconOverrideSymbol: audioEngine.settingsManager.getDeviceIconOverride(for: device.uid)
                        )
                    }
                }
                DisclosureGroup("Order and hidden microphones") {
                    DeviceOrderList(audioEngine: audioEngine, deviceVolumeMonitor: deviceVolumeMonitor, isInput: true)
                }
            }
            SettingsSection("Apps in the menu") { AppVisibilityList(audioEngine: audioEngine) }
        }
        .formStyle(.grouped)
    }

    private var microphones: [AudioDevice] {
        let all = audioEngine.prioritySortedInputDevices
        let shown = all.filter { $0.uid == deviceVolumeMonitor.defaultInputDeviceUID || !audioEngine.settingsManager.isInputDeviceHidden($0.uid) }
        return shown.isEmpty ? all : shown
    }
}

/// Drag or type a number to change the order. The eye hides a device from the menu.
private struct DeviceOrderList: View {
    let audioEngine: AudioEngine
    let deviceVolumeMonitor: DeviceVolumeMonitor
    let isInput: Bool

    @State private var order: [AudioDevice] = []
    @State private var expandedUID: String?

    private var settings: SettingsManager { audioEngine.settingsManager }
    private var current: [AudioDevice] { isInput ? audioEngine.prioritySortedInputDevices : audioEngine.prioritySortedOutputDevices }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(order.enumerated()), id: \.element.uid) { index, device in row(device, index) }
        }
        .onAppear { order = current }
        .onChange(of: isInput ? audioEngine.inputDevices : audioEngine.outputDevices) { _, _ in order = current }
    }

    private func row(_ device: AudioDevice, _ index: Int) -> some View {
        DeviceEditRow(
            device: device,
            iconOverrideSymbol: settings.getDeviceIconOverride(for: device.uid),
            priorityIndex: index,
            isDefault: device.id == (isInput ? deviceVolumeMonitor.defaultInputDeviceID : deviceVolumeMonitor.defaultDeviceID),
            isInputDevice: isInput,
            deviceCount: order.count,
            isExpanded: expandedUID == device.uid,
            isHidden: isInput ? settings.isInputDeviceHidden(device.uid) : settings.isOutputDeviceHidden(device.uid),
            onReorder: { move(device.uid, to: $0) },
            onToggleExpand: {
                guard !isInput else { return }
                withAnimation(DesignTokens.Animation.expand) { expandedUID = expandedUID == device.uid ? nil : device.uid }
            },
            onToggleHidden: {
                if isInput { settings.toggleInputDeviceHidden(uid: device.uid) } else { settings.toggleOutputDeviceHidden(uid: device.uid) }
            },
            onIconSelect: { settings.setDeviceIconOverride(for: device.uid, to: $0) },
            expandedContent: { if !isInput, expandedUID == device.uid { details(device) } }
        )
        .draggable(device.uid) { Text(DeviceDisplayName.title(for: device)).padding(6) }
        .dropDestination(for: String.self) { uids, _ in
            guard let uid = uids.first, uid != device.uid, order.contains(where: { $0.uid == uid }) else { return false }
            move(uid, to: index)
            return true
        }
    }

    private func details(_ device: AudioDevice) -> some View {
        let plan = audioEngine.outputSyncPlan
        return DeviceDetailSheet(
            device: device,
            transportType: device.id.readTransportType(),
            autoDetectedTier: deviceVolumeMonitor.autoDetectedOutputVolumeBackend(for: device.id),
            currentOverride: settings.getDeviceVolumeTierOverride(for: device.uid),
            onOverrideChange: { tier in
                settings.setDeviceVolumeTierOverride(for: device.uid, to: tier)
                deviceVolumeMonitor.applyTierOverrideChange(for: device.id)
            },
            onDismiss: {},
            syncOffsetMs: settings.getDeviceSyncOffsetMs(for: device.uid),
            appliedSyncDelayMs: plan.isActive || !plan.offsetsMs.isEmpty ? audioEngine.appliedSyncDelayMs(for: device.uid) : nil,
            syncDelayClamped: plan.clampedUIDs.contains(device.uid),
            onSyncOffsetChange: { audioEngine.setDeviceSyncOffset(deviceUID: device.uid, ms: $0) },
            onSyncOffsetReset: { audioEngine.resetDeviceSyncOffset(deviceUID: device.uid) }
        )
    }

    /// Saved at once. Devices that are not connected keep their place.
    private func move(_ uid: String, to target: Int) {
        guard let from = order.firstIndex(where: { $0.uid == uid }), order.indices.contains(target), target != from else { return }
        withAnimation(DesignTokens.Animation.toggle) {
            order.move(fromOffsets: IndexSet(integer: from), toOffset: target > from ? target + 1 : target)
        }
        let connected = order.map(\.uid)
        if isInput {
            settings.mergeInputDevicePriorityOrder(oldPriority: settings.inputDevicePriorityOrder, connectedOrder: connected)
        } else {
            settings.mergeDevicePriorityOrder(oldPriority: settings.devicePriorityOrder, connectedOrder: connected)
        }
    }
}

/// Pinned apps stay in the menu while silent. Ignored apps never show and are left alone.
private struct AppVisibilityList: View {
    let audioEngine: AudioEngine
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        let ignored = audioEngine.settingsManager.getIgnoredAppInfo()
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
        if audioEngine.displayableApps.isEmpty, ignored.isEmpty {
            Text("Apps appear here once they play something.").foregroundStyle(.secondary)
        }
        LazyVGrid(columns: columns, spacing: 4) {
            ForEach(audioEngine.displayableApps) { item in
                switch item {
                case .active(let app):
                    AppEditRow(
                        icon: app.icon, name: app.name, isIgnored: false, isPinned: audioEngine.isPinned(app),
                        onToggleVisibility: { audioEngine.ignoreApp(app) },
                        onTogglePin: {
                            if audioEngine.isPinned(app) { audioEngine.unpinApp(app.persistenceIdentifier) } else { audioEngine.pinApp(app) }
                        }
                    )
                case .pinnedInactive(let info):
                    AppEditRow(
                        icon: item.icon, name: info.displayName, isIgnored: false, isPinned: true,
                        onToggleVisibility: {
                            audioEngine.settingsManager.ignoreApp(info.persistenceIdentifier, info: IgnoredAppInfo(
                                persistenceIdentifier: info.persistenceIdentifier, displayName: info.displayName, bundleID: info.bundleID))
                        },
                        onTogglePin: { audioEngine.unpinApp(info.persistenceIdentifier) }
                    )
                }
            }
            ForEach(ignored, id: \.persistenceIdentifier) { info in
                AppEditRow(
                    icon: DisplayableApp.loadIcon(bundleID: info.bundleID), name: info.displayName, isIgnored: true, isPinned: false,
                    onToggleVisibility: { audioEngine.unignoreApp(info.persistenceIdentifier) }, onTogglePin: {}
                )
            }
        }
    }
}
