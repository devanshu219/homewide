// FineTuneTests/UISnapshotSupport.swift
//
// Offscreen renderer and mock "world" for the UI snapshot suite.
//
// The suite draws the app's OWN SwiftUI views in-process: each view is hosted in an
// NSHostingView inside an NSWindow that the test process creates (parked far off-screen),
// then drawn into a bitmap with cacheDisplay. There is no screen capture and no permission
// is needed. Nothing here plays audio, changes devices or volumes, or touches the system.
//
// Images are written only when the environment variable FT_SNAPSHOT_DIR is set
// (pass TEST_RUNNER_FT_SNAPSHOT_DIR=<dir> to xcodebuild). See SNAPSHOT-HOWTO.md.

import AppKit
import AudioToolbox
import SwiftUI
import Testing
@testable import FineTune

// MARK: - Appearance

enum SnapshotAppearance: String, CaseIterable {
    case light
    case dark

    var nsAppearance: NSAppearance { NSAppearance(named: self == .light ? .aqua : .darkAqua)! }
    var colorScheme: ColorScheme { self == .light ? .light : .dark }
    var preference: AppearancePreference { self == .light ? .light : .dark }

    /// Flat colour the transparent parts of a render are composited onto, so PNGs are opaque.
    var backdrop: NSColor {
        self == .light ? NSColor(white: 0.86, alpha: 1) : NSColor(white: 0.11, alpha: 1)
    }
}

// MARK: - Renderer

@MainActor
enum UISnapshot {

    /// Output directory, or nil when snapshots are switched off (tests then return early and pass).
    static var outputDirectory: URL? {
        guard let raw = ProcessInfo.processInfo.environment["FT_SNAPSHOT_DIR"], !raw.isEmpty else { return nil }
        return URL(fileURLWithPath: raw, isDirectory: true)
    }

    static var isEnabled: Bool { outputDirectory != nil }

    /// Pixel scale of the written PNGs (2 = retina like a real Mac).
    static let scale: CGFloat = 2

    struct Result {
        let url: URL
        let pixelSize: CGSize
        /// Fraction of pixels that differ from the most common colour (0 = flat image).
        let variation: Double
    }

    /// How a scene is sized.
    enum Sizing {
        /// Fixed width, height from the view's ideal height.
        case width(CGFloat)
        /// Fixed size.
        case fixed(CGSize)
        /// Ideal size of the view (use when the view has its own fixed frame).
        case natural
    }

