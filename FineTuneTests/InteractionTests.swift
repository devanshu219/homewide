// FineTuneTests/InteractionTests.swift
//
// Real mouse-input regression tests for the popup controls. See InteractionSupport.swift for the
// harness. Every test hosts the real view in a test-owned NSWindow and drives it with synthetic
// NSEvents; nothing touches the system, the screen or audio hardware.
//
// The tests only use public initialisers that exist both in the current sources and in the
// pre-restyle copy, so the identical file runs in the A/B comparison.

import AppKit
import SwiftUI
import Testing
@testable import FineTune

// MARK: - Scenes

private let rowWidth: CGFloat = 400

/// App row in the popup, backed by a state that mirrors the engine (the volume the row shows is
/// whatever the last onVolumeChange wrote, like AudioEngine.setVolume followed by getVolume).
private struct AppRowScene: View {
    let rec: InteractionRecorder
    var expanded: Bool = false
    @State private var volume: Float = 0.25   // slider position 0.5

    var body: some View {
        AppRow(
            app: InteractionFixtures.app(),
            volume: volume,
            audioLevel: 0.3,
            devices: InteractionFixtures.devices(),
            selectedDeviceUID: "dev-speakers",
            selectedDeviceUIDs: [],
            isFollowingDefault: false,
            defaultDeviceUID: "dev-speakers",
            deviceSelectionMode: .single,
            isMuted: false,
            boost: .x1,
            onBoostChange: { _ in rec.hit("boost") },
            onVolumeChange: { v in
                rec.value("slider", VolumeMapping.gainToSlider(v))
                volume = v
            },
            onMuteChange: { _ in rec.hit("mute") },
            onDeviceSelected: { _ in rec.hit("device") },
            onDevicesSelected: { _ in rec.hit("devices") },
            onDeviceModeChange: { _ in rec.hit("mode") },
            onSelectFollowDefault: { rec.hit("follow") },
            onAppActivate: { rec.hit("icon") },
            isEQExpanded: expanded,
            onEQToggle: { rec.hit("eq") }
        )
        .padding(8)
        .frame(width: rowWidth)
    }
}

private struct DeviceRowScene: View {
    let rec: InteractionRecorder
    @State private var volume: Float = 0.5

    var body: some View {
        DeviceRow(
            device: InteractionFixtures.devices()[1],
            isDefault: false,
            volume: volume,
            isMuted: false,
            volumeBackend: .hardware,
            onSetDefault: { rec.hit("setDefault") },
            onVolumeChange: { v in
                rec.value("slider", Double(v))
                volume = v
            },
            onMuteToggle: { rec.hit("mute") }
        )
        .padding(8)
        .frame(width: rowWidth)
    }
}

private struct InputRowScene: View {
    let rec: InteractionRecorder
    @State private var volume: Float = 0.5

    var body: some View {
        InputDeviceRow(
            device: InteractionFixtures.devices()[0],
            isDefault: false,
            volume: volume,
            isMuted: false,
            onSetDefault: { rec.hit("setDefault") },
            onVolumeChange: { v in
                rec.value("slider", Double(v))
                volume = v
            },
            onMuteToggle: { rec.hit("mute") }
        )
        .padding(8)
        .frame(width: rowWidth)
    }
}

private struct SyncScene: View {
    let rec: InteractionRecorder
    var body: some View {
        SyncOffsetControl(
            offsetMs: 40, appliedDelayMs: 120, isClamped: false,
            onChange: { ms in rec.hit(ms > 40 ? "plus" : "minus") },
            onReset: { rec.hit("reset") }
        )
        .padding(8)
        .frame(width: rowWidth)
    }
}

private struct EQScene: View {
    let rec: InteractionRecorder
    @State private var settings = EQSettings(bandGains: Array(repeating: 0, count: 10), isEnabled: true)
    var body: some View {
        EQPanelView(
            settings: $settings,
            userPresets: [],
            onPresetSelected: { _ in rec.hit("preset") },
            onUserPresetSelected: { _ in rec.hit("userPreset") },
            onSettingsChanged: { s in
                rec.hit("eqChanged")
                if let idx = s.bandGains.indices.first(where: { abs(s.bandGains[$0]) > 0.0001 }) {
                    rec.value("band\(idx)", Double(s.bandGains[idx]))
                }
            },
            onSavePreset: { _, _ in rec.hit("save") },
            onDeleteUserPreset: { _ in rec.hit("delete") },
            onRenameUserPreset: { _, _ in rec.hit("rename") }
        )
        .padding(8)
        .frame(width: rowWidth)
    }
}

