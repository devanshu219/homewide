// FineTune/Views/MenuBarPopupView.swift
import AudioToolbox
import SwiftUI

/// The menu: where everything plays, then every app with its own speakers, volume and playback buttons.
/// What is rarely changed (order of the speakers, microphones, equalizer, timing) is in Settings.
struct MenuBarPopupView: View {
    @Bindable var audioEngine: AudioEngine
    @ObservedObject var updateManager: UpdateManager
    let permission: AudioRecordingPermission
    /// Tells `MediaKeyMonitor` to keep the on-screen volume display away while the menu shows the volume.
    @Bindable var popupVisibility: PopupVisibilityService
    let playback: PlaybackController

    @State private var speakers: [AudioDevice] = []
    /// The app whose speakers and boost are shown.
    @State private var expandedAppID: String?
    /// False until it is really opened: the content is built at launch, and level bars and playback run only while visible.
    @State private var isOpen = false

    @State private var navModel = PopupKeyboardNavModel()
    /// Plain state and not `@FocusState`, so reads and writes are synchronous within one key press.
    @State private var selectedRow: PopupKeyboardNavModel.RowID?
    /// The selection is drawn only after the first arrow key, so the menu opens clean.
    @State private var hasKeyboardEngaged = false
    /// `.onKeyPress` needs focus somewhere inside the view.
    @FocusState private var anchorFocused: Bool
    @State private var textEntry = PopupTextEntryCoordinator()

    @Environment(\.openSettings) private var openSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var settings: AppSettings { audioEngine.settingsManager.appSettings }
    private var focused: PopupKeyboardNavModel.RowID? { hasKeyboardEngaged ? selectedRow : nil }

