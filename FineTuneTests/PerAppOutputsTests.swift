// FineTuneTests/PerAppOutputsTests.swift
// Two apps at once on different outputs, with any mix of Mac, AirPlay, Bluetooth and plugged-in devices.
import Testing
import Foundation
import AppKit
@testable import FineTune

@Suite("Per-app outputs")
@MainActor
struct PerAppOutputsTests {
    private static let mac = "BuiltInSpeakerDevice"
    private static let homePod = "11111111-1111-4111-8111-111111111111-111-Audio"
    private static let bluetooth = "AA-BB-CC-DD-EE-01:output"
    private static let usb = "USB-DAC"

    @MainActor
    private final class World {
        let monitor = MockAudioDeviceMonitor()
        let volume: MockDeviceVolumeProviding
        let settings: SettingsManager
        let processes = StubProcessMonitor()
        let engine: AudioEngine
        var taps: [pid_t: RecordingProcessTapController] = [:]
        let safari = AudioApp(id: 1, processObjectIDs: [], name: "Safari", icon: NSImage(), bundleID: "com.apple.Safari")
        let chrome = AudioApp(id: 2, processObjectIDs: [], name: "Chrome", icon: NSImage(), bundleID: "com.google.Chrome")

        init(directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString),
             devices: [AudioDevice], defaultUID: String) {
            devices.forEach(monitor.addOutputDevice)
            volume = MockDeviceVolumeProviding(deviceMonitor: monitor)
            volume.defaultDeviceUID = defaultUID
            settings = SettingsManager(directory: directory)
            processes.activeApps = [safari, chrome]
            let permission = AudioRecordingPermission()
            permission.status = .authorized
            var record: ((RecordingProcessTapController) -> Void)?
            engine = AudioEngine(
                permission: permission, settingsManager: settings, autoEQProfileManager: AutoEQProfileManager(),
                deviceProvider: monitor, processMonitor: processes, deviceVolumeMonitor: volume,
                tapFactory: { app, uids, _ in
                    let tap = RecordingProcessTapController(app: app, deviceUIDs: uids)
                    record?(tap)
                    return tap
                },
                isAlive: { _ in true }, startMonitorsAutomatically: false
            )
            record = { [weak self] in self?.taps[$0.app.id] = $0 }
            engine.applyPersistedSettings()
        }

        func playing(_ app: AudioApp) -> Set<String> { Set(taps[app.id]?.currentDeviceUIDs ?? []) }

        /// Lets queued tap updates and the debounced reconcile finish.
        func settle() async { try? await Task.sleep(for: .milliseconds(700)) }

        func unplug(_ uid: String) {
            let name = monitor.device(for: uid)?.name ?? uid
            monitor.removeOutputDevice(uid: uid)
            monitor.onDeviceDisconnected?(uid, name)
        }

