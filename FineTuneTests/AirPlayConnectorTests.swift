// FineTuneTests/AirPlayConnectorTests.swift
// Reconnecting an AirPlay speaker: row parsing, speaker naming and the connector's state handling.
import Testing
import Foundation
@testable import FineTune

@Suite("AirPlay speaker reconnect")
@MainActor
struct AirPlayConnectorTests {
    private func makeSettings() -> SettingsManager {
        SettingsManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
    }

    // MARK: Row parsing and naming

    @Test("Only AirPlay rows count, in list order, without duplicates or blanks")
    func parsesSpeakers() {
        let rows: [SoundSettingsAirPlay.Row] = [
            .init(name: "MacBook Pro Speakers", type: "Built-in"),
            .init(name: "Bedroom", type: "AirPlay"),
            .init(name: "Robin's AirPods Pro", type: "Bluetooth"),
            .init(name: "Living Room TV", type: "airplay"),
            .init(name: "Bedroom", type: "AirPlay"),
            .init(name: "  ", type: "AirPlay"),
        ]
        #expect(SoundSettingsAirPlay.airPlaySpeakerNames(in: rows) == ["Bedroom", "Living Room TV"])
    }

    @Test("The generic AirPlay output name becomes the remembered speaker name")
    func friendlyName() {
        #expect(AudioDeviceMonitor.displayName(halName: "AirPlay", transport: .airPlay, preferredAirPlayName: "Bedroom") == "Bedroom")
        #expect(AudioDeviceMonitor.displayName(halName: " airplay ", transport: .airPlay, preferredAirPlayName: "Bedroom") == "Bedroom")
        #expect(AudioDeviceMonitor.displayName(halName: "AirPlay", transport: .airPlay, preferredAirPlayName: nil) == "AirPlay")
        #expect(AudioDeviceMonitor.displayName(halName: "Kitchen", transport: .airPlay, preferredAirPlayName: "Bedroom") == "Kitchen")
        #expect(AudioDeviceMonitor.displayName(halName: "AirPlay", transport: .builtIn, preferredAirPlayName: "Bedroom") == "AirPlay")
    }

    @Test("Old settings without the new fields decode with defaults")
    func settingsDefaults() throws {
        let decoded = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(decoded.knownAirPlaySpeakers.isEmpty)
        #expect(decoded.lastAirPlaySpeaker == nil)
    }

    // MARK: Connector

    @Test("A successful connect remembers the speaker and reports it")
    func connectSucceeds() async {
        let settings = makeSettings()
        var connected: String?
        let connector = AirPlayConnector(settings: settings, isConnected: { true },
                                         listSpeakers: { .success([]) }, connectSpeaker: { _ in .success(()) },
                                         requestTrust: {}, connectTimeout: .milliseconds(300))
        connector.onConnected = { connected = $0 }
        await connector.connect("Bedroom")
        #expect(connector.phase == .idle)
        #expect(settings.appSettings.lastAirPlaySpeaker == "Bedroom")
        #expect(connector.knownSpeakers == ["Bedroom"])
        #expect(connected == "Bedroom")
    }

    @Test("Missing accessibility permission asks for it and gives a clear message")
    func notTrusted() async {
        var asked = 0
        let connector = AirPlayConnector(settings: makeSettings(), isConnected: { false },
                                         listSpeakers: { .failure(.notTrusted) }, connectSpeaker: { _ in .failure(.notTrusted) },
                                         requestTrust: { asked += 1 }, connectTimeout: .milliseconds(100))
        await connector.connect("Bedroom")
        #expect(connector.errorMessage?.contains("Accessibility") == true)
        #expect(asked == 1)
        await connector.refreshSpeakers()
        #expect(asked == 2)
    }

    @Test("Selecting the speaker but never seeing the output fails after the timeout")
    func neverConnects() async {
        let settings = makeSettings()
        let connector = AirPlayConnector(settings: settings, isConnected: { false },
                                         listSpeakers: { .success([]) }, connectSpeaker: { _ in .success(()) },
                                         requestTrust: {}, connectTimeout: .milliseconds(400))
        await connector.connect("Bedroom")
        #expect(connector.errorMessage?.contains("did not connect") == true)
        #expect(settings.appSettings.lastAirPlaySpeaker == nil)
    }