    var body: some View {
        let size = settings.popupSize.dimensions
        VStack(alignment: .leading, spacing: 10) {
            header
            notices
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        MenuSpeakerGroup(engine: audioEngine, speakers: speakers, focused: focused)
                            .disabled(permission.status != .authorized)
                        if permission.status == .authorized { apps }
                    }
                }
                .scrollIndicators(.automatic)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: size.maxContentHeight)
                .clipShape(RoundedRectangle(cornerRadius: MenuStyle.groupRadius, style: .continuous))
                .onChange(of: selectedRow) { _, row in
                    guard let row else { return }
                    withAnimation(DesignTokens.Animation.hover) { proxy.scrollTo(row, anchor: .center) }
                }
                .onChange(of: expandedAppID) { _, id in
                    guard let id else { return }
                    Task {
                        // The row has its new height only after the options have opened.
                        try? await Task.sleep(for: .milliseconds(250))
                        withAnimation(DesignTokens.Animation.expand) { proxy.scrollTo(PopupKeyboardNavModel.RowID.app(persistenceID: id)) }
                    }
                }
            }
            VStack(spacing: 0) {
                MenuCommandRow(title: "Settings", symbol: "gearshape", shortcut: "⌘,") { showSettings() }
                    .keyboardShortcut(",", modifiers: .command)
                MenuCommandRow(title: "Quit Homewide", symbol: "power", shortcut: "⌘Q") { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q", modifiers: .command)
            }
        }
        .padding(size.contentPadding)
        .frame(width: size.width)
        .background {
            MenuStyle.wash
            MenuGlassInstaller().frame(width: 0, height: 0)
            WindowAppearanceBridge(appearance: settings.appearance.nsAppearance).frame(width: 0, height: 0)
        }
        .transaction { if reduceMotion { $0.animation = nil } }
        .preferredColorScheme(settings.appearance.swiftUIColorScheme)
        .environment(\.appearancePreference, settings.appearance)
        .onAppear { updateSpeakers() }
        .onChange(of: audioEngine.outputDevices) { _, _ in updateSpeakers() }
        .onChange(of: audioEngine.deviceVolumeMonitor.defaultDeviceUID) { _, _ in updateSpeakers() }
        .onChange(of: audioEngine.apps) { _, _ in syncNavOrder() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            // Every window of the app sends this, so only the menu's own window counts.
            guard Self.isMenuWindow(note.object) else { return }
            setOpen(true)
            permission.refreshStatus()
            audioEngine.bluetoothDeviceMonitor.refresh()
            CrashNotice.shared.refresh()
            updateSpeakers()
            anchorFocused = true
            textEntry.buffer = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard Self.isMenuWindow(note.object) else { return }
            setOpen(false)
            expandedAppID = nil
        }
        .focusable()
        .focusEffectDisabled()
        .focused($anchorFocused)
        // `.repeat` keeps the selection or the volume moving while a key is held.
        .onKeyPress(phases: [.down, .repeat]) { handleKeyPress($0) }
        .environment(textEntry)
        .onChange(of: textEntry.navRestoreNonce) { _, _ in anchorFocused = true }
        .background {
            Button("") { handleEscape() }.keyboardShortcut(.escape, modifiers: []).hidden()
        }
    }

    private static func isMenuWindow(_ object: Any?) -> Bool {
        (object as? NSWindow).map { String(describing: type(of: $0)).contains("FluidMenuBarExtra") } ?? false
    }

    private func setOpen(_ open: Bool) {
        isOpen = open
        popupVisibility.isVisible = open
        playback.setActive(open)
        hasKeyboardEngaged = false
        selectedRow = nil
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 8) {
            Text("Play on").font(.headline)
            Spacer()
            if let version = updateManager.availableVersion {
                Button("Update") {
                    NSApp.keyWindow?.resignKey()
                    updateManager.checkForUpdates()
                }
                .controlSize(.small)
                .help("Homewide \(version) is ready to install")
            }
            Picker("Speakers for all apps", selection: Binding(
                get: { audioEngine.globalOutputMode },
                set: { audioEngine.setGlobalOutputMode($0, visible: speakers) }
            )) {
                Text("Single").tag(DeviceSelectionMode.single)
                Text("Multi").tag(DeviceSelectionMode.multi)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .disabled(permission.status != .authorized)
            .help("Single plays on one speaker, Multi on several at once")
        }
        .padding(.leading, 4)
    }

    @ViewBuilder
    private var notices: some View {
        // Without access nothing in this menu can work, so this comes first.
        if permission.status != .authorized { PermissionBannerView(permission: permission) }
        if CrashNotice.shared.isShowing {
            notice("Homewide closed unexpectedly", action: "Report") {
                SettingsNavigation.shared.section = .report
                showSettings()
            } onClose: { CrashNotice.shared.dismiss() }
        }
        if let message = playback.errorMessage { notice(message) }
        if let message = audioEngine.browserTabs.message { notice(message, onClose: { audioEngine.browserTabs.message = nil }) }
    }

    private func notice(_ text: String, action: String? = nil, perform: @escaping () -> Void = {}, onClose: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).accessibilityHidden(true)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action { Button(action, action: perform).controlSize(.small) }
            if let onClose {
                Button("Close", systemImage: "xmark", action: onClose).labelStyle(.iconOnly).buttonStyle(MenuIconButtonStyle())
            }
        }
        .padding(MenuStyle.rowPadding)
        .menuGroup()
    }

    // MARK: Apps

    @ViewBuilder
    private var apps: some View {
        let items = audioEngine.displayableApps
        // Homewide plays all their tabs, so these browsers are silent and not in the list themselves.
        let silentBrowsers = Set(audioEngine.browserTabs.tabs.map(\.browserBundleID)).subtracting(items.map(\.id)).sorted()
        VStack(alignment: .leading, spacing: 6) {
            Text("Apps").font(.headline).padding(.leading, 4).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                if items.isEmpty, silentBrowsers.isEmpty {
                    Text("Play something and it shows up here.")
                        .foregroundStyle(MenuStyle.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                }
                ForEach(items) { item in
                    MenuAppRow(
                        model: MenuAppModel(engine: audioEngine, item: item),
                        playback: playback,
                        speakers: speakers,
                        isMenuOpen: isOpen,
                        showsLevel: settings.showLevelBars,
                        isExpanded: expandedAppID == item.id,
                        isFocused: focused == .app(persistenceID: item.id),
                        onToggleOptions: { toggleOptions(item.id) },
                        onOpenEqualizer: {
                            SettingsNavigation.shared.equalizerAppID = item.id
                            SettingsNavigation.shared.section = .equalizer
                            showSettings()
                        }
                    )
                    .id(PopupKeyboardNavModel.RowID.app(persistenceID: item.id))
                    tabRows(of: item.id)
                    if item.id != items.last?.id || !silentBrowsers.isEmpty { Divider().padding(.horizontal, MenuStyle.rowPadding) }
                }
                ForEach(silentBrowsers, id: \.self) { browser in
                    MenuBrowserHeader(browserID: browser)
                    tabRows(of: browser)
                    if browser != silentBrowsers.last { Divider().padding(.horizontal, MenuStyle.rowPadding) }
                }
            }
            .menuGroup()
        }
    }

    private func tabRows(of browser: String) -> some View {
        MenuTabRows(engine: audioEngine, browserID: browser, speakers: speakers, isMenuOpen: isOpen,
                    showsLevel: settings.showLevelBars, expandedID: expandedAppID, onToggleOptions: toggleOptions)
    }

    private func toggleOptions(_ id: String) {
        withAnimation(DesignTokens.Animation.expand) { expandedAppID = expandedAppID == id ? nil : id }
    }

    // MARK: Actions

    /// The speakers in the user's order without the hidden ones. The current one always shows, and so does everything
    /// when the filter would leave nothing: the current speaker is unknown for a moment while macOS switches.
    private func updateSpeakers() {
        let all = audioEngine.prioritySortedOutputDevices
        let current = audioEngine.deviceVolumeMonitor.defaultDeviceUID
        let shown = all.filter { $0.uid == current || !audioEngine.settingsManager.isOutputDeviceHidden($0.uid) }
        speakers = shown.isEmpty ? all : shown
        syncNavOrder()
    }

    private func showSettings() {
        // Resigning key closes the menu first. Settings then opens on the active Space, also over a full-screen app.
        NSApp.keyWindow?.resignKey()
        NSApp.activate(ignoringOtherApps: true)
        openSettings()
    }

    /// Escape cancels typing, then closes an app's options, then the menu.
    private func handleEscape() {
        if textEntry.buffer != nil {
            textEntry.buffer = nil
        } else if let expandedAppID {
            toggleOptions(expandedAppID)
        } else {
            NSApp.keyWindow?.resignKey()
        }
    }

    // MARK: Keyboard

    private func syncNavOrder() {
        navModel.syncOrder(activeDevices: speakers, appPersistenceIDs: audioEngine.displayableApps.map(\.id), isEditingPriority: false)
    }

    private func handleKeyPress(_ keyPress: KeyPress) -> KeyPress.Result {
        // `.onKeyPress` also fires for focused descendants; yield while a TextField is editing so its Return commits via onSubmit instead of activating a row.
        if NSApp.keyWindow?.firstResponder is NSTextView { return .ignored }
        // With macOS keyboard navigation on, Tab walks through every control and the focused control gets its keys.
        if NSApp.isFullKeyboardAccessEnabled, keyPress.key == .tab || !anchorFocused { return .ignored }
        // Keyboard entry mode: the popup owns every key so the anchor keeps first responder.
        if textEntry.buffer != nil {
            return handleKeyboardEditKey(keyPress)
        }
        let mods = keyPress.modifiers
        let isM = keyPress.key == KeyEquivalent("m")
        let editSeed = digitSeed(for: keyPress)
        let isRecognized: Bool = {
            switch keyPress.key {
            case .upArrow, .downArrow, .leftArrow, .rightArrow, .return, .space:
                return true
            default:
                return isM || editSeed != nil
            }
        }()
        // Wake gate: compute target locally so first-press actions never read a
        // stale selection. ↑/↓ wake without moving; action keys wake and act on
        // the default in the same press.
        let target: PopupKeyboardNavModel.RowID?
        let wokeUp: Bool
        if !hasKeyboardEngaged && isRecognized {
            hasKeyboardEngaged = true
            target = navModel.defaultFocus(defaultOutputUID: audioEngine.deviceVolumeMonitor.defaultDeviceUID)
            selectedRow = target
            wokeUp = true
        } else {
            target = selectedRow
            wokeUp = false
        }
        switch keyPress.key {
        case .upArrow:
            if wokeUp { return target == nil ? .ignored : .handled }
            if let next = navModel.previous(before: target) {
                selectedRow = next
                return .handled
            }
            return .ignored
        case .downArrow:
            if wokeUp { return target == nil ? .ignored : .handled }
            if let next = navModel.next(after: target) {
                selectedRow = next
                return .handled
            }
            return .ignored
        case .leftArrow:
            return adjustVolume(at: target, direction: -1, shift: mods.contains(.shift))
        case .rightArrow:
            return adjustVolume(at: target, direction: +1, shift: mods.contains(.shift))
        case .return, .space:
            return activate(target)
        default:
            if let editSeed, keyPress.phase == .down, target != nil {
                textEntry.buffer = editSeed
                return .handled
            }
            return isM ? toggleMute(for: target) : .ignored
        }
    }

    /// Consumes every key while entry is active so editing keystrokes never leak to navigation.
    private func handleKeyboardEditKey(_ keyPress: KeyPress) -> KeyPress.Result {
        // The Mac ⌫ key arrives as DEL (U+007F), which `KeyEquivalent.delete` doesn't match.
        if keyPress.characters == "\u{7f}" || keyPress.key == .delete {
            let next = String((textEntry.buffer ?? "").dropLast())
            textEntry.buffer = next.isEmpty ? nil : next
            return .handled
        }
        switch keyPress.key {
        case .return:
            textEntry.commitNonce += 1
            return .handled
        case .escape:
            textEntry.buffer = nil
            return .handled
        default:
            if let digit = digitSeed(for: keyPress), keyPress.phase == .down {
                let current = textEntry.buffer ?? ""
                if current.count < 4 {
                    textEntry.buffer = current + digit
                }
            }
            return .handled
        }
    }

    /// The bare digit `0`–`9` for this key press, or nil (modifier combos excluded).
    private func digitSeed(for keyPress: KeyPress) -> String? {
        guard keyPress.modifiers.intersection([.command, .control, .option]).isEmpty,
              keyPress.characters.count == 1,
              let ch = keyPress.characters.first,
              ("0"..."9").contains(ch)
        else { return nil }
        return String(ch)
    }

    private func adjustVolume(at target: PopupKeyboardNavModel.RowID?, direction: Int, shift: Bool) -> KeyPress.Result {
        guard let target else { return .ignored }
        let baseStep = audioEngine.settingsManager.appSettings.volumeHotkeyStep.sliderDelta
        let step = shift ? baseStep * 2.0 : baseStep
        let delta = step * Double(direction)
        switch target {
        case .app(let persistenceID):
            if let app = audioEngine.apps.first(where: { $0.persistenceIdentifier == persistenceID }) {
                applyAppVolumeStep(
                    currentGain: audioEngine.currentVolume(for: app),
                    currentMute: audioEngine.isMuted(for: app),
                    direction: direction,
                    delta: delta,
                    setGain: { audioEngine.setVolume(for: app, to: $0) },
                    setMute: { audioEngine.setMute(for: app, to: $0) }
                )
                return .handled
            }
            applyAppVolumeStep(
                currentGain: audioEngine.getVolumeForInactive(identifier: persistenceID),
                currentMute: audioEngine.getMuteForInactive(identifier: persistenceID),
                direction: direction,
                delta: delta,
                setGain: { audioEngine.setVolumeForInactive(identifier: persistenceID, to: $0) },
                setMute: { audioEngine.setMuteForInactive(identifier: persistenceID, to: $0) }
            )
            return .handled
        case .device(let uid):
            guard let device = speakers.first(where: { $0.uid == uid }) else {
                return .ignored
            }
            let next = min(max(audioEngine.sliderPosition(of: device.id) + delta, 0), 1)
            audioEngine.setSpeakerVolume(device.id, sliderFraction: next)
            return .handled
        }
    }

    /// Mirrors `ShortcutsRegistry.adjustTargetVolume`'s mute-edge semantics for
    /// both active and pinned-inactive app rows.
    private func applyAppVolumeStep(
        currentGain: Float,
        currentMute: Bool,
        direction: Int,
        delta: Double,
        setGain: (Float) -> Void,
        setMute: (Bool) -> Void
    ) {
        let currentSlider = VolumeMapping.gainToSlider(currentGain)
        let nextSlider = max(0.0, min(1.0, currentSlider + delta))
        let nextGain = VolumeMapping.sliderToGain(nextSlider)
        let willBeSilent = nextSlider <= 0.001
        if direction > 0 {
            if currentMute { setMute(false) }
        } else if currentMute && !willBeSilent {
            setMute(false)
        } else if !currentMute && willBeSilent {
            setMute(true)
        }
        setGain(nextGain)
    }

    private func toggleMute(for target: PopupKeyboardNavModel.RowID?) -> KeyPress.Result {
        guard let target else { return .ignored }
        switch target {
        case .app(let persistenceID):
            if let app = audioEngine.apps.first(where: { $0.persistenceIdentifier == persistenceID }) {
                audioEngine.toggleMute(for: app)
                return .handled
            }
            let current = audioEngine.getMuteForInactive(identifier: persistenceID)
            audioEngine.setMuteForInactive(identifier: persistenceID, to: !current)
            return .handled
        case .device(let uid):
            guard let device = speakers.first(where: { $0.uid == uid }) else {
                return .ignored
            }
            let current = audioEngine.deviceVolumeMonitor.muteStates[device.id] ?? false
            audioEngine.deviceVolumeMonitor.setMute(for: device.id, to: !current)
            return .handled
        }
    }

    private func activate(_ target: PopupKeyboardNavModel.RowID?) -> KeyPress.Result {
        guard let target else { return .ignored }
        switch target {
        case .device(let uid):
            guard let device = speakers.first(where: { $0.uid == uid }) else {
                return .ignored
            }
            audioEngine.tapGlobalOutput(device.uid, visible: speakers)
            // Several outputs can be ticked one after another.
            if audioEngine.globalOutputMode == .multi { return .handled }
            NSApp.keyWindow?.resignKey()
            return .handled
        case .app(let persistenceID):
            toggleOptions(persistenceID)
            return .handled
        }
    }
}