    /// Render `content` once per appearance and write `<scene>-<light|dark>.png`.
    /// `prepare` runs after the window exists and before drawing; it may drive the view
    /// (for example press an accessibility action) and then wait for SwiftUI to settle.
    @discardableResult
    static func render<Content: View>(
        scene: String,
        sizing: Sizing,
        appearances: [SnapshotAppearance] = SnapshotAppearance.allCases,
        settle: Duration = .milliseconds(350),
        prepare: ((NSHostingView<AnyView>, NSWindow, SnapshotAppearance) async -> Void)? = nil,
        @ViewBuilder content: (SnapshotAppearance) -> Content
    ) async throws -> [Result] {
        guard let dir = outputDirectory else { return [] }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        var results: [Result] = []
        for appearance in appearances {
            let root = AnyView(
                content(appearance)
                    .environment(\.colorScheme, appearance.colorScheme)
                    // The off-screen window is never key; render controls as in an active window.
                    .environment(\.controlActiveState, .key)
            )
            let host = NSHostingView(rootView: root)
            host.appearance = appearance.nsAppearance

            let initial: NSSize
            switch sizing {
            case .width(let w): initial = NSSize(width: w, height: 900)
            case .fixed(let s): initial = NSSize(width: s.width, height: s.height)
            case .natural: initial = NSSize(width: 800, height: 900)
            }

            let window = NSWindow(
                contentRect: NSRect(origin: .zero, size: initial),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            window.appearance = appearance.nsAppearance
            window.backgroundColor = .clear
            window.isOpaque = false
            window.hasShadow = false
            window.contentView = host
            window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
            window.orderBack(nil)
            defer { window.orderOut(nil); window.contentView = nil; window.close() }

            host.layoutSubtreeIfNeeded()
            await pump(settle)

            if let prepare { await prepare(host, window, appearance) }

            // Final size.
            let size: NSSize
            switch sizing {
            case .fixed(let s):
                size = NSSize(width: s.width, height: s.height)
            case .width(let w):
                host.setFrameSize(NSSize(width: w, height: 900))
                host.layoutSubtreeIfNeeded()
                let fit = host.fittingSize
                size = NSSize(width: w, height: max(1, ceil(fit.height)))
            case .natural:
                host.layoutSubtreeIfNeeded()
                let fit = host.fittingSize
                size = NSSize(width: max(1, ceil(fit.width)), height: max(1, ceil(fit.height)))
            }
            window.setContentSize(size)
            host.setFrameSize(size)
            host.layoutSubtreeIfNeeded()
            await pump(.milliseconds(250))
            host.layoutSubtreeIfNeeded()

            let url = dir.appendingPathComponent("\(scene)-\(appearance.rawValue).png")
            let result = try write(view: host, size: size, appearance: appearance, to: url)
            results.append(result)
        }
        return results
    }

    /// Lets the main run loop turn so SwiftUI applies state, onAppear work and animations.
    static func pump(_ duration: Duration) async {
        try? await Task.sleep(for: duration)
    }

    // MARK: Drawing

    private static func write(view: NSView, size: NSSize, appearance: SnapshotAppearance, to url: URL) throws -> Result {
        let pixelsWide = Int(size.width * scale)
        let pixelsHigh = Int(size.height * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelsWide,
            pixelsHigh: pixelsHigh,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            throw SnapshotError.noBitmap
        }
        rep.size = size

        // Draw the backdrop first, then the view on top.
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            appearance.backdrop.setFill()
            NSRect(origin: .zero, size: size).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        // cacheDisplay renders at the view's backing scale; draw it into a temp rep at the same
        // scale then composite into ours so retina pixel density is kept.
        guard let viewRep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw SnapshotError.noBitmap }
        view.cacheDisplay(in: view.bounds, to: viewRep)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            viewRep.draw(
                in: NSRect(origin: .zero, size: size),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: false,
                hints: nil
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let png = rep.representation(using: .png, properties: [:]) else { throw SnapshotError.noPNG }
        try png.write(to: url, options: .atomic)

        return Result(url: url, pixelSize: CGSize(width: pixelsWide, height: pixelsHigh), variation: variation(of: rep))
    }

    /// Fraction of sampled pixels that differ from the most common sampled colour.
    private static func variation(of rep: NSBitmapImageRep) -> Double {
        guard let data = rep.bitmapData else { return 0 }
        let bytesPerPixel = rep.bitsPerPixel / 8
        let width = rep.pixelsWide, height = rep.pixelsHigh
        guard bytesPerPixel >= 3, width > 0, height > 0 else { return 0 }
        var counts: [UInt32: Int] = [:]
        var total = 0
        let stepX = max(1, width / 160), stepY = max(1, height / 160)
        var y = 0
        while y < height {
            var x = 0
            while x < width {
                let p = data + y * rep.bytesPerRow + x * bytesPerPixel
                let key = (UInt32(p[0]) << 16) | (UInt32(p[1]) << 8) | UInt32(p[2])
                counts[key, default: 0] += 1
                total += 1
                x += stepX
            }
            y += stepY
        }
        guard total > 0, let top = counts.values.max() else { return 0 }
        return Double(total - top) / Double(total)
    }

    enum SnapshotError: Error { case noBitmap, noPNG }

    /// Common assertion: the file exists, the pixel size is plausible and the image is not blank.
    static func expectNotBlank(_ results: [Result], scene: String, minimumVariation: Double = 0.004,
                               sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(!results.isEmpty, "\(scene): nothing rendered", sourceLocation: sourceLocation)
        for r in results {
            #expect(FileManager.default.fileExists(atPath: r.url.path),
                    "\(r.url.lastPathComponent) missing", sourceLocation: sourceLocation)
            #expect(r.pixelSize.width >= 8 && r.pixelSize.height >= 8,
                    "\(r.url.lastPathComponent) is \(r.pixelSize)", sourceLocation: sourceLocation)
            #expect(r.variation >= minimumVariation,
                    "\(r.url.lastPathComponent) looks blank (variation \(r.variation))", sourceLocation: sourceLocation)
        }
    }
}

