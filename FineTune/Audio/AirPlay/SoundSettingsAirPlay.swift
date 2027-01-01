// FineTune/Audio/AirPlay/SoundSettingsAirPlay.swift
import AppKit
import ApplicationServices

/// Connects an AirPlay speaker the way the user would: by selecting it in System Settings > Sound.
///
/// macOS creates the AirPlay Core Audio output only while a session is connected and removes it as soon as the
/// system output moves elsewhere, so the speaker disappears from every app's device list. There is no public API
/// to reconnect it; the only supported route is that Sound list, which this drives through accessibility.
/// The window is moved past the edge of the screen while System Settings is still hidden, so there is no opening
/// animation. macOS puts it back on screen when it is shown, and it is moved away again within a few frames.
/// It needs the Accessibility permission; without it `connect` and `listSpeakers` fail with `.notTrusted`.
@MainActor
enum SoundSettingsAirPlay {

    enum Failure: Error, Equatable {
        case notTrusted
        case settingsUnavailable
        case speakerNotListed(String)
        case selectionFailed
    }

    /// One row of the Sound output list as read from the accessibility tree.
    struct Row: Equatable {
        let name: String
        let type: String
    }

    // MARK: Pure logic (unit tested)

    /// The words the Type column uses, in every language macOS ships. System Settings follows the system language while
    /// this app is English only, so the text cannot be looked up for one language. Keys are transport types.
    nonisolated static let airPlayTypes = typeNames(for: ["airp"], fallback: ["AirPlay", "البث السريع", "隔空播放"])
    nonisolated static let builtInTypes = typeNames(for: ["bltn", "ispk"], fallback: ["Built-in"])

    nonisolated static func typeNames(for keys: [String], fallback: Set<String>) -> Set<String> {
        let table = "/System/Library/ExtensionKit/Extensions/Sound.appex/Contents/Resources/SoundSources.loctable"
        let languages = NSDictionary(contentsOfFile: table) as? [String: Any] ?? [:]
        let found = languages.values.compactMap { $0 as? [String: Any] }.flatMap { strings in keys.compactMap { strings[$0] as? String } }
        return Set((fallback.union(found)).map { $0.lowercased() })
    }

    nonisolated static func isAirPlay(_ row: Row) -> Bool { airPlayTypes.contains(row.type.lowercased()) }
    nonisolated static func isBuiltIn(_ row: Row) -> Bool { builtInTypes.contains(row.type.lowercased()) }