        func plug(_ device: AudioDevice) {
            monitor.addOutputDevice(device)
            monitor.onDeviceConnected?(device.uid, device.name)
        }
    }

    private static func device(_ id: UInt32, _ uid: String, _ name: String, _ transport: TransportType) -> AudioDevice {
        var d = AudioDevice(id: id, uid: uid, name: name, icon: nil, supportsAutoEQ: false)
        d.transportType = transport
        return d
    }
    private static let macDevice = device(1, mac, "MacBook Pro Speakers", .builtIn)
    private static let homePodDevice = device(2, homePod, "Bedroom", .airPlay)
    private static let bluetoothDevice = device(3, bluetooth, "Beats Flex", .bluetooth)
    private static let usbDevice = device(4, usb, "USB DAC", .usb)
    private static let all = [macDevice, homePodDevice, bluetoothDevice, usbDevice]

    private func tick(_ w: World, _ app: AudioApp, _ uids: Set<String>) {
        w.engine.setTickedOutputs(identifier: app.persistenceIdentifier, to: uids, visible: w.engine.outputChoices(from: w.monitor.outputDevices))
    }

    @Test("Chrome stays on the Mac while Safari plays on the Mac, HomePod, Bluetooth and USB")
    func twoAppsDifferentOutputs() async {
        let w = World(devices: Self.all, defaultUID: Self.homePod)
        tick(w, w.chrome, [Self.mac])
        tick(w, w.safari, [Self.mac, Self.homePod, Self.bluetooth, Self.usb])
        await w.settle()
        #expect(w.playing(w.chrome) == [Self.mac])
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod, Self.bluetooth, Self.usb])
        #expect(w.engine.tickedOutputUIDs(identifier: "com.google.Chrome") == [Self.mac])
    }

    @Test("A Bluetooth output leaves and comes back without touching the other app")
    func bluetoothLeavesAndReturns() async {
        let w = World(devices: Self.all, defaultUID: Self.homePod)
        tick(w, w.chrome, [Self.mac])
        tick(w, w.safari, [Self.mac, Self.homePod, Self.bluetooth])
        await w.settle()
        w.unplug(Self.bluetooth)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod])
        #expect(w.playing(w.chrome) == [Self.mac])
        w.plug(Self.bluetoothDevice)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod, Self.bluetooth])
        #expect(w.playing(w.chrome) == [Self.mac])
    }

    @Test("A Bluetooth-only app falls back to the system output and returns to Bluetooth")
    func bluetoothOnly() async {
        let w = World(devices: [Self.macDevice, Self.bluetoothDevice], defaultUID: Self.mac)
        tick(w, w.safari, [Self.bluetooth])
        await w.settle()
        #expect(w.playing(w.safari) == [Self.bluetooth])
        w.unplug(Self.bluetooth)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
        w.plug(Self.bluetoothDevice)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.bluetooth])
    }

    @Test("A HomePod that comes back under a new UID is used again")
    func homePodNewUID() async {
        let w = World(devices: [Self.macDevice, Self.homePodDevice], defaultUID: Self.homePod)
        tick(w, w.safari, [Self.mac, Self.homePod])
        tick(w, w.chrome, [Self.mac])
        await w.settle()
        w.volume.defaultDeviceUID = Self.mac
        w.unplug(Self.homePod)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
        let newUID = "11111111-0d52-41dc-a29a-ac6fcdcee644-222-Audio"
        w.volume.defaultDeviceUID = newUID
        w.plug(Self.device(9, newUID, "Bedroom", .airPlay))
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, newUID])
        #expect(w.playing(w.chrome) == [Self.mac])
    }

    @Test("A new higher-priority Bluetooth device does not take the output away from the HomePod")
    func bluetoothDoesNotDisplaceHomePod() async {
        let w = World(devices: [Self.macDevice, Self.homePodDevice], defaultUID: Self.homePod)
        w.settings.setDevicePriorityOrder([Self.bluetooth, Self.homePod, Self.mac])
        w.plug(Self.bluetoothDevice)
        await w.settle()
        #expect(w.volume.defaultDeviceUID == Self.homePod)
    }

    @Test("Quick changes end on the last choice")
    func lastChoiceWins() async {
        let w = World(devices: Self.all, defaultUID: Self.mac)
        for uids in [[Self.mac, Self.usb], [Self.usb], [Self.mac, Self.bluetooth, Self.usb], [Self.bluetooth, Self.usb]] as [Set<String>] {
            tick(w, w.safari, uids)
        }
        await w.settle()
        #expect(w.playing(w.safari) == [Self.bluetooth, Self.usb])
    }

    @Test("Same as everything clears a choice and a hand-picked route")
    func followEverything() async {
        let w = World(devices: Self.all, defaultUID: Self.mac)
        tick(w, w.safari, [Self.usb, Self.bluetooth])
        await w.settle()
        #expect(!w.engine.followsEverything(identifier: "com.apple.Safari"))
        w.engine.followEverything(identifier: "com.apple.Safari")
        await w.settle()
        #expect(w.engine.followsEverything(identifier: "com.apple.Safari"))
        #expect(w.playing(w.safari) == [Self.mac])
        w.engine.setDevice(for: w.safari, deviceUID: Self.usb)
        await w.settle()
        #expect(w.engine.tickedOutputUIDs(identifier: "com.apple.Safari") == [Self.usb])
        w.engine.followEverything(identifier: "com.apple.Safari")
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
    }

    @Test("Routing to one device by hand replaces a choice of several")
    func handRouteReplacesChoice() async {
        let w = World(devices: Self.all, defaultUID: Self.homePod)
        tick(w, w.safari, [Self.mac, Self.homePod, Self.usb])
        await w.settle()
        w.engine.setDevice(for: w.safari, deviceUID: Self.usb)
        await w.settle()
        w.engine.reconcileAirPlayMirroring()
        await w.settle()
        #expect(w.playing(w.safari) == [Self.usb])
        #expect(w.engine.outputOverride(for: w.safari) == nil)
    }

    @Test("Choices survive a relaunch, and an unplugged device stays chosen")
    func persistence() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let w = World(directory: dir, devices: Self.all, defaultUID: Self.homePod)
        tick(w, w.safari, [Self.mac, Self.homePod, Self.bluetooth])
        tick(w, w.chrome, [Self.mac])
        await w.settle()
        w.unplug(Self.bluetooth)
        tick(w, w.safari, [Self.mac, Self.homePod, Self.usb])
        #expect(w.engine.outputOverride(for: w.safari)?.devices == [Self.usb, Self.bluetooth])
        w.settings.flushSync()
        let again = World(directory: dir, devices: Self.all, defaultUID: Self.homePod)
        await again.settle()
        #expect(again.playing(again.safari) == [Self.mac, Self.homePod, Self.usb, Self.bluetooth])
        #expect(again.playing(again.chrome) == [Self.mac])
    }

    @Test("A choice saved by the previous version still loads")
    func oldFormat() throws {
        let old = try JSONDecoder().decode(AppOutputOverride.self, from: Data(#"{"mac":true,"airPlay":false}"#.utf8))
        #expect(old == AppOutputOverride(mac: true, airPlay: false))
    }
}
