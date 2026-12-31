// FineTuneTests/URLHandlerSyncTests.swift
// URL scheme parsing for the AirPlay sync actions, against a mock engine.

import Testing
import Foundation
import AppKit
@testable import FineTune

@MainActor
private final class MockURLEngine: URLHandlerEngine {
    var apps: [AudioApp] = []
    let settingsManager: SettingsManager
    var outputDevices: [AudioDevice]

    var offsetCalls: [(uid: String, ms: Int)] = []
    var resetCalls: [String?] = []
    var alignCalls: [Bool] = []
    var volumeCalls = 0
    var globalCalls: [AppOutputOverride] = []
    var airPlaySyncCalls: [Int?] = []
    func syncAirPlay(ms: Int?) { airPlaySyncCalls.append(ms) }
    var overrideCalls: [(app: String, value: AppOutputOverride?)] = []

    init(devices: [AudioDevice]) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("URLSync-\(UUID().uuidString)")
        self.settingsManager = SettingsManager(directory: dir)
        self.outputDevices = devices
    }

    func setVolume(for app: AudioApp, to volume: Float) { volumeCalls += 1 }
    func getVolume(for app: AudioApp) -> Float { 1 }
    func setMute(for app: AudioApp, to muted: Bool) {}
    func getMute(for app: AudioApp) -> Bool { false }
    func setDevice(for app: AudioApp, deviceUID: String?) {}
    func setVolumeForInactive(identifier: String, to volume: Float) { volumeCalls += 1 }
    func setMuteForInactive(identifier: String, to muted: Bool) {}
    func getMuteForInactive(identifier: String) -> Bool { false }

    func setDeviceSyncOffset(deviceUID: String, ms: Int) { offsetCalls.append((deviceUID, ms)) }
    func resetDeviceSyncOffset(deviceUID: String?) { resetCalls.append(deviceUID) }
    func setGlobalOutputs(_ choice: AppOutputOverride) { globalCalls.append(choice) }
    func setOutputOverride(identifier: String, _ override: AppOutputOverride?) { overrideCalls.append((identifier, override)) }
    func setAlignAirPlayOutputs(_ enabled: Bool) {
        alignCalls.append(enabled)
        var s = settingsManager.appSettings
        s.alignAirPlayOutputs = enabled
        settingsManager.updateAppSettings(s)
    }
}

@Suite("URLHandler — AirPlay sync actions")
@MainActor
struct URLHandlerSyncTests {

    private func makeDevices() -> [AudioDevice] {
        var builtIn = AudioDevice(id: 1, uid: "BuiltInSpeakerDevice", name: "MacBook Pro Speakers", icon: nil, supportsAutoEQ: false)
        builtIn.transportType = .builtIn
        var airplay = AudioDevice(id: 2, uid: "AirPlay-UID:abc=1", name: "AirPlay", icon: nil, supportsAutoEQ: false)
        airplay.transportType = .airPlay
        return [builtIn, airplay]
    }

    private func run(_ urlString: String) -> MockURLEngine {
        let engine = MockURLEngine(devices: makeDevices())
        URLHandler(audioEngine: engine).handleURL(URL(string: urlString)!)
        return engine
    }

    @Test("set-sync-offset by UID")
    func byUID() {
        let e = run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=120")
        #expect(e.offsetCalls.count == 1)
        #expect(e.offsetCalls.first?.uid == "BuiltInSpeakerDevice")
        #expect(e.offsetCalls.first?.ms == 120)
    }

    @Test("set-sync-offset by name, case-insensitive")
    func byName() {
        let e = run("homewide://set-sync-offset?device=macbook%20pro%20speakers&ms=-30")
        #expect(e.offsetCalls.map(\.uid) == ["BuiltInSpeakerDevice"])
        #expect(e.offsetCalls.map(\.ms) == [-30])
    }

