// FineTuneTests/AirPlayMirroringTests.swift
// While an AirPlay speaker is the system output, apps that follow it also play on the MacBook speakers.
import Testing
import Foundation
import AppKit
@testable import FineTune

@Suite("AudioEngine.reconcileAirPlayMirroring")
@MainActor
struct AirPlayMirroringTests {
    private let builtInUID = "BuiltInSpeakerDevice"
    private let airPlayUID = "11111111-1111-4111-8111-111111111111-111-Audio"

    private struct Fixture {
        let engine: AudioEngine
        let settings: SettingsManager
        let volume: MockDeviceVolumeProviding
        let app: AudioApp
    }

    private func makeFixture() -> Fixture {
        let settings = SettingsManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let monitor = MockAudioDeviceMonitor()
        var builtIn = AudioDevice(id: 10, uid: builtInUID, name: "MacBook Pro Speakers", icon: nil, supportsAutoEQ: false)
        builtIn.transportType = .builtIn
        var airPlay = AudioDevice(id: 20, uid: airPlayUID, name: "AirPlay", icon: nil, supportsAutoEQ: false)
        airPlay.transportType = .airPlay
        monitor.addOutputDevice(builtIn)
        monitor.addOutputDevice(airPlay)
        let volume = MockDeviceVolumeProviding(deviceMonitor: monitor)
        volume.defaultDeviceUID = airPlayUID
        let app = AudioApp(id: 777, processObjectIDs: [], name: "TestApp", icon: NSImage(), bundleID: "com.test.mirror")
        let processMonitor = StubProcessMonitor()
        processMonitor.activeApps = [app]
        let permission = AudioRecordingPermission()
        permission.status = .authorized
        let engine = AudioEngine(
            permission: permission,
            settingsManager: settings,
            autoEQProfileManager: AutoEQProfileManager(),
            deviceProvider: monitor,
            processMonitor: processMonitor,
            deviceVolumeMonitor: volume,
            tapFactory: { app, uids, _ in RecordingProcessTapController(app: app, deviceUIDs: uids) },
            startMonitorsAutomatically: false
        )
        return Fixture(engine: engine, settings: settings, volume: volume, app: app)
    }