    /// Names of AirPlay speakers in the order the list shows them, without duplicates.
    nonisolated static func airPlaySpeakerNames(in rows: [Row]) -> [String] {
        var seen = Set<String>()
        return rows
            .filter(isAirPlay)
            .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// A TV can announce itself with another apostrophe or space than the Sound list shows, so only letters and digits count.
    nonisolated static func isSameSpeaker(_ a: String, _ b: String) -> Bool {
        func key(_ name: String) -> String { String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains)) }
        return a == b || (!key(a).isEmpty && key(a) == key(b))
    }

    // MARK: Public API

    nonisolated static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Shows the system prompt for the Accessibility permission (once) and returns the current trust state.
    @discardableResult
    static func requestTrust() -> Bool {
        let trusted = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary)
        if !trusted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
        return trusted
    }

    /// AirPlay speakers currently listed in System Settings > Sound.
    static func listSpeakers() async -> Result<[String], Failure> {
        guard isTrusted else { return .failure(.notTrusted) }
        guard let session = await openSoundPane() else { return .failure(.settingsUnavailable) }
        defer { session.close() }
        guard let table = await session.waitForRows() else { return .failure(.settingsUnavailable) }
        return .success(airPlaySpeakerNames(in: table.map(\.row)))
    }

    /// Every row of the output list (any type), for diagnostics.
    static func allRows() async -> [Row] {
        guard isTrusted, let session = await openSoundPane() else { return [] }
        defer { session.close() }
        return await session.waitForRows(timeout: 20)?.map(\.row) ?? []
    }

    /// Selects `name` in the Sound output list. Succeeds once the row is selected; the caller waits for the
    /// AirPlay output to appear.
    static func connect(name: String) async -> Result<Void, Failure> {
        guard isTrusted else { return .failure(.notTrusted) }
        guard let session = await openSoundPane() else { return .failure(.settingsUnavailable) }
        defer { session.close() }
        let isTarget: ([TableRow]) -> Bool = { rows in
            rows.contains { isAirPlay($0.row) && isSameSpeaker($0.row.name, name) }
        }
        guard let table = await session.waitForRows(timeout: 25, isComplete: isTarget) else { return .failure(.settingsUnavailable) }
        guard let target = table.first(where: { isAirPlay($0.row) && isSameSpeaker($0.row.name, name) }) else { return .failure(.speakerNotListed(name)) }
        let status = AXUIElementSetAttributeValue(target.element, kAXSelectedAttribute as CFString, kCFBooleanTrue)
        guard status == .success else { return .failure(.selectionFailed) }
        // Give macOS a moment to start the connection before the pane is closed.
        try? await Task.sleep(for: .seconds(1.5))
        return .success(())
    }

    // MARK: System Settings session

    fileprivate struct TableRow {
        let row: Row
        let element: AXUIElement
    }

    @MainActor fileprivate final class Session {
        let app: NSRunningApplication
        let wasRunning: Bool
        let previousFrontmost: NSRunningApplication?
        /// Where the window was before it was parked off-screen; System Settings remembers its last position.
        fileprivate var parkedFrom: CGPoint?
        init(app: NSRunningApplication, wasRunning: Bool, previousFrontmost: NSRunningApplication?) {
            self.app = app; self.wasRunning = wasRunning; self.previousFrontmost = previousFrontmost
        }

        /// Reads the output table once the pane has loaded. AirPlay speakers appear a few seconds after the built-in
        /// outputs, so this waits until `isComplete` is satisfied or `timeout` passes, and returns whatever was read.
        func waitForRows(timeout: Double = 12, isComplete: ([TableRow]) -> Bool = { _ in false }) async -> [TableRow]? {
            let root = AXUIElementCreateApplication(app.processIdentifier)
            let started = Date()
            var best: [TableRow]?
            var lastChange = Date()
            while Date().timeIntervalSince(started) < timeout {
                let rows = SoundSettingsAirPlay.outputRows(in: root)
                if rows.contains(where: { SoundSettingsAirPlay.isBuiltIn($0.row) || SoundSettingsAirPlay.isAirPlay($0.row) }) {
                    if best?.map(\.row) != rows.map(\.row) { lastChange = Date() }
                    best = rows
                    if isComplete(rows) { return rows }
                    // No named target: the list is settled once it has not changed for 4 seconds.
                    if Date().timeIntervalSince(lastChange) > 4 { return rows }
                }
                try? await Task.sleep(for: .milliseconds(300))
            }
            return best
        }

        /// Closes System Settings again if this session was what opened it, and gives focus back.
        func close() {
            previousFrontmost?.activate()
            guard !wasRunning else { return }
            guard let parkedFrom else { app.terminate(); return }
            // Hidden first, so moving the window back to where the user had it is not seen.
            app.hide()
            Task { [app] in
                try? await Task.sleep(for: .milliseconds(250))
                if let window = SoundSettingsAirPlay.window(of: app) { SoundSettingsAirPlay.move(window, to: parkedFrom) }
                app.terminate()
            }
        }
    }

    private static func openSoundPane() async -> Session? {
        let bundleID = "com.apple.systempreferences"
        let wasRunning = !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Sound-Settings.extension") else { return nil }
        let previousFrontmost = NSWorkspace.shared.frontmostApplication
        // macOS only starts looking for AirPlay speakers while the Sound window is in front. System Settings is opened
        // hidden, its window parked and only then brought forward. A window the user has open stays in place.
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = wasRunning
        configuration.hides = !wasRunning
        _ = try? await NSWorkspace.shared.open(url, configuration: configuration)
        for _ in 0..<40 {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first {
                let session = Session(app: app, wasRunning: wasRunning, previousFrontmost: previousFrontmost)
                if !wasRunning {
                    session.parkedFrom = await parkWindow(of: app)
                    app.unhide()
                    app.activate()
                    await keepParked(app)
                }
                return session
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    /// Moves the window past the right edge of the rightmost screen as soon as it exists. Returns where it was.
    private static func parkWindow(of app: NSRunningApplication) async -> CGPoint? {
        for _ in 0..<1000 {
            if let window = window(of: app), let origin = position(of: window) {
                move(window, to: parkingSpot(screens: NSScreen.screens.map(\.frame)))
                return origin
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// macOS moves the window fully on screen when the app is shown. Moves it back out as soon as that happens.
    private static func keepParked(_ app: NSRunningApplication) async {
        let spot = parkingSpot(screens: NSScreen.screens.map(\.frame))
        let deadline = ContinuousClock.now + .seconds(1.5)
        while ContinuousClock.now < deadline {
            if let window = window(of: app), let origin = position(of: window), abs(origin.x - spot.x) > 2 {
                move(window, to: spot)
            }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }

    /// One pixel stays on screen: macOS pulls a window that is fully outside back in. Accessibility coordinates start
    /// at the top left of the first screen.
    nonisolated static func parkingSpot(screens: [CGRect]) -> CGPoint {
        guard let primary = screens.first, let right = screens.max(by: { $0.maxX < $1.maxX }) else { return .zero }
        return CGPoint(x: right.maxX - 1, y: primary.maxY - right.minY - 1)
    }

    fileprivate static func window(of app: NSRunningApplication) -> AXUIElement? {
        var value: CFTypeRef?
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value) == .success else { return nil }
        return (value as? [AXUIElement])?.first
    }

    private static func position(of window: AXUIElement) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        var point = CGPoint.zero
        return AXValueGetValue(value as! AXValue, .cgPoint, &point) ? point : nil
    }

    fileprivate static func move(_ window: AXUIElement, to point: CGPoint) {
        var point = point
        guard let value = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, value)
    }

    // MARK: Accessibility tree

    /// Every row of the Sound output table: a row whose cells hold the device name and its type.
    fileprivate static func outputRows(in root: AXUIElement) -> [TableRow] {
        var result: [TableRow] = []
        var visited = 0
        func walk(_ element: AXUIElement, depth: Int) {
            guard depth < 24, visited < 4000 else { return }
            visited += 1
            if role(of: element) == kAXRowRole as String {
                let texts = staticTexts(in: element)
                if texts.count >= 2 {
                    result.append(TableRow(row: Row(name: texts[0], type: texts[1]), element: element))
                }
                return
            }
            for child in children(of: element) { walk(child, depth: depth + 1) }
        }
        walk(root, depth: 0)
        return result
    }

    private static func staticTexts(in element: AXUIElement) -> [String] {
        var texts: [String] = []
        func walk(_ el: AXUIElement, depth: Int) {
            guard depth < 8 else { return }
            if role(of: el) == kAXStaticTextRole as String, let value = stringValue(of: el), !value.isEmpty {
                texts.append(value)
            }
            for child in children(of: el) { walk(child, depth: depth + 1) }
        }
        walk(element, depth: 0)
        return texts
    }

    private static func role(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func stringValue(of element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(of element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let list = value as? [AXUIElement] else { return [] }
        return list
    }
}