private struct EditRowsScene: View {
    let rec: InteractionRecorder
    var body: some View {
        VStack(spacing: 4) {
            DeviceEditRow(
                device: InteractionFixtures.devices()[0], priorityIndex: 0, isDefault: false, isInputDevice: false,
                deviceCount: 3, isExpanded: false, isHidden: false,
                onReorder: { _ in rec.hit("reorder") }, onToggleExpand: { rec.hit("inspector") }, onToggleHidden: { rec.hit("hide") }
            ) { EmptyView() }
            AppEditRow(icon: InteractionFixtures.icon(), name: "Spotify", isIgnored: false, isPinned: false,
                       onToggleVisibility: { rec.hit("ignore") }, onTogglePin: { rec.hit("pin") })
        }
        .padding(8)
        .frame(width: rowWidth)
    }
}

// MARK: - Helpers

@MainActor
private func fitSize<V: View>(_ view: V, width: CGFloat) -> CGSize {
    let host = NSHostingView(rootView: view)
    host.setFrameSize(NSSize(width: width, height: 900))
    host.layoutSubtreeIfNeeded()
    let fit = host.fittingSize
    return CGSize(width: width, height: max(40, ceil(fit.height)))
}

private struct DragReport {
    var target: Double
    var trace: [Double]
    var final: Double? { trace.last }
    var maxStep: Double {
        zip(trace, trace.dropFirst()).map { abs($1 - $0) }.max() ?? 0
    }
}

/// Press at the centre of the slider, drag to `target` (fraction of the track), release.
@MainActor
private func dragSlider(_ rig: InteractionRig, _ slider: AXItem, to target: Double, hoverFirst: Bool,
                        steps: Int = 10) async -> DragReport {
    let y = slider.frame.midY
    let inset = rig.thumbInset(of: slider)
    let start = CGPoint(x: slider.frame.midX, y: y)
    let end = CGPoint(x: slider.frame.minX + inset + (slider.frame.width - 2 * inset) * target, y: y)
    rig.recorder.reset()
    await rig.gesture(from: start, through: InteractionRig.steps(from: start, to: end, count: steps), hoverFirst: hoverFirst)
    rig.moveAway()
    await rig.pump(60)
    return DragReport(target: target, trace: rig.recorder.trace("slider"))
}

@MainActor
private func checkSliderDrags(name: String, rig: InteractionRig, slider: AXItem, hoverFirst: Bool,
                              evidence: inout [String]) async {
    evidence.append("\(name) hover=\(hoverFirst) sliderFrame=\(slider.frame)")
    for target in [0.25, 0.5, 0.75] {
        let r = await dragSlider(rig, slider, to: target, hoverFirst: hoverFirst)
        let t = r.trace.map { String(format: "%.3f", $0) }.joined(separator: " ")
        evidence.append("  target \(target): final=\(r.final.map { String(format: "%.3f", $0) } ?? "none") maxStep=\(String(format: "%.3f", r.maxStep)) trace=[\(t)]")
        #expect(!r.trace.isEmpty, "\(name) hover=\(hoverFirst): slider did not respond at all to a drag to \(target)")
        guard let final = r.final else { continue }
        #expect(abs(final - target) <= 0.03,
                "\(name) hover=\(hoverFirst): drag to \(target) ended at \(final)")
        // Never an extreme unless the target is one.
        for v in r.trace {
            #expect(v > 0.05 && v < 0.95, "\(name) hover=\(hoverFirst): value jumped to extreme \(v) while dragging to \(target)")
        }
        // Monotonic away from the press point (centre).
        let eps = 0.012
        if target > 0.5 {
            for (a, b) in zip(r.trace, r.trace.dropFirst()) {
                #expect(b >= a - eps, "\(name) hover=\(hoverFirst): non-monotonic \(a) -> \(b) dragging to \(target)")
            }
        } else if target < 0.5 {
            for (a, b) in zip(r.trace, r.trace.dropFirst()) {
                #expect(b <= a + eps, "\(name) hover=\(hoverFirst): non-monotonic \(a) -> \(b) dragging to \(target)")
            }
        }
        // No single step may be a large leap (steps are 1/10 of the leg).
        #expect(r.maxStep <= 0.2, "\(name) hover=\(hoverFirst): a single step jumped by \(r.maxStep)")
    }
}