    @Test("set-sync-offset by friendly title")
    func byFriendlyTitle() {
        let e = run("homewide://set-sync-offset?device=AirPlay%20speaker&ms=50")
        // "AirPlay" the HAL name does not equal "AirPlay speaker"; the friendly title does.
        #expect(e.offsetCalls.map(\.uid) == ["AirPlay-UID:abc=1"])
    }

    @Test("UID containing = and : is matched exactly")
    func uidWithSpecials() {
        let e = run("homewide://set-sync-offset?device=AirPlay-UID:abc%3D1&ms=7")
        #expect(e.offsetCalls.map(\.uid) == ["AirPlay-UID:abc=1"])
    }

    @Test("repeated pairs are applied in order")
    func repeatedPairs() {
        let e = run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=10&device=AirPlay%20speaker&ms=20")
        #expect(e.offsetCalls.map(\.uid) == ["BuiltInSpeakerDevice", "AirPlay-UID:abc=1"])
        #expect(e.offsetCalls.map(\.ms) == [10, 20])
    }

    @Test("ms is clamped to -2000...3000 and 0 is passed through")
    func clamping() {
        let e = run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=99999&device=AirPlay%20speaker&ms=-9999")
        #expect(e.offsetCalls.map(\.ms) == [3000, -2000])
        let z = run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=0")
        #expect(z.offsetCalls.map(\.ms) == [0])
    }

    @Test("missing or invalid ms is ignored")
    func missingMs() {
        #expect(run("homewide://set-sync-offset?device=BuiltInSpeakerDevice").offsetCalls.isEmpty)
        #expect(run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=abc").offsetCalls.isEmpty)
        #expect(run("homewide://set-sync-offset?ms=100").offsetCalls.isEmpty)
        // A bad pair does not poison the next good pair.
        let e = run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=x&device=AirPlay%20speaker&ms=40")
        #expect(e.offsetCalls.map(\.uid) == ["AirPlay-UID:abc=1"])
    }

    @Test("unknown device is ignored")
    func unknownDevice() {
        #expect(run("homewide://set-sync-offset?device=Nope&ms=100").offsetCalls.isEmpty)
    }

    @Test("reset-sync-offset with and without device")
    func reset() {
        let all = run("homewide://reset-sync-offset")
        #expect(all.resetCalls.count == 1)
        #expect(all.resetCalls.first == .some(nil))

        let one = run("homewide://reset-sync-offset?device=AirPlay%20speaker")
        #expect(one.resetCalls == ["AirPlay-UID:abc=1"])

        let unknown = run("homewide://reset-sync-offset?device=Nope")
        #expect(unknown.resetCalls.isEmpty)
    }

    @Test("set-airplay-align accepts true/false/1/0/yes/no")
    func alignBool() {
        for (value, expected) in [("true", true), ("false", false), ("1", true), ("0", false), ("yes", true), ("no", false)] {
            let e = run("homewide://set-airplay-align?enabled=\(value)")
            #expect(e.alignCalls == [expected], "value \(value)")
        }
    }

    @Test("set-airplay-align toggle flips the current value")
    func alignToggle() {
        let e = run("homewide://set-airplay-align?enabled=toggle")
        #expect(e.alignCalls == [false])   // default is true
        let handler = URLHandler(audioEngine: e)
        handler.handleURL(URL(string: "homewide://set-airplay-align?enabled=toggle")!)
        #expect(e.alignCalls == [false, true])
    }

    @Test("set-airplay-align ignores invalid or missing values")
    func alignInvalid() {
        #expect(run("homewide://set-airplay-align?enabled=maybe").alignCalls.isEmpty)
        #expect(run("homewide://set-airplay-align").alignCalls.isEmpty)
    }

    @Test("only Homewide's own scheme is accepted, not the original app's")
    func ownScheme() {
        #expect(run("finetune://set-sync-offset?device=BuiltInSpeakerDevice&ms=5").offsetCalls.isEmpty)
        #expect(run("homewide://set-sync-offset?device=BuiltInSpeakerDevice&ms=5").offsetCalls.count == 1)
        #expect(run("other://set-sync-offset?device=BuiltInSpeakerDevice&ms=5").offsetCalls.isEmpty)
    }

