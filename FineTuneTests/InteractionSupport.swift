// FineTuneTests/InteractionSupport.swift
//
// Real-input harness for the interaction tests.
//
// The snapshot suite only draws pictures. This harness hosts REAL views in an NSWindow that the
// test creates (parked far off screen, never captured) and drives them with synthetic NSEvents
// delivered through NSWindow.sendEvent, exactly the path a real mouse event takes after the
// window server hands it to the app. No screen capture, no Accessibility permission, no sound.
//
// Geometry is found through the hosted view's own accessibility tree (the same technique as
// SnapshotDriver) and every position is expressed in WINDOW coordinates (origin bottom-left).
//
// This file deliberately depends on nothing but AppKit, SwiftUI and the app's public view types,
// so the same file can be copied unchanged into the pre-restyle sources for the A/B comparison.

import AppKit
import AudioToolbox
import SwiftUI
import Testing
@testable import FineTune

// MARK: - Recorder

/// Counts every action a scene's closures fire and keeps the ordered trace of slider values.
@MainActor
final class InteractionRecorder {
    private(set) var counts: [String: Int] = [:]
    /// Ordered values written by sliders, keyed by control name.
    private(set) var traces: [String: [Double]] = [:]
    /// Order of every event ("name" or "name=value"), for diagnostics.
    private(set) var log: [String] = []

    func hit(_ key: String) {
        counts[key, default: 0] += 1
        log.append(key)
    }

    func value(_ key: String, _ v: Double) {
        traces[key, default: []].append(v)
        log.append("\(key)=\(String(format: "%.3f", v))")
    }

    func count(_ key: String) -> Int { counts[key] ?? 0 }
    func trace(_ key: String) -> [Double] { traces[key] ?? [] }
    var totalHits: Int { counts.values.reduce(0, +) }

    func reset() {
        counts = [:]
        traces = [:]
        log = []
    }
}

// MARK: - Accessibility geometry

struct AXItem {
    let object: NSObject
    let role: String
    let texts: [String]
    /// Window coordinates (origin bottom-left).
    let frame: CGRect

    var center: CGPoint { CGPoint(x: frame.midX, y: frame.midY) }

    func matches(_ needle: String, exact: Bool) -> Bool {
        texts.contains { exact ? $0 == needle : $0.localizedCaseInsensitiveContains(needle) }
    }
}

// MARK: - Rig

/// An NSWindow + NSHostingView pair that can receive synthetic mouse input.
@MainActor
final class InteractionRig {

    /// A non-activating panel, like the FluidMenuBarExtra popup: it can be the key window while the
    /// application stays inactive, which is what SwiftUI gestures need to accept the first click.
    final class RigWindow: NSPanel {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        /// Titled windows are normally kept on a screen; the rig parks its window far off screen.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    let window: RigWindow
    let host: NSHostingView<AnyView>
    let recorder: InteractionRecorder
    /// Set to an open dropdown panel to look up and click items in it instead of in the hosted window.
    var dropdown: NSWindow?
    private var target: NSWindow { dropdown ?? window }
    private var eventNumber = 1000
    private var enteredAreas: [ObjectIdentifier: NSTrackingArea] = [:]
    private(set) var lastMouse = CGPoint(x: -1, y: -1)