// MARK: - Accessibility driving

/// In-process driving of a hosted SwiftUI view through its own accessibility tree.
/// This never uses the system Accessibility permission: it walks the NSAccessibility
/// elements that the hosting view itself vends and invokes `accessibilityPerformPress`.
@MainActor
enum SnapshotDriver {

    /// SwiftUI vends private NSObject subclasses (AccessibilityNode) that implement the
    /// accessibility methods without declaring protocol conformance, so go through the ObjC runtime.
    private static func string(_ node: AnyObject, _ selector: String) -> String? {
        guard let obj = node as? NSObject, obj.responds(to: NSSelectorFromString(selector)) else { return nil }
        return obj.value(forKey: selector) as? String
    }

    private static func children(of node: AnyObject) -> [AnyObject] {
        var out: [AnyObject] = []
        if let obj = node as? NSObject, obj.responds(to: NSSelectorFromString("accessibilityChildren")),
           let kids = obj.value(forKey: "accessibilityChildren") as? [Any] {
            out += kids.compactMap { $0 as AnyObject }
        }
        if let view = node as? NSView {
            out += view.subviews
        }
        return out
    }

    /// All descendant accessibility elements of `root` (breadth first), including AppKit subviews.
    static func elements(in root: NSView, limit: Int = 6000) -> [AnyObject] {
        var out: [AnyObject] = []
        var queue: [AnyObject] = [root]
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty, out.count < limit {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            out.append(node)
            queue.append(contentsOf: children(of: node))
        }
        return out
    }

    /// Every text an element exposes (label, title, help, identifier), for matching.
    static func texts(of node: AnyObject) -> [String] {
        ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp", "accessibilityIdentifier"]
            .compactMap { string(node, $0) }
            .filter { !$0.isEmpty }
    }

    /// Calls `-accessibilityPerformPress` through the runtime.
    private static func performPress(_ node: AnyObject) -> Bool {
        guard let obj = node as? NSObject else { return false }
        let sel = NSSelectorFromString("accessibilityPerformPress")
        guard obj.responds(to: sel) else { return false }
        typealias Fn = @convention(c) (AnyObject, Selector) -> Bool
        let imp = obj.method(for: sel)
        return unsafeBitCast(imp, to: Fn.self)(obj, sel)
    }

    /// Presses the first element that exposes one of `candidates` as label, title, help or identifier.
    /// Returns whether one was found and accepted the press.
    @discardableResult
    static func press(any candidates: [String], in root: NSView, exact: Bool = true, index: Int = 0) -> Bool {
        var skipped = 0
        for node in elements(in: root) {
            let t = texts(of: node)
            guard !t.isEmpty else { continue }
            let hit = candidates.contains { c in t.contains { exact ? $0 == c : $0.localizedCaseInsensitiveContains(c) } }
            guard hit else { continue }
            if skipped < index { skipped += 1; continue }
            if performPress(node) { return true }
        }
        return false
    }

    /// Debug helper: every labelled element (role + texts), for diagnosing a scene that did not respond.
    static func dump(_ root: NSView) -> [String] {
        elements(in: root).compactMap { node in
            let t = texts(of: node)
            guard !t.isEmpty else { return nil }
            let role = string(node, "accessibilityRole") ?? "?"
            return "\(role): \(t.joined(separator: " | "))"
        }
    }
}

