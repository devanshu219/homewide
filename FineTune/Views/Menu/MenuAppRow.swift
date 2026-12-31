// FineTune/Views/Menu/MenuAppRow.swift
import SwiftUI

/// Reads and changes one app of the list, whether it plays now or is only pinned.
@MainActor
struct MenuAppModel {
    let engine: AudioEngine
    let item: DisplayableApp

    var id: String { item.id }
    var app: AudioApp? { if case .active(let app) = item { app } else { nil } }
    var bundleID: String? { if case .pinnedInactive(let info) = item { info.bundleID } else { app?.bundleID } }

    var volume: Double {
        VolumeMapping.gainToSlider(app.map { engine.getVolume(for: $0) } ?? engine.getVolumeForInactive(identifier: id))
    }
    var isMuted: Bool { app.map { engine.getMute(for: $0) } ?? engine.getMuteForInactive(identifier: id) }
    var boost: BoostLevel { app.map { engine.getBoost(for: $0) } ?? engine.getBoostForInactive(identifier: id) }

    func setVolume(_ position: Double) {
        if position > 0, isMuted { setMuted(false) }
        let gain = VolumeMapping.sliderToGain(position)
        if let app { engine.setVolume(for: app, to: gain) } else { engine.setVolumeForInactive(identifier: id, to: gain) }
    }
    func setMuted(_ muted: Bool) {
        if let app { engine.setMute(for: app, to: muted) } else { engine.setMuteForInactive(identifier: id, to: muted) }
    }
    func setBoost(_ boost: BoostLevel) {
        if let app { engine.setBoost(for: app, to: boost) } else { engine.setBoostForInactive(identifier: id, to: boost) }
    }
}

struct MenuAppRow: View {
    let model: MenuAppModel
    let playback: PlaybackController
    let speakers: [AudioDevice]
    let isMenuOpen: Bool
    let showsLevel: Bool
    let isExpanded: Bool
    let isFocused: Bool
    let onToggleOptions: () -> Void
    let onOpenEqualizer: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Button { model.bringToFront() } label: {
                    Image(nsImage: model.item.icon).resizable().frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(model.item.displayName)")
                .help("Open \(model.item.displayName)")
                if showsLevel, let app = model.app, !app.isOnCall {
                    MenuLevelBar(isActive: isMenuOpen) { model.engine.getAudioLevel(for: app) }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(model.item.displayName).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                        .help(model.item.displayName)
                    if model.app?.isOnCall == true {
                        Text("On a call, Mac only").font(.callout).foregroundStyle(MenuStyle.secondaryText)
                    } else {
                        outputButton
                    }
                }
                Spacer(minLength: 4)
                if model.app?.isOnCall != true { MenuPlaybackButtons(model: model, playback: playback) }
            }
            if model.app?.isOnCall != true {
                MenuVolumeRow(
                    name: model.item.displayName, value: model.volume, isMuted: model.isMuted, isFocused: isFocused,
                    onChange: model.setVolume, onMute: { model.setMuted(!model.isMuted) }
                )
                if isExpanded {
                    MenuOutputOptions(
                        engine: model.engine, id: model.id, speakers: speakers,
                        boost: Binding(get: { model.boost }, set: { model.setBoost($0) }), onOpenEqualizer: onOpenEqualizer
                    )
                        .transition(.opacity)
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, MenuStyle.rowPadding)
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: MenuStyle.groupRadius - 2, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2).padding(2)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private var outputButton: some View {
        MenuOutputButton(name: model.item.displayName, summary: model.outputSummary(speakers: speakers), boost: model.boost,
                         isExpanded: isExpanded, action: onToggleOptions)
    }
}

/// Names the speakers of an app or a tab and opens the choice.
struct MenuOutputButton: View {
    let name: String
    let summary: String
    let boost: BoostLevel
    let isExpanded: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Text(summary).lineLimit(1).truncationMode(.middle)
                if boost.isBoosted { Text(boost.label).fontWeight(.semibold) }
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
            }
            .font(.callout)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(MenuStyle.controlFill, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Outputs for \(name)")
        .accessibilityValue("\(summary)\(isExpanded ? ", options shown" : "")")
        .help("Choose where \(name) plays")
    }
}

extension AudioEngine {
    func outputSummary(identifier: String, speakers: [AudioDevice]) -> String {
        let ticked = tickedOutputUIDs(identifier: identifier)
        let outputs = outputChoices(from: speakers)
        let hasOneHomePod = outputs.filter(\.isAirPlay).count == 1
        let names = outputs.filter { ticked.contains($0.uid) }.map { device in
            if device.transportType == .builtIn { return "Mac" }
            // The room only matters when there are several.
            if device.isAirPlay, hasOneHomePod, ticked.count > 1, device.name.localizedCaseInsensitiveContains("HomePod") { return "HomePod" }
            return DeviceDisplayName.title(for: device)
        }
        return switch names.count {
        case 0: "Same as above"
        case 1, 2: names.joined(separator: " + ")
        default: "\(names.count) speakers"
        }
    }
}

