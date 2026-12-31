// FineTune/Views/Components/DevicePicker.swift
import SwiftUI

/// A styled device picker dropdown with "System" option and single/multi mode support
struct DevicePicker: View {
    /// Visual style for the trigger button.
    /// - `.full`: bordered material pill with icon + text + chevron (used in Settings).
    /// - `.iconOnly`: square borderless icon button with hover highlight (used in app rows).
    enum TriggerStyle {
        case full
        case iconOnly
    }

    let devices: [AudioDevice]
    var deviceIconOverrides: [String: String] = [:]
    let selectedDeviceUID: String  // For single mode
    let selectedDeviceUIDs: Set<String>  // For multi mode
    let isFollowingDefault: Bool
    let defaultDeviceUID: String?
    let mode: DeviceSelectionMode
    let onModeChange: (DeviceSelectionMode) -> Void
    let onDeviceSelected: (String) -> Void  // Single mode callback
    let onDevicesSelected: (Set<String>) -> Void  // Multi mode callback
    let onSelectFollowDefault: () -> Void
    let showModeToggle: Bool
    /// App rows. The first item means "no choice of its own" in both modes; `selectedDeviceUIDs` holds what the app plays
    /// on in both modes, and in Multi the last ticked output cannot be unticked.
    var isChecklist: Bool = false

    @State private var isExpanded = false
    @State private var isButtonHovered = false

    @Environment(\.appearancePreference) private var appearancePreference

    // Local state mirrors props for popover reactivity
    @State private var currentMode: DeviceSelectionMode = .single
    @State private var currentSelectedUIDs: Set<String> = []
    @State private var currentFollowing = false

    // Configuration
    let triggerWidth: CGFloat
    var triggerStyle: TriggerStyle = .full
    private let popoverWidth: CGFloat = 210
    private let itemHeight: CGFloat = 24
    private let itemSpacing: CGFloat = 2
    private let cornerRadius: CGFloat = DesignTokens.Radius.menu

    /// Menu item representation for unified dropdown
    enum MenuItem: Identifiable, Equatable {
        case systemAudio
        case device(AudioDevice)

        var id: String {
            switch self {
            case .systemAudio: return "__system_audio__"
            case .device(let device): return device.uid
            }
        }

        var name: String {
            switch self {
            case .systemAudio: return "System Audio"
            case .device(let device): return DeviceDisplayName.title(for: device)
            }
        }
    }

    private var menuItems: [MenuItem] {
        [.systemAudio] + devices.map { .device($0) }
    }

    /// Selected devices intersected with the currently-rendered list.
    /// Filters out stale UIDs (disconnected device, sentinel) so the trigger
    /// badge stays in sync with what the popover actually shows.
    private var validMultiSelections: [AudioDevice] {
        devices.filter { selectedDeviceUIDs.contains($0.uid) }
    }

    /// Display text for trigger button
    private var triggerText: String {
        if isChecklist {
            let names = validMultiSelections.map { DeviceDisplayName.title(for: $0) }.joined(separator: " + ")
            return isFollowingDefault || names.isEmpty ? "Outputs: same as everything" : "Outputs: \(names)"
        }
        switch mode {
        case .single:
            return singleModeText
        case .multi:
            let count = validMultiSelections.count
            if count == 0 {
                return singleModeText
            }
            if count == 1 {
                return DeviceDisplayName.title(for: validMultiSelections[0])
            }
            return "\(count) devices"
        }
    }

    /// Text for single-mode display (also used as fallback for empty multi-mode)
    private var singleModeText: String {
        if isFollowingDefault {
            return "System Audio"
        } else if let device = devices.first(where: { $0.uid == selectedDeviceUID }) {
            return DeviceDisplayName.title(for: device)
        }
        return "Select"
    }