// MARK: - Mock icons

enum SnapshotIcons {
    /// A coloured rounded-square "app icon" with an SF Symbol, like a real Dock icon at row size.
    static func appIcon(symbol: String, color: NSColor, size: CGFloat = 64) -> NSImage {
        NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect.insetBy(dx: size * 0.04, dy: size * 0.04),
                                    xRadius: size * 0.22, yRadius: size * 0.22)
            color.setFill()
            path.fill()
            if let sym = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: size * 0.46, weight: .semibold)
                    .applying(.init(paletteColors: [.white]))
                let img = sym.withSymbolConfiguration(cfg) ?? sym
                let s = img.size
                img.draw(in: NSRect(x: (size - s.width) / 2, y: (size - s.height) / 2, width: s.width, height: s.height))
            }
            return true
        }
    }

    static func symbol(_ name: String) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)
    }
}

// MARK: - Mock providers

/// Device provider with proper output AND input lookups (the shared MockAudioDeviceMonitor
/// only indexes outputs).
@MainActor
final class SnapshotDeviceMonitor: AudioDeviceProviding {
    var outputDevices: [AudioDevice] = []
    var inputDevices: [AudioDevice] = []
    var onDeviceDisconnected: ((String, String) -> Void)?
    var onDeviceConnected: ((String, String) -> Void)?
    var onInputDeviceDisconnected: ((String, String) -> Void)?
    var onInputDeviceConnected: ((String, String) -> Void)?

    func device(for uid: String) -> AudioDevice? { outputDevices.first { $0.uid == uid } }
    func inputDevice(for uid: String) -> AudioDevice? { inputDevices.first { $0.uid == uid } }
    func start() {}
    func stop() {}
}

/// Announces its changes like the real monitor, so views redraw.
@Observable
@MainActor
final class SnapshotVolumeProvider: DeviceVolumeProviding {
    var defaultDeviceID: AudioDeviceID = 0
    var defaultDeviceUID: String?
    var defaultInputDeviceUID: String?
    var volumes: [AudioDeviceID: Float] = [:]
    var muteStates: [AudioDeviceID: Bool] = [:]
    var onVolumeChanged: ((AudioDeviceID, Float) -> Void)?
    var onExternalVolumeChange: ((AudioDeviceID, Float, Float) -> Void)?
    var onExternalMuteChange: ((AudioDeviceID, Bool) -> Void)?
    var onMuteChanged: ((AudioDeviceID, Bool) -> Void)?
    var onDefaultDeviceChanged: ((String) -> Void)?
    var onDefaultInputDeviceChanged: ((String) -> Void)?
    var tiers: [AudioDeviceID: VolumeControlTier] = [:]

    @discardableResult func setDefaultDevice(_ deviceID: AudioDeviceID) -> Bool { true }
    @discardableResult func setDefaultInputDevice(_ deviceID: AudioDeviceID) -> Bool { true }
    func setVolume(for deviceID: AudioDeviceID, to volume: Float) { volumes[deviceID] = volume }
    func setMute(for deviceID: AudioDeviceID, to muted: Bool) { muteStates[deviceID] = muted }
    func outputVolumeBackend(for deviceID: AudioDeviceID) -> VolumeControlTier { tiers[deviceID] ?? .hardware }
    func start() {}
    func stop() {}
}

// MARK: - The mock world

/// Everything the real views need, built from mocks: an engine fed by a stub process monitor,
/// a recording tap factory (no audio is ever tapped), a temp-dir settings store, and the
/// concrete DeviceVolumeMonitor that MenuBarPopupView requires (never started, so it reads no hardware).
@MainActor
final class SnapshotWorld {