    /// - Parameters:
    ///   - makeKey: order the (off screen) window front and make it key, as a popup panel is while it is shown.
    init<Content: View>(
        size: CGSize,
        recorder: InteractionRecorder = InteractionRecorder(),
        dark: Bool = true,
        makeKey: Bool = true,
        production: Bool = false,
        @ViewBuilder content: () -> Content
    ) {
        self.recorder = recorder
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let inner = AnyView(content().environment(\.colorScheme, dark ? .dark : .light))
        if production {
            // Mirrors FluidMenuBarExtraWindow and its RootViewModifier: a titled, non-activating, full-size-content
            // utility panel with a visual-effect content view and a hosting view that ignores safe areas.
            host = NSHostingView(rootView: AnyView(
                inner
                    .edgesIgnoringSafeArea(.all)
                    .fixedSize()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
            ))
            host.sizingOptions = []
            host.isVerticalContentSizeConstraintActive = false
            host.isHorizontalContentSizeConstraintActive = false
            host.translatesAutoresizingMaskIntoConstraints = false
        } else {
            host = NSHostingView(rootView: inner)
        }
        host.appearance = appearance
        window = RigWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: production ? [.titled, .nonactivatingPanel, .utilityWindow, .fullSizeContentView] : [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.becomesKeyOnlyIfNeeded = false
        window.isReleasedWhenClosed = false
        window.appearance = appearance
        window.hasShadow = false
        window.acceptsMouseMovedEvents = true
        if production {
            window.isMovable = false
            window.isMovableByWindowBackground = false
            window.isFloatingPanel = true
            window.level = .statusBar
            window.isOpaque = false
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.collectionBehavior = [.stationary, .moveToActiveSpace, .fullScreenAuxiliary]
            window.hidesOnDeactivate = false
            window.standardWindowButton(.closeButton)?.isHidden = true
            window.standardWindowButton(.miniaturizeButton)?.isHidden = true
            window.standardWindowButton(.zoomButton)?.isHidden = true
            let effect = NSVisualEffectView()
            effect.blendingMode = .behindWindow
            effect.state = .active
            effect.material = .popover
            window.contentView = effect
            effect.addSubview(host)
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: effect.topAnchor),
                host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
                host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
                host.leadingAnchor.constraint(equalTo: effect.leadingAnchor)
            ])
            window.setContentSize(size)
        } else {
            window.backgroundColor = NSColor(white: dark ? 0.12 : 0.9, alpha: 1)
            window.isOpaque = true
            window.contentView = host
        }
        window.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        if makeKey {
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderBack(nil)
        }
        if !production { host.setFrameSize(size) }
        host.layoutSubtreeIfNeeded()
        // Lets the hosted accessibility tree be queried in-process (no system permission involved).
        NSApp.accessibilitySetValue(true as NSNumber, forAttribute: NSAccessibility.Attribute(rawValue: "AXManualAccessibility"))
    }

    func close() {
        window.orderOut(nil)
        window.contentView = nil
        window.close()
    }

    // MARK: Run loop

    func pump(_ ms: Int = 120) async {
        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(ms))
        host.layoutSubtreeIfNeeded()
    }

    // MARK: Accessibility

    private func string(_ node: NSObject, _ key: String) -> String? {
        guard node.responds(to: NSSelectorFromString(key)) else { return nil }
        return node.value(forKey: key) as? String
    }

    private func children(of node: NSObject) -> [NSObject] {
        var out: [NSObject] = []
        if node.responds(to: NSSelectorFromString("accessibilityChildren")),
           let kids = node.value(forKey: "accessibilityChildren") as? [Any] {
            out += kids.compactMap { $0 as? NSObject }
        }
        if let view = node as? NSView { out += view.subviews }
        return out
    }

    private func screenFrame(of node: NSObject) -> CGRect? {
        guard node.responds(to: NSSelectorFromString("accessibilityFrame")) else { return nil }
        if let v = node.value(forKey: "accessibilityFrame") as? NSValue { return v.rectValue }
        return nil
    }

    /// Every accessibility element of the hosted tree with its window-coordinate frame.
    func items(limit: Int = 8000) -> [AXItem] {
        var out: [AXItem] = []
        var queue: [NSObject] = [dropdown?.contentView ?? host]
        var seen = Set<ObjectIdentifier>()
        while !queue.isEmpty, out.count < limit {
            let node = queue.removeFirst()
            guard seen.insert(ObjectIdentifier(node)).inserted else { continue }
            queue.append(contentsOf: children(of: node))
            guard let screen = screenFrame(of: node), screen.width > 0, screen.height > 0 else { continue }
            var texts = ["accessibilityLabel", "accessibilityTitle", "accessibilityHelp", "accessibilityIdentifier"]
                .compactMap { string(node, $0) }
                .filter { !$0.isEmpty }
            if node.responds(to: NSSelectorFromString("accessibilityValue")),
               let v = node.value(forKey: "accessibilityValue") {
                if let str = v as? String, !str.isEmpty { texts.append(str) }
            }
            let role = string(node, "accessibilityRole") ?? "?"
            let frame = target.convertFromScreen(screen)
            out.append(AXItem(object: node, role: role, texts: texts, frame: frame))
        }
        return out
    }

    /// First element whose role is `role` (if given) and that exposes `needle`; `index` picks among several.
    func find(_ needle: String, role: String? = nil, exact: Bool = true, index: Int = 0) -> AXItem? {
        let hits = items().filter { $0.matches(needle, exact: exact) && (role == nil || $0.role == role) }
        // Prefer the smallest frame: a button's own element rather than a container that repeats its label.
        let sorted = hits.sorted { ($0.frame.width * $0.frame.height) < ($1.frame.width * $1.frame.height) }
        return index < sorted.count ? sorted[index] : nil
    }

    func sliders() -> [AXItem] {
        items().filter { $0.role == "AXSlider" }.sorted { $0.frame.minY > $1.frame.minY }
    }

    /// Half the thumb width: the native slider keeps the thumb CENTRE this far inside the track ends.
    func thumbInset(of slider: AXItem) -> CGFloat {
        let thumb = items().first { $0.role == "AXValueIndicator" && slider.frame.insetBy(dx: -1, dy: -1).contains($0.frame) }
        return (thumb?.frame.width ?? 0) / 2
    }

    func dump() -> [String] {
        items().map { item in
            let f = item.frame
            return String(format: "%@ [%@] x=%.1f y=%.1f w=%.1f h=%.1f", item.role, item.texts.joined(separator: " | "), f.minX, f.minY, f.width, f.height)
        }
    }

    // MARK: Events

    private func makeEvent(_ type: NSEvent.EventType, at p: CGPoint, clickCount: Int = 1, pressure: Float = 1) -> NSEvent {
        eventNumber += 1
        return NSEvent.mouseEvent(
            with: type,
            location: p,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: target.windowNumber,
            context: nil,
            eventNumber: eventNumber,
            clickCount: clickCount,
            pressure: pressure
        )!
    }

    private func trackingAreas(in view: NSView) -> [NSTrackingArea] {
        var out = view.trackingAreas
        for sub in view.subviews { out += trackingAreas(in: sub) }
        return out
    }

    /// Moves the pointer: a mouseMoved event through the window, plus enter/exit callbacks for the
    /// tracking areas that SwiftUI installs for onHover (the window server normally generates those).
    func hover(at p: CGPoint) {
        lastMouse = p
        target.sendEvent(makeEvent(.mouseMoved, at: p, clickCount: 0, pressure: 0))
        for area in trackingAreas(in: target.contentView ?? host) {
            guard let owner = area.owner as? NSView else { continue }
            let rectInWindow = owner.convert(area.rect, to: nil)
            let inside = rectInWindow.contains(p)
            let id = ObjectIdentifier(area)
            let wasInside = enteredAreas[id] != nil
            if inside && !wasInside {
                enteredAreas[id] = area
                if let e = NSEvent.enterExitEvent(with: .mouseEntered, location: p, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: target.windowNumber, context: nil,
                                                  eventNumber: eventNumber, trackingNumber: 0, userData: nil) {
                    owner.mouseEntered(with: e)
                }
            } else if !inside && wasInside {
                enteredAreas[id] = nil
                if let e = NSEvent.enterExitEvent(with: .mouseExited, location: p, modifierFlags: [],
                                                  timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: target.windowNumber, context: nil,
                                                  eventNumber: eventNumber, trackingNumber: 0, userData: nil) {
                    owner.mouseExited(with: e)
                }
            }
        }
    }

    func moveAway() { hover(at: CGPoint(x: -500, y: -500)) }

    /// A complete gesture with real timing. The press goes through the window; the drag and release
    /// events are posted to the application queue from a background thread, `intervalMs` apart, the way
    /// a mouse delivers them. A control that runs a modal tracking loop (NSSlider) consumes them inside
    /// that loop while the main run loop keeps turning (so SwiftUI applies state between events);
    /// a gesture-based control receives them through the normal run loop.
    /// `path` holds the points after the press; the last one is where the button is released.
    func gesture(from start: CGPoint, through path: [CGPoint], hoverFirst: Bool, clickCount: Int = 1,
                 intervalMs: Int = 14) async {
        if hoverFirst { hover(at: start); await pump(80) }
        let windowNumber = target.windowNumber
        let first = eventNumber + 1
        eventNumber += path.count + 2
        let app: NSApplication = NSApp
        let points = path
        let last = path.last ?? start
        let posting = DispatchGroup()
        DispatchQueue.global(qos: .userInteractive).async(group: posting) {
            var n = first
            for p in points.dropLast() {
                Thread.sleep(forTimeInterval: Double(intervalMs) / 1000)
                n += 1
                if let e = NSEvent.mouseEvent(with: .leftMouseDragged, location: p, modifierFlags: [],
                                              timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                              context: nil, eventNumber: n, clickCount: 1, pressure: 1) {
                    app.postEvent(e, atStart: false)
                }
            }
            Thread.sleep(forTimeInterval: Double(intervalMs) / 1000)
            n += 1
            if let e = NSEvent.mouseEvent(with: .leftMouseUp, location: last, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                          context: nil, eventNumber: n, clickCount: clickCount, pressure: 0) {
                app.postEvent(e, atStart: false)
            }
        }
        target.sendEvent(makeEvent(.leftMouseDown, at: start, clickCount: clickCount))
        // On a busy Mac the release can be posted late. Counting before it arrives credits this click to the next one,
        // so wait for the release itself and only then give SwiftUI time to act on it.
        await withCheckedContinuation { done in posting.notify(queue: .main) { done.resume() } }
        for _ in 0..<100 where NSApp.nextEvent(matching: .leftMouseUp, until: nil, inMode: .default, dequeue: false) != nil {
            try? await Task.sleep(for: .milliseconds(10))
        }
        await pump(intervalMs * 2 + 150)
    }

    /// A plain click: press and release at `p`.
    func click(at p: CGPoint, hoverFirst: Bool = true) async {
        await gesture(from: p, through: [p], hoverFirst: hoverFirst)
        lastMouse = p
    }

    /// Linear interpolation helper for drag paths.
    static func steps(from a: CGPoint, to b: CGPoint, count: Int = 8) -> [CGPoint] {
        (1...count).map { i in
            let t = CGFloat(i) / CGFloat(count)
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }
}