    @Test("unknown actions are still ignored and original actions still work")
    func unknownAndOriginal() {
        let e = run("homewide://do-something-else?device=BuiltInSpeakerDevice&ms=5")
        #expect(e.offsetCalls.isEmpty && e.resetCalls.isEmpty && e.alignCalls.isEmpty)
        let v = run("homewide://set-volumes?app=com.a&volume=50")
        #expect(v.volumeCalls == 1)
    }

    @Test("sync-airplay listens, takes a number, and ignores nonsense")
    func syncAirPlay() {
        #expect(run("homewide://sync-airplay").airPlaySyncCalls == [nil])
        #expect(run("homewide://sync-airplay?ms=-40").airPlaySyncCalls == [-40])
        #expect(run("homewide://sync-airplay?ms=abc").airPlaySyncCalls.isEmpty)
    }

    @Test("set-outputs switches the global outputs")
    func setOutputsGlobal() {
        let e = run("homewide://set-outputs?mac=0&airplay=1")
        #expect(e.globalCalls == [AppOutputOverride(mac: false, airPlay: true)])
    }

    @Test("set-outputs refuses to turn everything off")
    func setOutputsNeitherRejected() {
        let e = run("homewide://set-outputs?mac=0&airplay=0")
        #expect(e.globalCalls.isEmpty)
    }

    @Test("set-outputs for an unknown app changes nothing")
    func setOutputsUnknownApp() {
        let e = run("homewide://set-outputs?app=com.nope&mac=1&airplay=0")
        #expect(e.overrideCalls.isEmpty && e.globalCalls.isEmpty)
    }

    private func runWithApp(_ urlString: String) -> MockURLEngine {
        var devices = makeDevices()
        var bluetooth = AudioDevice(id: 3, uid: "74-8F:output", name: "Beats Flex", icon: nil, supportsAutoEQ: true)
        bluetooth.transportType = .bluetooth
        devices.append(bluetooth)
        let engine = MockURLEngine(devices: devices)
        engine.apps = [AudioApp(id: 5, processObjectIDs: [], name: "Safari", icon: NSImage(), bundleID: "com.apple.Safari")]
        URLHandler(audioEngine: engine).handleURL(URL(string: urlString)!)
        return engine
    }

    @Test("set-outputs adds a Bluetooth device to one app by name")
    func setOutputsDevice() {
        let e = runWithApp("homewide://set-outputs?app=com.apple.Safari&mac=1&airplay=1&device=beats%20flex")
        #expect(e.overrideCalls.map(\.value) == [AppOutputOverride(mac: true, airPlay: true, devices: ["74-8F:output"])])
    }

    @Test("set-outputs works for an installed app that is not running, and can reset it")
    func setOutputsClosedApp() {
        #expect(runWithApp("homewide://set-outputs?app=com.apple.finder&mac=1&airplay=0").overrideCalls.map(\.value)
            == [AppOutputOverride(mac: true, airPlay: false)])
        #expect(runWithApp("homewide://set-outputs?app=com.apple.finder&reset=1").overrideCalls.map(\.value) == [nil])
    }

    @Test("set-outputs allows a single extra device alone, and rejects unknown devices")
    func setOutputsDeviceEdges() {
        let only = runWithApp("homewide://set-outputs?app=com.apple.Safari&mac=0&airplay=0&device=74-8F:output")
        #expect(only.overrideCalls.map(\.value) == [AppOutputOverride(mac: false, airPlay: false, devices: ["74-8F:output"])])
        #expect(runWithApp("homewide://set-outputs?app=com.apple.Safari&mac=1&device=Nope").overrideCalls.isEmpty)
        #expect(runWithApp("homewide://set-outputs?mac=1&airplay=0&device=Beats%20Flex").globalCalls.map(\.isMulti) == [true])
    }
}