    @Test("Finding speakers stores them, and an empty result is reported")
    func refresh() async {
        let settings = makeSettings()
        var result: Result<[String], SoundSettingsAirPlay.Failure> = .success(["Bedroom", "Living Room TV"])
        let connector = AirPlayConnector(settings: settings, isConnected: { false },
                                         listSpeakers: { result }, connectSpeaker: { _ in .success(()) },
                                         requestTrust: {}, connectTimeout: .milliseconds(100))
        await connector.refreshSpeakers()
        #expect(connector.knownSpeakers == ["Bedroom", "Living Room TV"])
        #expect(connector.preferredSpeaker == "Bedroom")
        result = .success([])
        await connector.refreshSpeakers()
        #expect(connector.errorMessage != nil)
        #expect(connector.knownSpeakers == ["Bedroom", "Living Room TV"])   // the earlier list is kept
    }

    @Test("Connect with no known speaker scans first")
    func connectScansWhenNothingKnown() async {
        let settings = makeSettings()
        let connector = AirPlayConnector(settings: settings, isConnected: { false },
                                         listSpeakers: { .success(["Bedroom"]) }, connectSpeaker: { _ in .success(()) },
                                         requestTrust: {}, connectTimeout: .milliseconds(100))
        await connector.connect()
        #expect(connector.knownSpeakers == ["Bedroom"])
    }

    @Test("Everything the Mac's Sound menu offers is listed, without this Mac, with an icon that fits")
    func networkReceivers() {
        let found: [(name: String, txt: [String: String])] = [
            ("Samsung TV", ["model": "UCU7000", "integrator": "Samsung"]),
            ("My Mac", ["model": "Mac14,10"]), ("My Mac", ["model": "Mac14,10"]),
            ("Bedroom", ["model": "AudioAccessory5,1"]),
            ("Left", ["model": "AudioAccessory5,1", "tsid": "1", "gpn": "Living Room"]),
            ("Right", ["model": "AudioAccessory5,1", "tsid": "1", "gpn": "Living Room"]),
        ]
        #expect(AirPlayBrowser.receivers(from: found, thisMac: "My Mac") == [
            .init(name: "Bedroom", symbol: "homepod.fill"), .init(name: "Living Room", symbol: "homepod.fill"),
            .init(name: "Samsung TV", symbol: "tv"),
        ])
    }

    @Test("Speakers on the network are offered next to the one used last")
    func knownFromNetwork() {
        let settings = makeSettings()
        settings.appSettings.lastAirPlaySpeaker = "Bedroom"
        let connector = AirPlayConnector(settings: settings, isConnected: { false })
        connector.browser.update([.init(name: "Bedroom", symbol: "homepod.fill"), .init(name: "Samsung TV", symbol: "tv")])
        #expect(connector.knownSpeakers == ["Bedroom", "Samsung TV"])
        #expect(connector.symbol(for: "Samsung TV") == "tv")
    }

    @Test("Moving to another speaker only succeeds once the connection has changed")
    func switchesSpeaker() async {
        let settings = makeSettings()
        settings.appSettings.lastAirPlaySpeaker = "Bedroom"
        var session = "one", next = "one"
        let connector = AirPlayConnector(settings: settings, isConnected: { true }, session: { session },
                                         connectSpeaker: { _ in session = next; return .success(()) },
                                         requestTrust: {}, connectTimeout: .milliseconds(300))
        await connector.connect("Samsung TV")
        #expect(connector.errorMessage?.contains("did not connect") == true)
        #expect(settings.appSettings.lastAirPlaySpeaker == "Bedroom")
        next = "two"
        await connector.connect("Samsung TV")
        #expect(connector.phase == .idle)
        #expect(settings.appSettings.lastAirPlaySpeaker == "Samsung TV")
    }

    @Test("A different apostrophe or space is still the same speaker")
    func sameSpeaker() {
        #expect(SoundSettingsAirPlay.isSameSpeaker("Myra\u{2019}s Tv", "Myra s Tv"))
        #expect(!SoundSettingsAirPlay.isSameSpeaker("Bedroom", "Bedroom 2"))
        #expect(!SoundSettingsAirPlay.isSameSpeaker("!", "?"))
    }
}