    // Stable ids/uids for the mock hardware.
    enum Dev {
        static let speakers = "snap-builtin-speakers"
        static let airplay = "snap-airplay-homepod"
        static let bluetooth = "snap-bt-headphones"
        static let display = "snap-display-hdmi"
        static let usb = "snap-usb-dac"
        static let micBuiltIn = "snap-builtin-mic"
        static let micUSB = "snap-usb-mic"
        static let micBT = "snap-bt-mic"
    }

    /// The concrete DeviceVolumeMonitor that MenuBarPopupView reads is never started, so its
    /// default device id stays AudioDeviceID.unknown (0) and it cannot be seeded from outside the
    /// Audio module. Giving the built-in speakers that same id 0 makes the popup draw them as the
    /// default output, which is the state a real popup is almost always in.
    static let speakersID: AudioDeviceID = 0

    let tempDir: URL
    let settings: SettingsManager
    let deviceMonitor = SnapshotDeviceMonitor()
    let volumeProvider = SnapshotVolumeProvider()
    let processMonitor = StubProcessMonitor()
    let permission = AudioRecordingPermission()
    let profileManager = AutoEQProfileManager()
    let engine: AudioEngine
    let volumeMonitor: DeviceVolumeMonitor
    /// One Sparkle updater for the whole run (it is created but never asked to check).
    static let sharedUpdateManager = UpdateManager()
    var updateManager: UpdateManager { Self.sharedUpdateManager }
    let accessibility = AccessibilityPermissionService()
    let mediaKeyStatus = MediaKeyStatus()
    let popupVisibility = PopupVisibilityService()
    let hud: HUDWindowController
    let mediaKeyMonitor: MediaKeyMonitor
    let shortcutsRegistry: ShortcutsRegistry
    private(set) var taps: [pid_t: RecordingProcessTapController] = [:]

    var outputs: [AudioDevice] = []
    var inputs: [AudioDevice] = []
    var apps: [AudioApp] = []

    init(appearance: SnapshotAppearance, permissionStatus: AudioCapturePermissionStatus = .authorized) {
        tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("FineTuneUISnapshot-\(UUID().uuidString)")
        settings = SettingsManager(directory: tempDir)
        // AudioRecordingPermission re-reads the real TCC state whenever the test host activates, which flips
        // injected scenes to "denied". The env override makes that refresh a no-op for authorized worlds.
        if permissionStatus == .authorized {
            setenv("HOMEWIDE_ASSUME_AUDIO_PERMISSION", "1", 1)
        } else {
            unsetenv("HOMEWIDE_ASSUME_AUDIO_PERMISSION")
        }
        permission.status = permissionStatus

        let box = TapBox()
        engine = AudioEngine(
            permission: permission,
            settingsManager: settings,
            autoEQProfileManager: profileManager,
            deviceProvider: deviceMonitor,
            processMonitor: processMonitor,
            deviceVolumeMonitor: volumeProvider,
            tapFactory: { app, uids, _ in
                let tap = RecordingProcessTapController(app: app, deviceUIDs: uids)
                box.taps[app.id] = tap
                return tap
            },
            startMonitorsAutomatically: false
        )
        tapBox = box
        volumeMonitor = DeviceVolumeMonitor(deviceMonitor: AudioDeviceMonitor(), settingsManager: settings)

        hud = HUDWindowController(settingsManager: settings, mediaKeyStatus: mediaKeyStatus, popupVisibility: popupVisibility)
        mediaKeyMonitor = MediaKeyMonitor(
            decoder: SnapshotNullDecoder(),
            audioEngine: engine,
            settingsManager: settings,
            accessibility: SnapshotTrust(),
            hudController: hud,
            popupVisibility: popupVisibility,
            mediaKeyStatus: mediaKeyStatus
        )
        shortcutsRegistry = ShortcutsRegistry(
            settings: settings,
            popupController: MenuBarPopupController(),
            resolver: TargetAppResolver(ownBundleID: "com.finetuneapp.FineTune"),
            audioEngine: engine,
            hud: hud
        )

        var s = settings.appSettings
        s.appearance = appearance.preference
        settings.updateAppSettings(s)
    }