extension MenuAppModel {
    func outputSummary(speakers: [AudioDevice]) -> String { engine.outputSummary(identifier: id, speakers: speakers) }

    func bringToFront() {
        let running = app.flatMap { NSRunningApplication(processIdentifier: $0.id) }
        running?.activate()
        // Opening a running app is what a click in the Dock does: it also brings back a minimized window. AppleScript
        // would make macOS ask for permission to control every single app.
        guard let url = running?.bundleURL ?? bundleID.flatMap({ NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }),
              url.pathExtension == "app" else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// Back, play/pause, forward. Absent when no button could be sure to control this app only.
private struct MenuPlaybackButtons: View {
    let model: MenuAppModel
    let playback: PlaybackController

    var body: some View {
        let audible = model.app.map { model.engine.getAudioLevel(for: $0) > 0.001 } ?? false
        if let bundleID = model.bundleID, let controls = playback.controls(for: bundleID, isAudible: audible) {
            HStack(spacing: 0) {
                button("Back", "backward.fill", .back, controls, bundleID)
                button(controls.isPlaying ? "Pause" : "Play", controls.isPlaying ? "pause.fill" : "play.fill", .playPause, controls, bundleID)
                    .font(.system(size: 16))
                button("Forward", "forward.fill", .forward, controls, bundleID)
            }
        }
    }

    private func button(_ title: String, _ symbol: String, _ action: PlaybackController.Action,
                        _ controls: PlaybackController.Controls, _ bundleID: String) -> some View {
        Button("\(title), \(model.item.displayName)", systemImage: symbol) {
            Task { await playback.perform(action, for: bundleID, appName: model.item.displayName) }
        }
        .labelStyle(.iconOnly)
        .buttonStyle(MenuIconButtonStyle())
        .disabled(!controls.available.contains(action))
        .help(title)
    }
}

/// Where an app or a tab plays and how loud it may get. Part of the row, so the keyboard and VoiceOver reach it in order.
struct MenuOutputOptions: View {
    let engine: AudioEngine
    let id: String
    /// What it follows when it has no choice of its own: a tab follows its browser.
    var parentID: String?
    let speakers: [AudioDevice]
    /// Absent while the browser plays the tab: Homewide can only boost what it plays itself.
    var boost: Binding<BoostLevel>?
    var onOpenEqualizer: (() -> Void)?

    private enum Choice: Hashable { case follow, single, multi }

    var body: some View {
        let outputs = engine.outputChoices(from: speakers)
        let follows = engine.followsEverything(identifier: id)
        let source = follows ? parentID ?? id : id
        let ticked = engine.tickedOutputUIDs(identifier: source)
        let mode = engine.outputMode(identifier: source)
        VStack(alignment: .leading, spacing: 8) {
            Picker("Outputs", selection: Binding<Choice>(
                get: { follows ? .follow : mode == .multi ? .multi : .single },
                set: { choice in
                    switch choice {
                    case .follow: engine.followEverything(identifier: id)
                    case .single: engine.setOutputMode(identifier: id, to: .single, visible: outputs)
                    case .multi: engine.setOutputMode(identifier: id, to: .multi, visible: outputs)
                    }
                }
            )) {
                Text("Follow").tag(Choice.follow)
                Text("Single").tag(Choice.single)
                Text("Multi").tag(Choice.multi)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            VStack(spacing: 0) {
                ForEach(outputs) { device in
                    MenuCheckRow(title: DeviceDisplayName.title(for: device), isOn: ticked.contains(device.uid)) {
                        let shown = ticked.intersection(outputs.map(\.uid))
                        let next: Set<String> = mode == .single ? [device.uid]
                            : shown.contains(device.uid) ? shown.subtracting([device.uid]) : shown.union([device.uid])
                        // At least one speaker stays on.
                        guard !next.isEmpty else { return }
                        engine.setTickedOutputs(identifier: id, to: next, visible: outputs, mode: mode)
                    }
                }
            }
            if let boost {
                HStack(spacing: 8) {
                    Text("Boost")
                    Picker("Boost", selection: boost) {
                        ForEach(BoostLevel.allCases, id: \.self) { Text($0 == .x1 ? "Off" : $0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            if let onOpenEqualizer { Button("Equalizer…", action: onOpenEqualizer).controlSize(.small) }
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
    }
}

private struct MenuCheckRow: View {
    let title: String
    let isOn: Bool
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.callout.weight(.semibold)).opacity(isOn ? 1 : 0).frame(width: 14)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 26)
            .background(isHovered ? MenuStyle.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
