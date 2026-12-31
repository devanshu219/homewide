// FineTune/Views/Menu/MenuTabRows.swift
import SwiftUI

/// The tabs of one browser that play something, under the browser's own row.
struct MenuTabRows: View {
    let engine: AudioEngine
    let browserID: String
    let speakers: [AudioDevice]
    let isMenuOpen: Bool
    let showsLevel: Bool
    let expandedID: String?
    let onToggleOptions: (String) -> Void

    var body: some View {
        ForEach(engine.browserTabs.tabs(of: browserID)) { tab in
            MenuTabRow(engine: engine, tab: tab, speakers: speakers, isMenuOpen: isMenuOpen, showsLevel: showsLevel,
                       isExpanded: expandedID == tab.id) { onToggleOptions(tab.id) }
                .id(PopupKeyboardNavModel.RowID.app(persistenceID: tab.id))
        }
    }
}

/// Stands above the tabs when the browser itself makes no sound, because Homewide plays all of them.
struct MenuBrowserHeader: View {
    let browserID: String

    var body: some View {
        HStack(spacing: 8) {
            Image(nsImage: DisplayableApp.loadIcon(bundleID: browserID)).resizable().frame(width: 30, height: 30).accessibilityHidden(true)
            Text(Self.name(of: browserID)).fontWeight(.medium)
            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .padding(.horizontal, MenuStyle.rowPadding)
    }

    static func name(of bundleID: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
            .map { FileManager.default.displayName(atPath: $0.path).replacingOccurrences(of: ".app", with: "") } ?? "Browser"
    }
}

private struct MenuTabRow: View {
    let engine: AudioEngine
    let tab: BrowserTab
    let speakers: [AudioDevice]
    let isMenuOpen: Bool
    let showsLevel: Bool
    let isExpanded: Bool
    let onToggleOptions: () -> Void

    private var tabs: BrowserTabs { engine.browserTabs }

    var body: some View {
        let follows = engine.followsEverything(identifier: tab.id)
        let player = engine.apps.first { $0.bundleID == tab.id }
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if showsLevel, let player { MenuLevelBar(isActive: isMenuOpen) { engine.getAudioLevel(for: player) } }
                VStack(alignment: .leading, spacing: 3) {
                    Text(tab.name).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.tail)
                        .help(tab.site.isEmpty ? tab.name : "\(tab.name)\n\(tab.site)")
                    MenuOutputButton(
                        name: tab.name, summary: engine.outputSummary(identifier: follows ? tab.browserBundleID : tab.id, speakers: speakers),
                        boost: follows ? .x1 : boost, isExpanded: isExpanded, action: onToggleOptions
                    )
                }
                Spacer(minLength: 4)
                HStack(spacing: 0) {
                    button("Back 10 seconds", "backward.fill", .back)
                    button(tab.isPlaying ? "Pause" : "Play", tab.isPlaying ? "pause.fill" : "play.fill", .playPause).font(.system(size: 16))
                    button("Forward 10 seconds", "forward.fill", .forward)
                }
            }
            MenuVolumeRow(
                name: tab.name, value: tab.volume, isMuted: tab.isMuted,
                onChange: { tabs.setVolume($0, for: tab) }, onMute: { tabs.setMuted(!tab.isMuted, for: tab) }
            )
            if isExpanded {
                MenuOutputOptions(
                    engine: engine, id: tab.id, parentID: tab.browserBundleID, speakers: speakers,
                    boost: follows ? nil : Binding(get: { boost }, set: { setBoost($0, player: player) })
                )
                .transition(.opacity)
            }
        }
        .padding(.leading, 38)
        .padding(.vertical, 6)
        .padding(.horizontal, MenuStyle.rowPadding)
        .accessibilityElement(children: .contain)
    }

    private var boost: BoostLevel { engine.getBoostForInactive(identifier: tab.id) }

    private func setBoost(_ boost: BoostLevel, player: AudioApp?) {
        if let player { engine.setBoost(for: player, to: boost) } else { engine.setBoostForInactive(identifier: tab.id, to: boost) }
    }

    private func button(_ title: String, _ symbol: String, _ action: PlaybackController.Action) -> some View {
        Button("\(title), \(tab.name)", systemImage: symbol) { tabs.perform(action, for: tab) }
            .labelStyle(.iconOnly)
            .buttonStyle(MenuIconButtonStyle())
            .help(title)
    }
}