    private var tapBox: TapBox!
    private final class TapBox { var taps: [pid_t: RecordingProcessTapController] = [:] }

    // MARK: Fixtures

    func makeDevice(_ id: AudioDeviceID, _ uid: String, _ name: String, symbol: String,
                    transport: TransportType, autoEQ: Bool = false) -> AudioDevice {
        var d = AudioDevice(id: id, uid: uid, name: name, icon: SnapshotIcons.symbol(symbol), supportsAutoEQ: autoEQ)
        d.transportType = transport
        return d
    }

    /// Output devices: MacBook speakers, AirPlay speaker, Bluetooth headphones with a very long name, HDMI display, USB DAC.
    func installStandardDevices(longDeviceName: Bool = true) {
        outputs = [
            makeDevice(Self.speakersID, Dev.speakers, "MacBook Pro Speakers", symbol: "laptopcomputer", transport: .builtIn),
            makeDevice(202, Dev.airplay, "Living Room HomePod", symbol: "homepod", transport: .airPlay),
            makeDevice(203, Dev.bluetooth,
                       longDeviceName ? "Robin's Beats Studio Pro Wireless Headphones (Bluetooth)" : "AirPods Pro",
                       symbol: "headphones", transport: .bluetooth, autoEQ: true),
            makeDevice(204, Dev.display, "LG UltraFine Display Audio", symbol: "display", transport: .hdmi),
            makeDevice(205, Dev.usb, "Topping E30 USB DAC", symbol: "cable.connector", transport: .usb, autoEQ: true)
        ]
        inputs = [
            makeDevice(301, Dev.micBuiltIn, "MacBook Pro Microphone", symbol: "mic", transport: .builtIn),
            makeDevice(302, Dev.micUSB, "Shure MV7 USB Microphone", symbol: "mic.fill", transport: .usb),
            makeDevice(303, Dev.micBT, "Robin's Beats Studio Pro Wireless Headphones (Bluetooth)", symbol: "headphones", transport: .bluetooth)
        ]
        deviceMonitor.outputDevices = outputs
        deviceMonitor.inputDevices = inputs
        volumeProvider.defaultDeviceUID = Dev.speakers
        volumeProvider.defaultDeviceID = Self.speakersID
        volumeProvider.defaultInputDeviceUID = Dev.micBuiltIn
        for (i, d) in outputs.enumerated() {
            volumeProvider.volumes[d.id] = [0.62, 0.45, 0.80, 0.30, 1.0][i]
        }
        volumeProvider.muteStates[204] = true
        volumeProvider.tiers[204] = .ddc
        volumeProvider.tiers[205] = .software
    }