    @ViewBuilder
    private var triggerIcon: some View {
        switch mode {
        case .single where isChecklist && !isFollowingDefault && !validMultiSelections.isEmpty:
            deviceIcon(validMultiSelections[0])
        case .single:
            singleModeIcon
        case .multi where isChecklist && isFollowingDefault:
            singleModeIcon
        case .multi where isChecklist && validMultiSelections.count == 1:
            deviceIcon(validMultiSelections[0])
        case .multi:
            let valid = validMultiSelections
            if let first = valid.first {
                multiModeIcon(firstDevice: first, count: valid.count)
            } else {
                // Multi mode set but nothing valid selected — show the multi glyph
                // so the user can always tell the app is on multi-routing.
                Image(systemName: "hifispeaker.2.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
            }
        }
    }

    private func displayIcon(for device: AudioDevice) -> NSImage? {
        DeviceIconResolver.displayIcon(
            overrideSymbol: deviceIconOverrides[device.uid],
            automatic: device.icon,
            deviceName: device.name
        )
    }

    @ViewBuilder
    private func deviceIcon(_ device: AudioDevice) -> some View {
        if let icon = displayIcon(for: device) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "speaker.wave.2")
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
        }
    }

    @ViewBuilder
    private var singleModeIcon: some View {
        if isFollowingDefault {
            Image(systemName: "globe")
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
        } else if let device = devices.first(where: { $0.uid == selectedDeviceUID }),
                  let icon = displayIcon(for: device) {
            Image(nsImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
        } else {
            Image(systemName: "speaker.wave.2")
                .font(.title3)
                .symbolRenderingMode(.hierarchical)
        }
    }

    @ViewBuilder
    private func multiModeIcon(firstDevice: AudioDevice, count: Int) -> some View {
        deviceIcon(firstDevice)
            .overlay(alignment: .bottomTrailing) {
                Text("\(count)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 0.5)
                    .background(
                        Capsule().fill(DesignTokens.Colors.accentPrimary)
                    )
                    .offset(x: 4, y: 3)
            }
    }

    // MARK: - Body

    var body: some View {
        triggerButton
            .background(
                PopoverHost(
                    isPresented: $isExpanded,
                    preferredColorScheme: appearancePreference.swiftUIColorScheme,
                    nsAppearance: appearancePreference.nsAppearance
                ) {
                    dropdownContent
                }
            )
            .onChange(of: mode) { _, newMode in
                currentMode = newMode
            }
            .onChange(of: selectedDeviceUIDs) { _, newUIDs in
                currentSelectedUIDs = newUIDs
            }
            .onChange(of: isFollowingDefault) { _, following in
                currentFollowing = following
            }
            .onAppear {
                // Initialize local state from props
                currentMode = mode
                currentSelectedUIDs = selectedDeviceUIDs
                currentFollowing = isFollowingDefault
            }
    }

    // MARK: - Trigger Button

    @ViewBuilder
    private var triggerButton: some View {
        switch triggerStyle {
        case .full:
            fullTriggerButton
        case .iconOnly:
            iconOnlyTriggerButton
        }
    }

    /// Bordered material pill with icon + text + chevron. Used in Settings rows.
    private var fullTriggerButton: some View {
        Button {
            withAnimation(DesignTokens.Animation.toggle) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    triggerIcon
                    Text(triggerText)
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .capsuleTrigger(isHovered: isButtonHovered)
            .frame(width: triggerWidth)
        }
        .buttonStyle(.plain)
        .onHover { isButtonHovered = $0 }
        .animation(DesignTokens.Animation.hover, value: isButtonHovered)
    }

    /// Square borderless icon button with hover tint. Used in app rows where the
    /// routed device name lives in the row's subtitle slot, so the trigger needs
    /// to carry only the icon — minimum chrome, matching the EQ button rhythm.
    private var iconOnlyTriggerButton: some View {
        Button {
            withAnimation(DesignTokens.Animation.toggle) {
                isExpanded.toggle()
            }
        } label: {
            triggerIcon
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        .fill(iconOnlyBackgroundFill)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(triggerText)
        .accessibilityLabel(isChecklist ? "Outputs" : "Output device")
        .accessibilityValue(triggerText)
        .onHover { isButtonHovered = $0 }
        .animation(DesignTokens.Animation.hover, value: isButtonHovered)
    }

    private var iconOnlyBackgroundFill: Color {
        if isExpanded {
            return DesignTokens.Colors.rowSelected
        } else if isButtonHovered {
            return DesignTokens.Colors.rowHover
        } else {
            return Color.clear
        }
    }

    // MARK: - Dropdown Content

    private var dropdownContent: some View {
        VStack(spacing: 0) {
            // Mode toggle header (hidden for single-mode-only contexts like Settings)
            if showModeToggle {
                ModeToggle(mode: Binding(
                    get: { currentMode },
                    set: { newMode in
                        currentMode = newMode  // Update local state immediately
                        onModeChange(newMode)  // Notify parent
                        // States are independent - no copying between modes
                    }
                ))
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.top, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.xs)

                Divider()
                    .padding(.horizontal, DesignTokens.Spacing.sm)
            }

            // Device list
            ScrollView(.vertical) {
                LazyVStack(spacing: itemSpacing) {
                    ForEach(menuItems) { item in
                        deviceRow(for: item)
                    }
                }
                .padding(.vertical, 6)
                .padding(.horizontal, DesignTokens.Dimensions.rowInset)
            }
            .scrollIndicators(.hidden)
            .frame(maxHeight: 220)
        }
        .frame(width: popoverWidth)
        .menuPanelBackground()
    }

    // MARK: - Device Row

    @ViewBuilder
    private func deviceRow(for item: MenuItem) -> some View {
        let isSystemAudio = item.id == "__system_audio__"
        let isDisabled = currentMode == .multi && isSystemAudio && !isChecklist
        let isSelected = isItemSelected(item)

        DevicePickerRow(
            item: item,
            resolvedIcon: {
                if case .device(let device) = item {
                    return displayIcon(for: device)
                }
                return nil
            }(),
            isSelected: isSelected,
            isDisabled: isDisabled,
            isMultiMode: currentMode == .multi && !(isChecklist && isSystemAudio),
            isChecklist: isChecklist,
            isDefaultDevice: {
                if case .device(let device) = item {
                    return device.uid == defaultDeviceUID
                }
                return false
            }(),
            onTap: {
                handleItemTap(item)
            }
        )
    }

    private func isItemSelected(_ item: MenuItem) -> Bool {
        switch currentMode {
        case .single:
            if case .systemAudio = item {
                return isChecklist ? currentFollowing : isFollowingDefault
            } else if case .device(let device) = item {
                return isChecklist ? currentSelectedUIDs.contains(device.uid) : !isFollowingDefault && device.uid == selectedDeviceUID
            }
            return false
        case .multi:
            if case .device(let device) = item {
                return currentSelectedUIDs.contains(device.uid)
            }
            return isChecklist && currentFollowing  // System Audio not selectable in multi mode
        }
    }

    private func handleItemTap(_ item: MenuItem) {
        switch currentMode {
        case .single:
            switch item {
            case .systemAudio:
                onSelectFollowDefault()
            case .device(let device):
                onDeviceSelected(device.uid)
            }
            withAnimation(.easeOut(duration: 0.15)) {
                isExpanded = false
            }

        case .multi:
            guard case .device(let device) = item else {
                if isChecklist {
                    currentFollowing = true
                    onSelectFollowDefault()
                }
                return
            }
            // A checklist works on what it shows; at least one shown output stays on.
            var newSelection = isChecklist ? currentSelectedUIDs.intersection(devices.map(\.uid)) : currentSelectedUIDs
            if isChecklist, newSelection == [device.uid] {
                // Unticking the last one is refused, but it can turn "same as everything" into this app's own choice.
                guard currentFollowing else { return }
                currentFollowing = false
                onDevicesSelected(newSelection)
                return
            }
            if newSelection.contains(device.uid) {
                newSelection.remove(device.uid)
            } else {
                newSelection.insert(device.uid)
            }
            currentFollowing = false
            currentSelectedUIDs = newSelection  // Update local state immediately
            onDevicesSelected(newSelection)  // Notify parent
            // Stay open in multi mode
        }
    }
}

// MARK: - Device Picker Row

private struct DevicePickerRow: View {
    let item: DevicePicker.MenuItem
    let resolvedIcon: NSImage?
    let isSelected: Bool
    let isDisabled: Bool
    let isMultiMode: Bool
    var isChecklist: Bool = false
    let isDefaultDevice: Bool
    let onTap: () -> Void

    @State private var isHovered = false

    private var isHighlighted: Bool { isHovered && !isDisabled }
    private var highlightText: Color { DesignTokens.Colors.menuHighlightText }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                // Selection indicator
                selectionIndicator

                // Icon
                itemIcon

                // Text content
                itemText

                Spacer()

                // Default device star
                if isDefaultDevice {
                    Image(systemName: "star.fill")
                        .font(.caption2)
                        .foregroundStyle(isHighlighted ? highlightText : Color.secondary)
                }
            }
            .font(.subheadline)
            .foregroundStyle(isDisabled ? DesignTokens.Colors.textQuaternary : (isHighlighted ? highlightText : Color.primary))
            .padding(.horizontal, 8)
            .frame(height: 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.menuItem, style: .continuous)
                    .fill(isHighlighted ? DesignTokens.Colors.menuHighlight : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .whenHovered { isHovered = $0 }
    }

    @ViewBuilder
    private var selectionIndicator: some View {
        if isMultiMode {
            // Checkbox for multi mode
            Image(systemName: isSelected ? "checkmark.square.fill" : "square")
                .font(.subheadline)
                .foregroundStyle(isHighlighted ? highlightText : (isSelected ? DesignTokens.Colors.accentPrimary : Color.secondary))
                .frame(width: 16)
        } else {
            // Checkmark for single mode (only show when selected)
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isHighlighted ? highlightText : DesignTokens.Colors.accentPrimary)
                    .frame(width: 16)
            } else {
                Spacer()
                    .frame(width: 16)
            }
        }
    }

    @ViewBuilder
    private var itemIcon: some View {
        switch item {
        case .systemAudio:
            Image(systemName: "globe")
                .font(.subheadline)
                .frame(width: 16)
                .foregroundStyle(isDisabled ? DesignTokens.Colors.textQuaternary : (isHighlighted ? highlightText : Color.secondary))
        case .device:
            if let icon = resolvedIcon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 16, height: 16)
                    .opacity(isDisabled ? 0.4 : 1.0)
            } else {
                Image(systemName: "speaker.wave.2")
                    .font(.subheadline)
                    .frame(width: 16)
            }
        }
    }

    @ViewBuilder
    private var itemText: some View {
        switch item {
        case .systemAudio:
            VStack(alignment: .leading, spacing: 1) {
                Text(isChecklist ? "Same as everything" : "System Audio")
                if isChecklist {
                    EmptyView()
                } else if isDisabled {
                    Text("Not available in multi mode")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(DesignTokens.Colors.textQuaternary)
                } else {
                    Text("Follows macOS default")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(isHighlighted ? highlightText.opacity(0.85) : Color.secondary)
                }
            }
        case .device(let device):
            Text(DeviceDisplayName.title(for: device))
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

// MARK: - Routing Subtitle Helper

extension DevicePicker {
    static func routingSubtitle(
        devices: [AudioDevice],
        selectedDeviceUID: String,
        selectedDeviceUIDs: Set<String>,
        isFollowingDefault: Bool,
        mode: DeviceSelectionMode,
        isChecklist: Bool = false
    ) -> String? {
        if isChecklist {
            let names = devices.filter { selectedDeviceUIDs.contains($0.uid) }.map { DeviceDisplayName.title(for: $0) }
            return isFollowingDefault || names.isEmpty ? nil : names.joined(separator: " + ")
        }
        switch mode {
        case .single:
            if isFollowingDefault { return nil }
            return devices.first(where: { $0.uid == selectedDeviceUID }).map { DeviceDisplayName.title(for: $0) }
        case .multi:
            let valid = devices.filter { selectedDeviceUIDs.contains($0.uid) }
            switch valid.count {
            case 0:  return "Multi"
            case 1:  return "Multi · \(DeviceDisplayName.title(for: valid[0]))"
            default: return "Multi · \(valid.count) devices"
            }
        }
    }
}

// MARK: - Convenience Initializer for Backward Compatibility

extension DevicePicker {
    /// Convenience initializer for single-mode only usage (backward compatible)
    init(
        devices: [AudioDevice],
        deviceIconOverrides: [String: String] = [:],
        selectedDeviceUID: String,
        isFollowingDefault: Bool,
        defaultDeviceUID: String?,
        triggerWidth: CGFloat = 105,
        onDeviceSelected: @escaping (String) -> Void,
        onSelectFollowDefault: @escaping () -> Void
    ) {
        self.devices = devices
        self.deviceIconOverrides = deviceIconOverrides
        self.selectedDeviceUID = selectedDeviceUID
        self.selectedDeviceUIDs = []
        self.isFollowingDefault = isFollowingDefault
        self.defaultDeviceUID = defaultDeviceUID
        self.triggerWidth = triggerWidth
        self.mode = .single
        self.onModeChange = { _ in }
        self.onDeviceSelected = onDeviceSelected
        self.onDevicesSelected = { _ in }
        self.onSelectFollowDefault = onSelectFollowDefault
        self.showModeToggle = false
    }
}

// MARK: - Previews

#Preview("Device Picker - Single Mode") {
    ComponentPreviewContainer {
        VStack(spacing: DesignTokens.Spacing.md) {
            DevicePicker(
                devices: MockData.sampleDevices,
                selectedDeviceUID: MockData.sampleDevices[0].uid,
                isFollowingDefault: true,
                defaultDeviceUID: MockData.sampleDevices[0].uid,
                onDeviceSelected: { _ in },
                onSelectFollowDefault: {}
            )
        }
    }
}

#Preview("Device Picker - Multi Mode") {
    struct MultiModePreview: View {
        @State private var mode: DeviceSelectionMode = .multi
        @State private var selectedUIDs: Set<String> = []

        var body: some View {
            ComponentPreviewContainer {
                VStack(spacing: DesignTokens.Spacing.md) {
                    DevicePicker(
                        devices: MockData.sampleDevices,
                        selectedDeviceUID: MockData.sampleDevices[0].uid,
                        selectedDeviceUIDs: selectedUIDs,
                        isFollowingDefault: false,
                        defaultDeviceUID: MockData.sampleDevices[0].uid,
                        mode: mode,
                        onModeChange: { mode = $0 },
                        onDeviceSelected: { _ in },
                        onDevicesSelected: { selectedUIDs = $0 },
                        onSelectFollowDefault: {},
                        showModeToggle: true,
                        triggerWidth: 105
                    )

                    Text("Selected: \(selectedUIDs.count) devices")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    return MultiModePreview()
}

#Preview("Device Picker - Interactive") {
    struct InteractivePreview: View {
        @State private var mode: DeviceSelectionMode = .single
        @State private var selectedUID: String = ""
        @State private var selectedUIDs: Set<String> = []
        @State private var isFollowingDefault = true

        var body: some View {
            ComponentPreviewContainer {
                VStack(spacing: DesignTokens.Spacing.md) {
                    DevicePicker(
                        devices: MockData.sampleDevices,
                        selectedDeviceUID: selectedUID,
                        selectedDeviceUIDs: selectedUIDs,
                        isFollowingDefault: isFollowingDefault,
                        defaultDeviceUID: MockData.sampleDevices[0].uid,
                        mode: mode,
                        onModeChange: { newMode in
                            mode = newMode
                            if newMode == .multi {
                                isFollowingDefault = false
                            }
                        },
                        onDeviceSelected: { uid in
                            selectedUID = uid
                            isFollowingDefault = false
                        },
                        onDevicesSelected: { uids in
                            selectedUIDs = uids
                        },
                        onSelectFollowDefault: {
                            isFollowingDefault = true
                        },
                        showModeToggle: true,
                        triggerWidth: 105
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Mode: \(mode == .single ? "Single" : "Multi")")
                        if mode == .single {
                            Text("Following default: \(isFollowingDefault ? "Yes" : "No")")
                            if !isFollowingDefault {
                                Text("Selected: \(selectedUID)")
                            }
                        } else {
                            Text("Selected: \(selectedUIDs.count) devices")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
    return InteractivePreview()
}