// MARK: - Shared scene bits

/// Evidence file: lines are appended to $FT_INTERACTION_OUT/<name>.txt when the variable is set
/// (pass TEST_RUNNER_FT_INTERACTION_OUT to xcodebuild) and always printed to the test log.
enum InteractionEvidence {
    static func write(_ name: String, _ lines: [String]) {
        let text = lines.joined(separator: "\n")
        print("[INTERACTION-EVIDENCE \(name)]\n\(text)\n[/INTERACTION-EVIDENCE]")
        guard let dir = ProcessInfo.processInfo.environment["FT_INTERACTION_OUT"], !dir.isEmpty else { return }
        let url = URL(fileURLWithPath: dir, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try? text.write(to: url.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
    }
}

enum InteractionFixtures {
    static func icon() -> NSImage {
        NSImage(size: NSSize(width: 32, height: 32), flipped: false) { r in
            NSColor.systemBlue.setFill()
            NSBezierPath(roundedRect: r, xRadius: 7, yRadius: 7).fill()
            return true
        }
    }

    static func symbol(_ name: String) -> NSImage? { NSImage(systemSymbolName: name, accessibilityDescription: nil) }

    static func app(_ pid: pid_t = 4001, name: String = "Spotify") -> AudioApp {
        AudioApp(id: pid, processObjectIDs: [AudioObjectID(pid)], name: name, icon: icon(), bundleID: "com.test.\(name)")
    }

    static func devices() -> [AudioDevice] {
        [
            AudioDevice(id: 101, uid: "dev-speakers", name: "MacBook Pro Speakers", icon: symbol("laptopcomputer"), supportsAutoEQ: false),
            AudioDevice(id: 102, uid: "dev-homepod", name: "Living Room HomePod", icon: symbol("homepod"), supportsAutoEQ: false),
            AudioDevice(id: 103, uid: "dev-usb", name: "USB DAC", icon: symbol("cable.connector"), supportsAutoEQ: false)
        ]
    }
}

/// Parent of every suite that hosts real windows and posts events to them. Swift Testing runs separate suites at the
/// same time, and two suites fighting over which window is key made presses vanish; `.serialized` here covers the children.
@Suite("Interaction suites", .serialized)
struct WindowInteractionSuites {}
