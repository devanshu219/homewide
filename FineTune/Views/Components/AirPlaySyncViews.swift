// FineTune/Views/Components/AirPlaySyncViews.swift
import SwiftUI
import AppKit

// MARK: - Display names

/// Friendly names for AirPlay outputs. When macOS exposes a HomePod as a Core Audio output,
/// the HAL name is often just "AirPlay"; this shows "AirPlay speaker" instead.
enum DeviceDisplayName {
    static let airPlaySpeaker = "AirPlay speaker"

    /// "AirPlay speaker" when transport is .airPlay and the HAL name is just "AirPlay" (case-insensitive); else the name.
    static func title(name: String, transport: TransportType) -> String {
        guard transport == .airPlay else { return name }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.caseInsensitiveCompare("AirPlay") == .orderedSame {
            return airPlaySpeaker
        }
        return name
    }

    /// "AirPlay speaker" for an .airPlay device whose title is not already "AirPlay speaker"; else nil.
    static func subtitle(name: String, transport: TransportType) -> String? {
        guard transport == .airPlay else { return nil }
        return title(name: name, transport: transport) == airPlaySpeaker ? nil : airPlaySpeaker
    }

    static func title(for device: AudioDevice) -> String {
        title(name: device.name, transport: device.transportType)
    }

    static func subtitle(for device: AudioDevice) -> String? {
        subtitle(name: device.name, transport: device.transportType)
    }
}

// MARK: - Sound settings link

enum SoundSettingsLink {
    static let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension")!

    @MainActor
    static func open() {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - Offset math (pure, testable)

enum SyncOffsetFormat {
    static let range: ClosedRange<Int> = -2000...3000
    static let step = 10
    static let largeStep = 100

    static func clamp(_ ms: Int) -> Int {
        min(max(ms, range.lowerBound), range.upperBound)
    }

    /// "+120 ms", "-40 ms", "0 ms".
    static func label(_ ms: Int) -> String {
        ms > 0 ? "+\(ms) ms" : "\(ms) ms"
    }

    /// Parses "+120", "120 ms", "-40" and similar; nil when not a whole number.
    static func parse(_ text: String) -> Int? {
        let cleaned = text
            .replacingOccurrences(of: "ms", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Int(cleaned)
    }
}

// MARK: - Offset control

/// Manual per-device delay offset: stepper (+/- 10 ms, Option for 100 ms) and an editable value.
struct SyncOffsetControl: View {
    let offsetMs: Int
    /// Delay the sync plan currently applies to this device; nil when the plan is inactive.
    let appliedDelayMs: Int?
    let isClamped: Bool
    let onChange: (Int) -> Void
    let onReset: () -> Void

    @State private var isEditing = false
    @State private var inputText = ""
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Sync offset")
                    .font(DesignTokens.Typography.pickerText)
                    .foregroundStyle(DesignTokens.Colors.textPrimary)

                Spacer(minLength: DesignTokens.Spacing.sm)

                stepButton(systemName: "minus", label: "Decrease sync offset", sign: -1)

                valueField

                stepButton(systemName: "plus", label: "Increase sync offset", sign: 1)

                if offsetMs != 0 {
                    Button(action: onReset) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(DesignTokens.Colors.textSecondary)
                            .frame(width: DesignTokens.Dimensions.minTouchTarget,
                                   height: DesignTokens.Dimensions.minTouchTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Reset offset to 0 ms")
                    .accessibilityLabel("Reset sync offset")
                }
            }

            Text("Plays this output later (+) or earlier (−) than the others. For a slow Bluetooth speaker, use −.")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Text(statusText)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(isClamped ? DesignTokens.Colors.mutedIndicator : Color.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(statusText)
        }
    }

    private var statusText: String {
        guard let applied = appliedDelayMs else {
            return "Takes effect while this plays together with another output"
        }
        return isClamped ? "Applied now: \(applied) ms (maximum reached)" : "Applied now: \(applied) ms"
    }

    private func stepButton(systemName: String, label: String, sign: Int) -> some View {
        Button {
            let large = NSEvent.modifierFlags.contains(.option)
            commit(offsetMs + sign * (large ? SyncOffsetFormat.largeStep : SyncOffsetFormat.step))
        } label: {
            Image(systemName: systemName)
                .font(.body.weight(.medium))
                .frame(width: 14, height: 14)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help("\(sign < 0 ? "-" : "+")10 ms. Hold Option for 100 ms.")
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var valueField: some View {
        if isEditing {
            TextField("", text: $inputText)
                .textFieldStyle(.plain)
                .font(DesignTokens.Typography.valueMono)
                .foregroundStyle(DesignTokens.Colors.accentPrimary)
                .multilineTextAlignment(.center)
                .focused($fieldFocused)
                .onSubmit { finishEditing(save: true) }
                .onExitCommand { finishEditing(save: false) }
                .frame(width: 64)
                .padding(.vertical, 2)
                .background {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.controlInner, style: .continuous)
                        .fill(DesignTokens.Colors.accentPrimary.opacity(0.12))
                        .overlay {
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.controlInner, style: .continuous)
                                .strokeBorder(DesignTokens.Colors.accentPrimary.opacity(0.4), lineWidth: 1)
                        }
                }
                .accessibilityLabel("Sync offset in milliseconds")
        } else {
            Text(SyncOffsetFormat.label(offsetMs))
                .font(DesignTokens.Typography.valueMono)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .frame(width: 64)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
                .onTapGesture {
                    inputText = "\(offsetMs)"
                    isEditing = true
                    Task { @MainActor in fieldFocused = true }
                }
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Sync offset \(SyncOffsetFormat.label(offsetMs)). Click to edit.")
        }
    }

    private func commit(_ ms: Int) {
        let clamped = SyncOffsetFormat.clamp(ms)
        guard clamped != offsetMs else { return }
        onChange(clamped)
    }

    private func finishEditing(save: Bool) {
        if save, let value = SyncOffsetFormat.parse(inputText) {
            commit(value)
        }
        isEditing = false
    }
}

// MARK: - Helper row

/// Explains how to use a HomePod and links to System Settings > Sound.
struct AirPlayHelperRow: View {
    let onOpenSoundSettings: () -> Void
    /// When set, a primary button reconnects this speaker without leaving the app.
    var speakerName: String? = nil
    var isBusy: Bool = false
    var message: String? = nil
    var onConnect: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "airplayaudio")
                .font(.title3)
                .foregroundStyle(DesignTokens.Colors.textSecondary)
                .frame(width: 24)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(onConnect == nil
                     ? "To use a HomePod, choose it in System Settings > Sound > Output. It then appears here as an AirPlay speaker and stays in sync with your other outputs."
                     : "Your AirPlay speaker disappears from the list whenever the sound output moves away from it. Connect brings it back.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 8)

            if isBusy {
                ProgressView().controlSize(.small)
            } else if let onConnect {
                Button(speakerName.map { "Connect \($0)" } ?? "Find speakers", action: onConnect)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }

            Button("Open Sound Settings", action: onOpenSoundSettings)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityHint("Opens System Settings to the Sound pane")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(minHeight: 52)
        .cardBackground()
        .accessibilityElement(children: .contain)
    }
}
