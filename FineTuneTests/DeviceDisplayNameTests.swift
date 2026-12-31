// FineTuneTests/DeviceDisplayNameTests.swift
import Testing
import Foundation
@testable import FineTune

@Suite("DeviceDisplayName")
struct DeviceDisplayNameTests {

    @Test("AirPlay device named just AirPlay gets the friendly title and no subtitle")
    func bareAirPlay() {
        #expect(DeviceDisplayName.title(name: "AirPlay", transport: .airPlay) == "AirPlay speaker")
        #expect(DeviceDisplayName.title(name: "airplay", transport: .airPlay) == "AirPlay speaker")
        #expect(DeviceDisplayName.subtitle(name: "AirPlay", transport: .airPlay) == nil)
    }

    @Test("Named AirPlay device keeps its name and gets the subtitle")
    func namedAirPlay() {
        #expect(DeviceDisplayName.title(name: "Bedroom", transport: .airPlay) == "Bedroom")
        #expect(DeviceDisplayName.subtitle(name: "Bedroom", transport: .airPlay) == "AirPlay speaker")
    }

    @Test("Non-AirPlay devices are unchanged")
    func nonAirPlay() {
        #expect(DeviceDisplayName.title(name: "AirPlay", transport: .usb) == "AirPlay")
        #expect(DeviceDisplayName.title(name: "MacBook Pro Speakers", transport: .builtIn) == "MacBook Pro Speakers")
        #expect(DeviceDisplayName.subtitle(name: "MacBook Pro Speakers", transport: .builtIn) == nil)
        #expect(DeviceDisplayName.subtitle(name: "AirPods", transport: .bluetooth) == nil)
    }

    @Test("Sound settings link points at the Sound pane")
    func soundLink() {
        #expect(SoundSettingsLink.url.absoluteString == "x-apple.systempreferences:com.apple.Sound-Settings.extension")
    }

    @Test("Row caption combines the AirPlay subtitle and applied delay")
    func rowCaption() {
        #expect(DeviceRow.syncCaption(airPlaySubtitle: nil, syncDelayMs: nil) == nil)
        #expect(DeviceRow.syncCaption(airPlaySubtitle: nil, syncDelayMs: 0) == nil)
        #expect(DeviceRow.syncCaption(airPlaySubtitle: nil, syncDelayMs: 490) == "+490 ms")
        #expect(DeviceRow.syncCaption(airPlaySubtitle: "AirPlay speaker", syncDelayMs: nil) == "AirPlay speaker")
        #expect(DeviceRow.syncCaption(airPlaySubtitle: "AirPlay speaker", syncDelayMs: 120) == "AirPlay speaker · +120 ms")
    }
}