    @Test("An app following the system output moves to both outputs while AirPlay is the output")
    func mirrorsFollowingApp() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(f.engine.getDeviceSelectionMode(for: app) == .multi)
        #expect(f.engine.getSelectedDeviceUIDs(for: app) == Set([builtInUID, airPlayUID]))
        #expect(f.settings.isMirrored(app.persistenceIdentifier))
    }

    @Test("It goes back to following the system output when AirPlay stops being the output")
    func revertsWhenOutputLeavesAirPlay() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        f.volume.defaultDeviceUID = builtInUID
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(!f.settings.isMirrored(app.persistenceIdentifier))
        #expect(f.settings.isFollowingDefault(for: app.persistenceIdentifier))
    }

    @Test("With the Mac switched off an app plays on the AirPlay speaker alone")
    func settingOff() {
        let f = makeFixture()
        f.engine.setMirrorAirPlayToBuiltIn(false)
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(f.engine.getDeviceUID(for: app) == airPlayUID)
        #expect(f.settings.isMirrored(app.persistenceIdentifier))
    }

    @Test("An app on the AirPlay speaker alone goes back to following the output when AirPlay stops being the output")
    func turningOffReverts() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        f.engine.setMirrorAirPlayToBuiltIn(false)
        f.volume.defaultDeviceUID = builtInUID
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(f.engine.isFollowingDefault(for: app))
        #expect(!f.settings.isMirrored(app.persistenceIdentifier))
    }

    @Test("An app the user routed to a device by hand is left alone")
    func explicitRoutingUntouched() {
        let f = makeFixture()
        f.settings.setDeviceRouting(for: f.app.persistenceIdentifier, deviceUID: builtInUID)
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(!f.settings.isMirrored(app.persistenceIdentifier))
    }

    @Test("A user change to the selection ends Homewide control of that app")
    func userChangeEndsMirroring() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        let app = f.engine.apps.first { $0.id == f.app.id } ?? f.app
        f.engine.setSelectedDeviceUIDs(for: app, to: [builtInUID])
        #expect(!f.settings.isMirrored(app.persistenceIdentifier))
        f.volume.defaultDeviceUID = builtInUID
        f.engine.reconcileAirPlayMirroring()
        #expect(f.engine.getDeviceSelectionMode(for: app) == .multi)
    }

    @Test("Without a MacBook speaker output the app plays on the AirPlay speaker alone")
    func noBuiltIn() {
        let f = makeFixture()
        // Same fixture, but the built-in device reports another transport.
        let monitor = MockAudioDeviceMonitor()
        var airPlay = AudioDevice(id: 20, uid: airPlayUID, name: "AirPlay", icon: nil, supportsAutoEQ: false)
        airPlay.transportType = .airPlay
        monitor.addOutputDevice(airPlay)
        let volume = MockDeviceVolumeProviding(deviceMonitor: monitor)
        volume.defaultDeviceUID = airPlayUID
        let processMonitor = StubProcessMonitor()
        processMonitor.activeApps = [f.app]
        let permission = AudioRecordingPermission(); permission.status = .authorized
        let engine = AudioEngine(permission: permission, settingsManager: f.settings, autoEQProfileManager: AutoEQProfileManager(),
                                 deviceProvider: monitor, processMonitor: processMonitor, deviceVolumeMonitor: volume,
                                 tapFactory: { app, uids, _ in RecordingProcessTapController(app: app, deviceUIDs: uids) },
                                 startMonitorsAutomatically: false)
        engine.reconcileAirPlayMirroring()
        let app = engine.apps.first { $0.id == f.app.id } ?? f.app
        #expect(engine.getDeviceSelectionMode(for: app) == .single)
        #expect(engine.getDeviceUID(for: app) == airPlayUID)
    }

    // MARK: Output layers (Mac / HomePod, global and per app)

    private func current(_ f: Fixture) -> AudioApp { f.engine.apps.first { $0.id == f.app.id } ?? f.app }

    @Test("HomePod off keeps it connected but plays on the MacBook speakers only")
    func homePodOffGlobal() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        f.engine.setPlayOnAirPlay(false)
        let app = current(f)
        #expect(f.volume.defaultDeviceUID == airPlayUID)
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(f.engine.getDeviceUID(for: app) == builtInUID)
        #expect(!f.engine.isFollowingDefault(for: app))
        #expect(f.settings.isMirrored(app.persistenceIdentifier))
    }

    @Test("Mac off plays on the HomePod only, and turning it back on restores both")
    func macOffGlobal() {
        let f = makeFixture()
        f.engine.setMirrorAirPlayToBuiltIn(false)
        let app = current(f)
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(f.engine.getDeviceUID(for: app) == airPlayUID)
        f.engine.setMirrorAirPlayToBuiltIn(true)
        #expect(f.engine.getDeviceSelectionMode(for: app) == .multi)
        #expect(f.engine.getSelectedDeviceUIDs(for: app) == Set([builtInUID, airPlayUID]))
    }

    @Test("At least one output stays on")
    func neverBothOff() {
        let f = makeFixture()
        f.engine.setPlayOnAirPlay(false)
        f.engine.setMirrorAirPlayToBuiltIn(false)
        let s = f.settings.appSettings
        #expect(s.mirrorAirPlayToBuiltIn || s.playOnAirPlay)
        f.settings.setOutputOverride(AppOutputOverride(mac: false, airPlay: false), for: "x")
        #expect(f.settings.outputOverride(for: "x") == nil)
    }

    @Test("A per-app choice overrides the global switches and clearing it follows them again")
    func perAppOverride() {
        let f = makeFixture()
        f.engine.reconcileAirPlayMirroring()
        var app = current(f)
        f.engine.setOutputOverride(for: app, AppOutputOverride(mac: false, airPlay: true))
        app = current(f)
        #expect(f.engine.getDeviceSelectionMode(for: app) == .single)
        #expect(f.engine.getDeviceUID(for: app) == airPlayUID)
        #expect(f.engine.effectiveOutputs(for: app) == AppOutputOverride(mac: false, airPlay: true))
        f.engine.setOutputOverride(for: app, nil)
        #expect(f.engine.getDeviceSelectionMode(for: app) == .multi)
        #expect(f.engine.getSelectedDeviceUIDs(for: app) == Set([builtInUID, airPlayUID]))
    }

    @Test("An override for the Mac alone also applies when no HomePod is connected")
    func overrideWithoutAirPlay() {
        let f = makeFixture()
        f.volume.defaultDeviceUID = builtInUID
        let app = current(f)
        f.engine.setOutputOverride(for: app, AppOutputOverride(mac: true, airPlay: false))
        #expect(f.engine.getDeviceUID(for: app) == builtInUID)
        #expect(!f.engine.isFollowingDefault(for: app))
        f.engine.setOutputOverride(for: app, nil)
        #expect(f.engine.isFollowingDefault(for: app))
        #expect(f.settings.isFollowingDefault(for: app.persistenceIdentifier))
    }

    @Test("Choices survive a settings round trip and an old file loads with both outputs on")
    func settingsRoundTrip() throws {
        var s = AppSettings()
        s.playOnAirPlay = false
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(AppSettings.self, from: data).playOnAirPlay == false)
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(old.playOnAirPlay && old.mirrorAirPlayToBuiltIn)
    }
}