    /// Apps with varied state: volume, boost, mute, two-output mode, pinned-inactive, very long name.
    func installStandardApps() {
        let defs: [(pid_t, String, String, String, NSColor)] = [
            (3101, "Spotify", "com.spotify.client", "music.note", NSColor(red: 0.11, green: 0.73, blue: 0.33, alpha: 1)),
            (3102, "Safari", "com.apple.Safari", "safari", NSColor(red: 0.12, green: 0.5, blue: 0.95, alpha: 1)),
            (3103, "Zoom Workplace", "us.zoom.xos", "video.fill", NSColor(red: 0.18, green: 0.45, blue: 0.98, alpha: 1)),
            (3104, "Music", "com.apple.Music", "music.quarternote.3", NSColor(red: 0.98, green: 0.2, blue: 0.3, alpha: 1)),
            (3105, "Microsoft Teams (work or school) Helper (Renderer) with an unreasonably long process name",
             "com.microsoft.teams2.helper", "person.2.fill", NSColor(red: 0.35, green: 0.35, blue: 0.75, alpha: 1)),
            (3106, "Logic Pro", "com.apple.logic10", "pianokeys", NSColor(red: 0.3, green: 0.3, blue: 0.32, alpha: 1))
        ]
        apps = defs.map { pid, name, bundle, symbol, color in
            AudioApp(id: pid, processObjectIDs: [AudioObjectID(pid)], name: name,
                     icon: SnapshotIcons.appIcon(symbol: symbol, color: color), bundleID: bundle)
        }
        processMonitor.activeApps = apps

        // Route to devices and set state through the real engine API.
        func app(_ pid: pid_t) -> AudioApp { apps.first { $0.id == pid }! }

        engine.setDevice(for: app(3101), deviceUID: Dev.speakers)
        engine.setVolume(for: app(3101), to: 0.75)

        engine.setDevice(for: app(3102), deviceUID: Dev.bluetooth)
        engine.setVolume(for: app(3102), to: 1.0)
        engine.setBoost(for: app(3102), to: .x2)

        engine.setDevice(for: app(3103), deviceUID: Dev.speakers)
        engine.setVolume(for: app(3103), to: 0.5)
        engine.setMute(for: app(3103), to: true)

        // Music: two-output mode on the speakers and the AirPlay speaker.
        engine.setDevice(for: app(3104), deviceUID: Dev.speakers)
        engine.setVolume(for: app(3104), to: 0.6)
        engine.setSelectedDeviceUIDs(for: app(3104), to: [Dev.speakers, Dev.airplay])
        engine.setDeviceSelectionMode(for: app(3104), to: .multi)

        engine.setDevice(for: app(3105), deviceUID: Dev.display)
        engine.setVolume(for: app(3105), to: 0.35)

        // Logic Pro: pinned, then goes inactive (not in the active list).
        engine.setDevice(for: app(3106), deviceUID: Dev.usb)
        engine.setVolume(for: app(3106), to: 0.9)
        engine.pinApp(app(3106))
        processMonitor.activeApps = apps.filter { $0.id != 3106 }

        let levels: [pid_t: Float] = [3101: 0.62, 3102: 0.8, 3103: 0.0, 3104: 0.4, 3105: 0.15]
        for (pid, level) in levels { tapBox.taps[pid]?.audioLevel = level }
        taps = tapBox.taps
    }

    /// Edge-case: nothing playing.
    func installNoApps() {
        processMonitor.activeApps = []
    }

    /// What the menu believes macOS is playing. Tests never read the real one and never send a command.
    var nowPlaying: PlaybackController.NowPlaying? = .init(app: "com.apple.WebKit.GPU", parent: "com.apple.Safari", playing: true, commands: [0, 1, 2, 4])
    var running: Set<String> = ["com.spotify.client", "com.apple.Music"]
    private(set) var sentCommands: [PlaybackController.Command] = []
    lazy var playback: PlaybackController = {
        let playing = nowPlaying, running = running
        return PlaybackController(read: { playing }, sendCommand: { [weak self] in self?.sentCommands.append($0) },
                                  runScript: { _ in true }, isRunning: { running.contains($0) })
    }()

    /// Everything plays on the HomePod and the Mac, as when macOS plays on the HomePod.
    func playOnHomePodAndMac() {
        volumeProvider.defaultDeviceUID = Dev.airplay
        volumeProvider.defaultDeviceID = 202
        engine.setGlobalOutputs(AppOutputOverride(mac: true, airPlay: true, multi: true))
    }

    func makePopup() -> MenuBarPopupView {
        MenuBarPopupView(audioEngine: engine, updateManager: updateManager, permission: permission,
                         popupVisibility: popupVisibility, playback: playback)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: tempDir)
    }

    deinit { try? FileManager.default.removeItem(at: tempDir) }
}

// MARK: - Small stubs

final class SnapshotNullDecoder: MediaKeyEventDecoding, @unchecked Sendable {
    func decode(data1: Int) -> MediaKeyEvent? { nil }
}

@MainActor
final class SnapshotTrust: AccessibilityTrustProviding {
    var isTrusted: Bool { true }
    func refresh() {}
}
