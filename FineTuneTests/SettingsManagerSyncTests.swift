// FineTuneTests/SettingsManagerSyncTests.swift
// Persistence of the AirPlay sync settings (alignAirPlayOutputs, deviceSyncOffsetMs).
// Uses temp directories only.

import Testing
import Foundation
@testable import FineTune

@Suite("SettingsManager — AirPlay sync persistence")
@MainActor
struct SettingsManagerSyncTests {

    private func makeTempDir() -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("FineTuneSyncTests-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func decode(_ json: String) throws -> SettingsManager.Settings {
        try JSONDecoder().decode(SettingsManager.Settings.self, from: Data(json.utf8))
    }

    @Test("Defaults: flag on, no offsets, version 13")
    func defaults() {
        let settings = SettingsManager.Settings()
        #expect(settings.appSettings.alignAirPlayOutputs == true)
        #expect(settings.deviceSyncOffsetMs.isEmpty)
        #expect(settings.version == 13)
        #expect(AppSettings().alignAirPlayOutputs == true)
    }

    @Test("Round trip of both keys")
    func roundTrip() throws {
        var original = SettingsManager.Settings()
        original.appSettings.alignAirPlayOutputs = false
        original.deviceSyncOffsetMs = ["uid-a": 120, "uid-b": -40]
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SettingsManager.Settings.self, from: data)
        #expect(decoded.appSettings.alignAirPlayOutputs == false)
        #expect(decoded.deviceSyncOffsetMs == ["uid-a": 120, "uid-b": -40])
        #expect(decoded.version == 13)
    }

    @Test("Encoded keys use the documented names")
    func codableKeys() throws {
        var s = SettingsManager.Settings()
        s.deviceSyncOffsetMs = ["u": 5]
        let data = try JSONEncoder().encode(s)
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["deviceSyncOffsetMs"] != nil)
        let app = try #require(obj["appSettings"] as? [String: Any])
        #expect(app["alignAirPlayOutputs"] as? Bool == true)
    }

    @Test("A v12 file without the new keys decodes to defaults")
    func v12Decodes() throws {
        let decoded = try decode(#"{"version": 12, "appVolumes": {"com.a": 0.5}, "appSettings": {"launchAtLogin": false}}"#)
        #expect(decoded.version == 12)
        #expect(decoded.appSettings.alignAirPlayOutputs == true)
        #expect(decoded.deviceSyncOffsetMs.isEmpty)
        #expect(decoded.appVolumes["com.a"] == 0.5)
    }

    @Test("Out-of-range offsets are clamped and zeros dropped on decode")
    func decodeClamps() throws {
        let decoded = try decode(#"{"deviceSyncOffsetMs": {"hi": 99999, "lo": -9999, "ok": 250, "zero": 0}}"#)
        #expect(decoded.deviceSyncOffsetMs == ["hi": 3000, "lo": -2000, "ok": 250])
    }

    @Test("set clamps, zero removes the key")
    func setAndClear() {
        let manager = SettingsManager(directory: makeTempDir())
        #expect(manager.getDeviceSyncOffsetMs(for: "u") == 0)
        manager.setDeviceSyncOffsetMs(for: "u", to: 100)
        #expect(manager.getDeviceSyncOffsetMs(for: "u") == 100)
        manager.setDeviceSyncOffsetMs(for: "u", to: 5000)
        #expect(manager.getDeviceSyncOffsetMs(for: "u") == 3000)
        manager.setDeviceSyncOffsetMs(for: "u", to: -9000)
        #expect(manager.getDeviceSyncOffsetMs(for: "u") == -2000)
        manager.setDeviceSyncOffsetMs(for: "u", to: 0)
        #expect(manager.deviceSyncOffsetsMs["u"] == nil)
        #expect(manager.deviceSyncOffsetsMs.isEmpty)
    }

    @Test("resetDeviceSyncOffsets clears everything")
    func resetOffsets() {
        let manager = SettingsManager(directory: makeTempDir())
        manager.setDeviceSyncOffsetMs(for: "a", to: 10)
        manager.setDeviceSyncOffsetMs(for: "b", to: 20)
        manager.resetDeviceSyncOffsets()
        #expect(manager.deviceSyncOffsetsMs.isEmpty)
    }

    @Test("resetAllSettings clears offsets and restores the flag")
    func resetAll() {
        let manager = SettingsManager(directory: makeTempDir())
        manager.setDeviceSyncOffsetMs(for: "a", to: 10)
        var app = manager.appSettings
        app.alignAirPlayOutputs = false
        manager.updateAppSettings(app)
        #expect(manager.appSettings.alignAirPlayOutputs == false)
        manager.resetAllSettings()
        #expect(manager.deviceSyncOffsetsMs.isEmpty)
        #expect(manager.appSettings.alignAirPlayOutputs == true)
    }

    @Test("Values survive a save and reload from disk, saved version is 13")
    func diskRoundTrip() throws {
        let dir = makeTempDir()
        let manager = SettingsManager(directory: dir)
        manager.setDeviceSyncOffsetMs(for: "uid-x", to: 333)
        var app = manager.appSettings
        app.alignAirPlayOutputs = false
        manager.updateAppSettings(app)
        manager.flushSync()

        let reloaded = SettingsManager(directory: dir)
        #expect(reloaded.getDeviceSyncOffsetMs(for: "uid-x") == 333)
        #expect(reloaded.appSettings.alignAirPlayOutputs == false)

        let data = try Data(contentsOf: dir.appendingPathComponent("settings.json"))
        let obj = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(obj["version"] as? Int == 13)
    }

    @Test("SyncOffsetFormat clamps, formats and parses")
    func formatHelpers() {
        #expect(SyncOffsetFormat.clamp(-2001) == -2000)
        #expect(SyncOffsetFormat.clamp(3001) == 3000)
        #expect(SyncOffsetFormat.clamp(42) == 42)
        #expect(SyncOffsetFormat.label(120) == "+120 ms")
        #expect(SyncOffsetFormat.label(-40) == "-40 ms")
        #expect(SyncOffsetFormat.label(0) == "0 ms")
        #expect(SyncOffsetFormat.parse("+120 ms") == 120)
        #expect(SyncOffsetFormat.parse(" -40 ") == -40)
        #expect(SyncOffsetFormat.parse("abc") == nil)
        #expect(SyncOffsetFormat.parse("1.5") == nil)
    }
}