// MARK: - Tests

extension WindowInteractionSuites {
    @MainActor
    @Suite("Interaction: real mouse input", .serialized)
    struct InteractionTests {

        // MARK: Probe

        @Test("probe: accessibility geometry of an app row")
        func probeAppRow() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(AppRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { AppRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            let lines = rig.dump()
            InteractionEvidence.write("probe-app-row", ["size \(size)"] + lines)
            #expect(!rig.sliders().isEmpty, "no AXSlider found in the app row; harness cannot locate the slider")
        }

        @Test("probe: which synthetic delivery reaches SwiftUI tap and drag gestures")
        func probeGestureDelivery() async throws {
            struct Variants: View {
                let rec: InteractionRecorder
                var body: some View {
                    VStack(spacing: 4) {
                        Text("tap").frame(width: 120, height: 30).contentShape(Rectangle())
                            .onTapGesture { rec.hit("tap") }
                        Text("drag").frame(width: 120, height: 30).contentShape(Rectangle())
                            .gesture(DragGesture(minimumDistance: 0).onChanged { _ in rec.hit("drag") })
                        Button { rec.hit("button") } label: { Text("btn").frame(width: 120, height: 30).contentShape(Rectangle()) }
                            .buttonStyle(.plain)
                    }.padding(10)
                }
            }
            var lines: [String] = []
            for makeKey in [true, false] {
                let rec = InteractionRecorder()
                let rig = InteractionRig(size: CGSize(width: 140, height: 140), recorder: rec, makeKey: makeKey) { Variants(rec: rec) }
                defer { rig.close() }
                await rig.pump(400)
                lines.append("makeKey=\(makeKey) isKey=\(rig.window.isKeyWindow) appActive=\(NSApp.isActive) frames: \(rig.dump().prefix(6))")
                let rows: [(String, CGPoint)] = [("tap", rig.find("tap")!.center), ("drag", rig.find("drag")!.center), ("button", rig.find("btn")!.center)]
                for (key, p) in rows {
                    // A: timed gesture
                    rec.reset()
                    await rig.click(at: p, hoverFirst: false)
                    lines.append("  A timed   \(key): \(rec.count(key))")
                    // B: synchronous down, pump, synchronous up through the window
                    rec.reset()
                    let down = NSEvent.mouseEvent(with: .leftMouseDown, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
                    rig.window.sendEvent(down)
                    await rig.pump(60)
                    let up = NSEvent.mouseEvent(with: .leftMouseUp, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: rig.window.windowNumber, context: nil, eventNumber: 2, clickCount: 1, pressure: 0)!
                    rig.window.sendEvent(up)
                    await rig.pump(100)
                    lines.append("  B sync    \(key): \(rec.count(key))")
                    // C: through NSApp.sendEvent with a mouseMoved first
                    rec.reset()
                    rig.hover(at: p)
                    await rig.pump(60)
                    NSApp.sendEvent(down)
                    await rig.pump(60)
                    NSApp.sendEvent(up)
                    await rig.pump(100)
                    lines.append("  C nsapp   \(key): \(rec.count(key))")
                }
            }
            InteractionEvidence.write("probe-gesture-delivery", lines)
        }

        // MARK: Sliders

        @Test("app row volume slider: press at centre then drag to 25/50/75 percent")
        func appRowSlider() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(AppRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { AppRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence: [String] = []
            guard let slider = rig.sliders().first else { Issue.record("no slider located"); return }
            for hover in [false, true] {
                await checkSliderDrags(name: "AppRow", rig: rig, slider: slider, hoverFirst: hover, evidence: &evidence)
            }
            InteractionEvidence.write("slider-app-row", evidence)
        }

        @Test("output device row volume slider: press at centre then drag to 25/50/75 percent")
        func deviceRowSlider() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(DeviceRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { DeviceRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence: [String] = []
            guard let slider = rig.sliders().first else { Issue.record("no slider located"); return }
            for hover in [false, true] {
                await checkSliderDrags(name: "DeviceRow", rig: rig, slider: slider, hoverFirst: hover, evidence: &evidence)
                #expect(rec.count("setDefault") == 0, "dragging the slider also fired the row-tap set-default action")
            }
            InteractionEvidence.write("slider-device-row", evidence)
        }

        @Test("input device row volume slider: press at centre then drag to 25/50/75 percent")
        func inputRowSlider() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(InputRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { InputRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence: [String] = []
            guard let slider = rig.sliders().first else { Issue.record("no slider located"); return }
            for hover in [false, true] {
                await checkSliderDrags(name: "InputRow", rig: rig, slider: slider, hoverFirst: hover, evidence: &evidence)
            }
            InteractionEvidence.write("slider-input-row", evidence)
        }

        @Test("slider hit area: clicks at several heights and near both ends reach the slider")
        func sliderHitArea() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(DeviceRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { DeviceRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            guard let slider = rig.sliders().first else { Issue.record("no slider located"); return }
            var evidence = ["sliderFrame=\(slider.frame)"]
            for dy in [-8.0, -4.0, 0.0, 4.0, 8.0] {
                for fx in [0.1, 0.5, 0.9] {
                    rec.reset()
                    let p = CGPoint(x: slider.frame.minX + slider.frame.width * fx, y: slider.frame.midY + dy)
                    await rig.click(at: p, hoverFirst: false)
                    rig.moveAway()
                    let responded = !rec.trace("slider").isEmpty
                    evidence.append("dy=\(dy) fx=\(fx): slider=\(responded) setDefault=\(rec.count("setDefault")) mute=\(rec.count("mute")) values=\(rec.trace("slider"))")
                    if abs(dy) <= 4 {
                        #expect(responded, "click at dy=\(dy) fx=\(fx) did not reach the slider")
                        #expect(rec.count("setDefault") == 0, "click on the slider fired row set-default")
                    }
                }
            }
            InteractionEvidence.write("slider-hit-area", evidence)
        }

        // MARK: Feedback race

        /// The device volume monitor pushes the polled volume back into the row while the user drags.
        /// The model here echoes a STALE value (the previous write) 60 ms later, the worst case of
        /// a CoreAudio listener that fires after the next drag event was already applied.
        @Test("device row slider: stale echo from the device monitor during a drag does not make the value jump")
        func deviceRowStaleEcho() async throws {
            struct EchoScene: View {
                let rec: InteractionRecorder
                @State private var volume: Float = 0.5
                @State private var previous: Float = 0.5
                var body: some View {
                    DeviceRow(
                        device: InteractionFixtures.devices()[1], isDefault: false,
                        volume: volume, isMuted: false, volumeBackend: .hardware,
                        onSetDefault: {},
                        onVolumeChange: { v in
                            rec.value("slider", Double(v))
                            let stale = previous
                            previous = v
                            // Echo the value the monitor read BEFORE this write, as a late listener would.
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(60))
                                volume = stale
                            }
                        },
                        onMuteToggle: {}
                    )
                    .padding(8).frame(width: rowWidth)
                }
            }
            let rec = InteractionRecorder()
            let size = fitSize(EchoScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { EchoScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            guard let slider = rig.sliders().first else { Issue.record("no slider located"); return }
            var evidence: [String] = []
            let r = await dragSlider(rig, slider, to: 0.75, hoverFirst: true, steps: 12)
            evidence.append("trace=\(r.trace.map { String(format: "%.3f", $0) })")
            InteractionEvidence.write("slider-stale-echo", evidence)
            #expect(!r.trace.isEmpty, "slider did not respond")
            for v in r.trace { #expect(v > 0.05 && v < 0.98, "value jumped to an extreme (\(v)) with a stale echo") }
            #expect(r.maxStep <= 0.2, "a single step jumped by \(r.maxStep) with a stale echo")
        }

        // MARK: EQ

        @Test("EQ band slider: press then drag moves the band monotonically to the dragged position")
        func eqBandSlider() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(EQScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { EQScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(500)
            let labels = ["32", "64", "125", "250", "500", "1k", "2k", "4k", "8k", "16k"]
            var evidence = ["size=\(size)"]
            // Locate band 4 (500 Hz) label.
            guard let label = rig.find("500", role: "AXStaticText") ?? rig.find("500", exact: true) else {
                Issue.record("EQ label not located. Items: \(rig.dump().prefix(40))")
                return
            }
            evidence.append("label frame=\(label.frame) labels=\(labels.count)")
            let x = label.frame.midX
            // Scan upward from the label to find where clicks change the band.
            var hitYs: [CGFloat] = []
            var y = label.frame.maxY + 2
            let limit = label.frame.maxY + 260
            while y < limit {
                rec.reset()
                await rig.click(at: CGPoint(x: x, y: y), hoverFirst: false)
                if rec.count("eqChanged") > 0 || !rec.traces.isEmpty { hitYs.append(y) }
                y += 4
            }
            guard let bottom = hitYs.min(), let top = hitYs.max() else {
                Issue.record("clicking above the EQ label never changed a band"); return
            }
            let extent = top - bottom
            evidence.append("slider hit extent y=\(bottom)...\(top) (\(extent) pt)")
            #expect(extent > 40, "EQ slider hit region is only \(extent) pt tall")
            let centerY = (bottom + top) / 2
            for frac in [0.25, 0.5, 0.75] {
                let targetY = bottom + extent * frac
                // Reference: a plain press at the target height gives the gain the slider maps that height to.
                rec.reset()
                await rig.click(at: CGPoint(x: x, y: targetY), hoverFirst: false)
                rig.moveAway()
                let reference = rec.traces.values.first?.last
                // Now press at the centre and DRAG to the same height.
                rec.reset()
                let start = CGPoint(x: x, y: centerY)
                let end = CGPoint(x: x, y: targetY)
                await rig.gesture(from: start, through: InteractionRig.steps(from: start, to: end, count: 10), hoverFirst: true)
                rig.moveAway()
                let tr = rec.traces.values.first ?? []
                evidence.append("frac \(frac): reference press=\(reference.map { String(format: "%.2f", $0) } ?? "nil") drag trace=\(tr.map { String(format: "%.2f", $0) })")
                #expect(!tr.isEmpty, "EQ drag to \(frac) produced no band change")
                if let final = tr.last, let reference {
                    #expect(abs(final - reference) <= 1.0, "EQ drag to \(frac): ended at \(final) dB but a press at that height gives \(reference) dB")
                }
                // Sanity: the mapping runs the right way (higher on screen = more gain).
                let eps = 0.3
                if frac > 0.5 { for (a, b) in zip(tr, tr.dropFirst()) { #expect(b >= a - eps, "EQ non-monotonic \(a) -> \(b)") } }
                if frac < 0.5 { for (a, b) in zip(tr, tr.dropFirst()) { #expect(b <= a + eps, "EQ non-monotonic \(a) -> \(b)") } }
            }
            InteractionEvidence.write("eq-band", evidence)
        }

        // MARK: Buttons

        /// Clicks the centre and the midpoint of each edge (2 pt inside the frame), with and without a
        /// preceding hover. Each click must fire exactly this button's action once and nothing else.
        private func checkButton(rig: InteractionRig, key: String, item: AXItem, name: String,
                                 evidence: inout [String], extraAllowed: Set<String> = []) async {
            let f = item.frame
            let inset: CGFloat = 2
            let points: [(String, CGPoint)] = [
                ("centre", CGPoint(x: f.midX, y: f.midY)),
                ("left", CGPoint(x: f.minX + inset, y: f.midY)),
                ("right", CGPoint(x: f.maxX - inset, y: f.midY)),
                ("bottom", CGPoint(x: f.midX, y: f.minY + inset)),
                ("top", CGPoint(x: f.midX, y: f.maxY - inset))
            ]
            evidence.append("\(name): frame=\(f)")
            for hover in [false, true] {
                for (label, p) in points {
                    rig.recorder.reset()
                    await rig.click(at: p, hoverFirst: hover)
                    rig.moveAway()
                    let own = rig.recorder.count(key)
                    let others = rig.recorder.counts.filter { $0.key != key && !extraAllowed.contains($0.key) }
                    evidence.append("  \(label) hover=\(hover): \(key)=\(own) others=\(others)")
                    #expect(own == 1, "\(name) \(label) hover=\(hover): action fired \(own) times (log \(rig.recorder.log))")
                    #expect(others.isEmpty, "\(name) \(label) hover=\(hover): other controls fired \(others)")
                }
            }
        }

        @Test("app row buttons: icon, mute, boost chevrons, EQ toggle fire exactly once from centre and edges")
        func appRowButtons() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(AppRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { AppRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence = ["size=\(size)"] + rig.dump()
            let targets: [(String, String, AXItem?)] = [
                ("icon", "Open Spotify", rig.find("Open Spotify")),
                ("mute", "Mute", rig.find("Mute", exact: true)),
                ("boost", "Volume boost", rig.find("Volume boost", exact: false)),
                ("eq", "Equalizer", rig.find("Equalizer", exact: true))
            ]
            for (key, name, item) in targets {
                guard let item else { Issue.record("button \(name) not located. Items: \(rig.dump())"); continue }
                await checkButton(rig: rig, key: key, item: item, name: name, evidence: &evidence)
            }
            InteractionEvidence.write("buttons-app-row", evidence)
        }

        @Test("app row: EQ toggle still works when the row is expanded")
        func appRowExpandedEQButton() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(AppRowScene(rec: rec, expanded: true), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { AppRowScene(rec: rec, expanded: true) }
            defer { rig.close() }
            await rig.pump(500)
            var evidence = ["size=\(size)"]
            guard let item = rig.find("Close Equalizer", exact: true) else { Issue.record("Close Equalizer not located"); return }
            await checkButton(rig: rig, key: "eq", item: item, name: "Close Equalizer", evidence: &evidence)
            InteractionEvidence.write("buttons-app-row-expanded", evidence)
        }

        @Test("device row: mute button and whole-row tap fire exactly once, slider area fires neither")
        func deviceRowButtons() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(DeviceRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { DeviceRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence = ["size=\(size)"] + rig.dump()
            guard let mute = rig.find("Mute", exact: true) else { Issue.record("mute not located"); return }
            await checkButton(rig: rig, key: "mute", item: mute, name: "Mute", evidence: &evidence)
            // Row tap on the name text.
            if let name = rig.find("Living Room HomePod", exact: true) {
                rec.reset()
                await rig.click(at: name.center)
                rig.moveAway()
                evidence.append("row tap on name: setDefault=\(rec.count("setDefault")) others=\(rec.counts)")
                #expect(rec.count("setDefault") == 1, "tapping the device name fired set-default \(rec.count("setDefault")) times")
            } else {
                Issue.record("device name not located")
            }
            InteractionEvidence.write("buttons-device-row", evidence)
        }

        @Test("input device row: mute button fires exactly once from centre and edges")
        func inputRowButtons() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(InputRowScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { InputRowScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence = ["size=\(size)"]
            guard let mute = rig.find("Mute microphone", exact: true) else { Issue.record("mute not located: \(rig.dump())"); return }
            await checkButton(rig: rig, key: "mute", item: mute, name: "Mute microphone", evidence: &evidence)
            InteractionEvidence.write("buttons-input-row", evidence)
        }

        @Test("sync offset: minus and plus buttons fire exactly once from centre and edges")
        func syncOffsetButtons() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(SyncScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { SyncScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(400)
            var evidence = ["size=\(size)"] + rig.dump()
            guard let minus = rig.find("Decrease sync offset", exact: true),
                  let plus = rig.find("Increase sync offset", exact: true) else {
                Issue.record("sync buttons not located: \(rig.dump())"); return
            }
            await checkButton(rig: rig, key: "minus", item: minus, name: "Decrease", evidence: &evidence)
            await checkButton(rig: rig, key: "plus", item: plus, name: "Increase", evidence: &evidence)
            if let reset = rig.find("Reset sync offset", exact: true) {
                await checkButton(rig: rig, key: "reset", item: reset, name: "Reset", evidence: &evidence)
            }
            InteractionEvidence.write("buttons-sync-offset", evidence)
        }

        @Test("edit-mode rows: hide, inspector, pin and ignore buttons fire exactly once from centre and edges")
        func editRowButtons() async throws {
            let rec = InteractionRecorder()
            let size = fitSize(EditRowsScene(rec: rec), width: rowWidth)
            let rig = InteractionRig(size: size, recorder: rec) { EditRowsScene(rec: rec) }
            defer { rig.close() }
            await rig.pump(500)
            var evidence = ["size=\(size)"] + rig.dump()
            let targets: [(String, String, AXItem?)] = [
                ("hide", "Hide from main view", rig.find("Hide from main view", exact: true)),
                ("inspector", "Open device inspector", rig.find("Open device inspector", exact: true)),
                ("pin", "Pin app", rig.find("Pin app", exact: true)),
                ("ignore", "Ignore app", rig.find("Ignore app", exact: true))
            ]
            for (key, name, item) in targets {
                guard let item else { Issue.record("button \(name) not located: \(rig.dump())"); continue }
                await checkButton(rig: rig, key: key, item: item, name: name, evidence: &evidence)
            }
            InteractionEvidence.write("buttons-edit-rows", evidence)
        }
    }
}
