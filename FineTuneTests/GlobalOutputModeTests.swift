// Single / Multi for everything, the same choice per app, and what the volume keys act on.
import Testing
import Foundation
import AppKit
@testable import FineTune

@Suite("Global Single / Multi outputs")
@MainActor
struct GlobalOutputModeTests {
    private static let mac = "BuiltInSpeakerDevice"
    private static let homePod = "11111111-1111-4111-8111-111111111111-111-Audio"
    private static let bluetooth = "AA-BB-CC-DD-EE-01:output"

    @MainActor private final class World {
        let monitor = MockAudioDeviceMonitor()
        let volume: MockDeviceVolumeProviding
        let settings = SettingsManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let processes = StubProcessMonitor()
        let permission = AudioRecordingPermission()
        let engine: AudioEngine
        var taps: [pid_t: RecordingProcessTapController] = [:]
        var created = 0
        let safari = AudioApp(id: 1, processObjectIDs: [11], name: "Safari", icon: NSImage(), bundleID: "com.apple.Safari")
        let chrome = AudioApp(id: 2, processObjectIDs: [21], name: "Chrome", icon: NSImage(), bundleID: "com.google.Chrome")

        init(defaultUID: String, homePod: Bool = true, bluetooth: Bool = true, multi: Bool = true, access: AudioCapturePermissionStatus = .authorized) {
            monitor.addOutputDevice(Self.device(1, GlobalOutputModeTests.mac, "MacBook Pro Speakers", .builtIn))
            if homePod { monitor.addOutputDevice(Self.device(2, GlobalOutputModeTests.homePod, "Bedroom", .airPlay)) }
            if bluetooth { monitor.addOutputDevice(Self.device(3, GlobalOutputModeTests.bluetooth, "Beats Flex", .bluetooth)) }
            volume = MockDeviceVolumeProviding(deviceMonitor: monitor)
            volume.defaultDeviceUID = defaultUID
            if !multi { settings.appSettings.globalOutputs = AppOutputOverride(mac: false, airPlay: true, multi: false) }
            // As in the real app, the Mac is known first, so a USB or HDMI output ranks below it.
            for device in monitor.outputDevices { settings.ensureDeviceInPriority(device.uid) }
            processes.activeApps = [safari, chrome]
            permission.status = access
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
            record = { [weak self] in self?.taps[$0.app.id] = $0; self?.created += 1 }
            engine.applyPersistedSettings()
        }

        static func device(_ id: UInt32, _ uid: String, _ name: String, _ transport: TransportType) -> AudioDevice {
            var d = AudioDevice(id: id, uid: uid, name: name, icon: nil, supportsAutoEQ: false)
            d.transportType = transport
            return d
        }

        var visible: [AudioDevice] { monitor.outputDevices }
        func playing(_ app: AudioApp) -> Set<String> { Set(taps[app.id]?.currentDeviceUIDs ?? []) }
        /// The app's sound goes through a tap that has not been given up.
        func held(_ app: AudioApp) -> Bool {
            guard let tap = taps[app.id] else { return false }
            return !tap.events.contains { if case .invalidate = $0 { true } else { false } }
        }
        func connect(_ device: AudioDevice) {
            monitor.addOutputDevice(device)
            monitor.onDeviceConnected?(device.uid, device.name)
        }
        /// macOS reports the lost device and the new system output in either order.
        func disconnect(_ device: AudioDevice, _ order: Drop) {
            let wasDefault = volume.defaultDeviceUID == device.uid
            if order == .systemOutputFirst, wasDefault {
                volume.defaultDeviceUID = GlobalOutputModeTests.mac
                volume.onDefaultDeviceChanged?(GlobalOutputModeTests.mac)
            }
            monitor.removeOutputDevice(uid: device.uid)
            monitor.onDeviceDisconnected?(device.uid, device.name)
            if order == .deviceFirst, wasDefault {
                volume.defaultDeviceUID = GlobalOutputModeTests.mac
                volume.onDefaultDeviceChanged?(GlobalOutputModeTests.mac)
            }
        }
        func settle() async { try? await Task.sleep(for: .milliseconds(700)) }
    }

    @Test("An app on a call is left alone, others keep their outputs, and it comes back after the call", arguments: [true, false])
    func callIsLeftAlone(multi: Bool) async {
        let w = World(defaultUID: Self.mac, multi: multi)
        await w.settle()
        #expect(w.held(w.chrome))
        let onCall = AudioApp(id: 2, processObjectIDs: [21], name: "Chrome", icon: NSImage(), bundleID: "com.google.Chrome", isOnCall: true)
        w.processes.activeApps = [w.safari, onCall]
        w.processes.onAppsChanged?(w.processes.activeApps)
        await w.settle()
        #expect(!w.held(w.chrome) && w.held(w.safari))
        // Choosing outputs or a short gap during the call must not take it back.
        w.engine.tapGlobalOutput(Self.homePod, visible: w.visible)
        w.processes.activeApps = [w.safari]
        w.processes.onAppsChanged?(w.processes.activeApps)
        await w.settle()
        w.processes.activeApps = [w.safari, onCall]
        w.processes.onAppsChanged?(w.processes.activeApps)
        try? await Task.sleep(for: .seconds(2.5))
        #expect(!w.held(w.chrome))
        w.processes.activeApps = [w.safari, w.chrome]
        w.processes.onAppsChanged?(w.processes.activeApps)
        try? await Task.sleep(for: .seconds(2.8))
        #expect(w.held(w.chrome))
        #expect(w.playing(w.chrome) == w.playing(w.safari))
    }

    @Test("What counts as a call")
    func callDetection() {
        let mac = CallDetection.macSpeakers, mic = "BuiltInMicrophoneDevice"
        func call(_ i: Bool, _ o: Bool, _ inputs: Set<String>, _ outputs: Set<String>) -> Bool {
            CallDetection.isCall(inputRunning: i, outputRunning: o, inputs: inputs, outputs: outputs)
        }
        #expect(call(true, true, [mic, mac], [mac]))
        #expect(!call(true, true, [mic], [mac]))
        #expect(call(true, true, [mic], ["homepod"]))
        #expect(call(true, true, ["airpods:input"], ["airpods:output"]))
        #expect(!call(false, true, [], [mac]) && !call(true, false, [mic], []))
    }

    @Test("Single plays everything on one output and keeps the HomePod connected")
    func singleKeepsHomePodConnected() async {
        let w = World(defaultUID: Self.homePod, multi: false)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.homePod])
        w.engine.tapGlobalOutput(Self.mac, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac] && w.playing(w.chrome) == [Self.mac])
        #expect(w.engine.globalTickedUIDs() == [Self.mac])
        #expect(w.volume.defaultDeviceUID == Self.homePod, "moving the system output would disconnect the HomePod")
        w.engine.tapGlobalOutput(Self.homePod, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.homePod])
    }

    @Test("Multi ticks outputs on and off, and the last one stays on")
    func multiToggles() async {
        let w = World(defaultUID: Self.homePod)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod])
        w.engine.tapGlobalOutput(Self.bluetooth, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod, Self.bluetooth])
        for uid in [Self.homePod, Self.bluetooth, Self.mac] { w.engine.tapGlobalOutput(uid, visible: w.visible) }
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
        #expect(w.engine.globalOutputMode == .multi)
        #expect(w.volume.defaultDeviceUID == Self.homePod)
    }

    @Test("Multi works without any AirPlay speaker")
    func multiWithoutHomePod() async {
        let w = World(defaultUID: Self.mac, homePod: false)
        w.engine.tapGlobalOutput(Self.bluetooth, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.bluetooth])
        w.engine.tapGlobalOutput(Self.mac, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.bluetooth])
        #expect(w.volume.defaultDeviceUID == Self.bluetooth)
    }

    @Test("Single and back to Multi restores the set")
    func modeRoundTrip() async {
        let w = World(defaultUID: Self.homePod)
        w.engine.tapGlobalOutput(Self.bluetooth, visible: w.visible)
        w.engine.setGlobalOutputMode(.single, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.homePod])
        w.engine.setGlobalOutputMode(.multi, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod, Self.bluetooth])
    }

    @Test("Picking headphones in macOS is followed, not overruled by the Multi set")
    func macOSChoiceOutsideTheSet() async {
        let w = World(defaultUID: Self.bluetooth, homePod: false)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.bluetooth])
        #expect(w.engine.globalTickedUIDs() == [Self.bluetooth])
    }

    @Test("One app has its own Single or Multi on top of the global choice")
    func perAppMode() async {
        let w = World(defaultUID: Self.homePod, multi: false)
        let id = "com.apple.Safari"
        #expect(w.engine.outputMode(identifier: id) == .single)
        w.engine.setOutputMode(identifier: id, to: .multi, visible: w.visible)
        #expect(w.engine.outputMode(identifier: id) == .multi, "stays Multi while only one output is ticked")
        w.engine.setTickedOutputs(identifier: id, to: [Self.mac, Self.homePod], visible: w.visible, mode: .multi)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod] && w.playing(w.chrome) == [Self.homePod])
        w.engine.setOutputMode(identifier: id, to: .single, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari).count == 1)
        w.engine.followEverything(identifier: id)
        #expect(w.engine.outputMode(identifier: id) == w.engine.globalOutputMode)
    }

    @Test("Volume keys act on what is playing, not on a HomePod that is only connected")
    func volumeKeyTargets() {
        let w = World(defaultUID: Self.homePod)
        #expect(w.engine.volumeKeyDevices.map(\.uid) == [Self.homePod, Self.mac])
        w.engine.tapGlobalOutput(Self.homePod, visible: w.visible)
        #expect(w.engine.volumeKeyDevices.map(\.uid) == [Self.mac])
    }

    // MARK: One volume control, several outputs

    /// Mac at 60%, HomePod at 40%, both as slider positions.
    private func balanced(_ w: World) {
        for (id, slider) in [(UInt32(1), 0.6), (2, 0.4), (3, 0.5)] {
            w.volume.volumes[id] = VolumeMapping.systemGain(forSliderFraction: slider, tier: .hardware)
        }
    }
    private func slider(_ w: World, _ id: UInt32) -> Double { (w.engine.sliderPosition(of: id) * 1000).rounded() / 1000 }

    @Test("The on-screen slider moves the HomePod and the Mac together")
    func overlaySliderMovesAll() {
        let w = World(defaultUID: Self.homePod)
        balanced(w)
        w.engine.setGroupVolume(sliderFraction: 0.6)
        #expect(slider(w, 2) == 0.6 && slider(w, 1) == 0.8)
        #expect(w.engine.volumeKeyDeviceNames.contains("Bedroom") && w.engine.volumeKeyDeviceNames.contains("MacBook Pro Speakers"))
    }

    @Test("Down to silence and back restores the balance, and everything is silent in between")
    func silenceAndBack() {
        let w = World(defaultUID: Self.homePod)
        balanced(w)
        for step in stride(from: 0.4, through: 0, by: -0.1) { w.engine.setGroupVolume(sliderFraction: max(0, step)) }
        w.engine.setGroupVolume(sliderFraction: 0)
        #expect(w.volume.muteStates[1] == true && w.volume.muteStates[2] == true)
        w.engine.setGroupVolume(sliderFraction: 0.4)
        #expect(slider(w, 2) == 0.4 && slider(w, 1) == 0.6)
        #expect(w.volume.muteStates[1] == false && w.volume.muteStates[2] == false)
        w.engine.setGroupVolume(sliderFraction: 1)
        w.engine.setGroupVolume(sliderFraction: 0.4)
        #expect(slider(w, 1) == 0.6)
    }

    @Test("A volume change made in macOS moves the other outputs too")
    func systemChangeIsFollowed() {
        let w = World(defaultUID: Self.homePod)
        balanced(w)
        w.volume.changeFromSystem(2, to: VolumeMapping.systemGain(forSliderFraction: 0.3, tier: .hardware))
        #expect(slider(w, 1) == 0.5)
        w.volume.changeFromSystem(1, to: VolumeMapping.systemGain(forSliderFraction: 0.9, tier: .hardware))
        #expect(slider(w, 2) == 0.3, "only the system output leads")
        w.volume.onExternalMuteChange?(2, true)
        #expect(w.volume.muteStates[1] == true)
    }

    @Test("An output muted on its own stays muted when the volume goes up")
    func ownMuteStays() {
        let w = World(defaultUID: Self.homePod)
        balanced(w)
        w.volume.setMute(for: 1, to: true)
        w.engine.setGroupVolume(sliderFraction: 0.5)
        #expect(w.volume.muteStates[1] == true)
    }

    @Test("Single leaves the other outputs alone, but an app's own Multi choice counts")
    func ownMultiChoiceCounts() async {
        let w = World(defaultUID: Self.homePod, multi: false)
        balanced(w)
        w.engine.setGroupVolume(sliderFraction: 0.5)
        #expect(slider(w, 1) == 0.6)
        w.engine.setTickedOutputs(identifier: "com.apple.Safari", to: [Self.mac, Self.homePod], visible: w.visible, mode: .multi)
        #expect(w.engine.volumeKeyDevices.map(\.uid) == [Self.homePod, Self.mac])
        w.engine.setGroupVolume(sliderFraction: 0.6)
        #expect(slider(w, 1) == 0.7)
    }

    @Test("Changing an app's mode while its headphones are away does not forget them")
    func absentHeadphonesAreKept() {
        let w = World(defaultUID: Self.homePod, bluetooth: false)
        let id = "com.apple.Safari"
        w.settings.setOutputOverride(AppOutputOverride(mac: false, airPlay: false, devices: [Self.bluetooth], multi: true), for: id)
        w.engine.setOutputMode(identifier: id, to: .single, visible: w.visible)
        #expect(w.settings.outputOverride(for: id)?.devices == [Self.bluetooth])
        #expect(w.engine.outputMode(identifier: id) == .single)
    }

    enum Drop: CaseIterable { case deviceFirst, systemOutputFirst }

    @Test("Headphones or a USB output pulled out mid-song: the Mac takes over, and they get the sound back", arguments: Drop.allCases,
          [(TransportType.usb, "usb-dac"), (.hdmi, "hdmi-tv"), (.bluetooth, "AA-BB-CC-DD-EE-01:output")])
    func unpluggedOutputGetsTheSoundBack(order: Drop, kind: (TransportType, String)) async {
        let w = World(defaultUID: Self.mac, homePod: false, bluetooth: false, multi: false)
        let device = World.device(7, kind.1, "Living room", kind.0)
        w.connect(device)
        w.engine.tapGlobalOutput(kind.1, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [kind.1])
        w.disconnect(device, order)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac] && w.playing(w.chrome) == [Self.mac])
        w.connect(device)
        await w.settle()
        #expect(w.playing(w.safari) == [kind.1] && w.playing(w.chrome) == [kind.1])
        #expect(w.volume.defaultDeviceUID == kind.1)
    }

    @Test("Another output chosen while the first one is away is kept")
    func choiceWhileAwayIsKept() async {
        let w = World(defaultUID: Self.mac, homePod: false, bluetooth: false, multi: false)
        let device = World.device(7, "usb-dac", "USB DAC", .usb)
        w.connect(device)
        w.engine.tapGlobalOutput("usb-dac", visible: w.visible)
        w.disconnect(device, .deviceFirst)
        await w.settle()
        w.engine.tapGlobalOutput(Self.mac, visible: w.visible)
        await w.settle()
        w.connect(device)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
    }

    @Test("In Multi, an output that drops out joins again", arguments: Drop.allCases)
    func multiOutputJoinsAgain(order: Drop) async {
        let w = World(defaultUID: Self.mac, homePod: false)
        let device = w.monitor.device(for: Self.bluetooth)!
        w.engine.tapGlobalOutput(Self.bluetooth, visible: w.visible)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.bluetooth])
        w.disconnect(device, order)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac])
        w.connect(device)
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.bluetooth])
    }

    @Test("Without audio access nothing is touched; once it is allowed the sound is taken over without a restart",
          arguments: [AudioCapturePermissionStatus.denied, .unknown])
    func audioAccessAllowedLater(before: AudioCapturePermissionStatus) async {
        let w = World(defaultUID: Self.mac, homePod: false, access: before)
        w.engine.tapGlobalOutput(Self.bluetooth, visible: w.visible)
        await w.settle()
        #expect(w.created == 0)
        w.permission.status = .denied
        await w.settle()
        #expect(w.created == 0)
        w.permission.status = .authorized
        await w.settle()
        #expect(w.playing(w.safari) == [Self.mac, Self.bluetooth] && w.playing(w.chrome) == [Self.mac, Self.bluetooth])
    }

    @Test("The app's own write and a speaker that just connected are not taken for a user change")
    func externalFilter() {
        var filter = ExternalVolumeFilter()
        let now = Date()
        #expect(filter.isExternal(1, at: now))
        filter.noteOwnWrite(1, at: now)
        #expect(!filter.isExternal(1, at: now + 0.5) && filter.isExternal(1, at: now + 1.5))
        filter.noteAppeared(2, at: now)
        #expect(!filter.isExternal(2, at: now + 3) && filter.isExternal(2, at: now + 5))
    }

    @Test("An app that restarts its sound process is connected again")
    func newSoundProcess() async {
        let w = World(defaultUID: Self.homePod)
        await w.settle()
        let before = w.created
        let restarted = AudioApp(id: 1, processObjectIDs: [12], name: "Safari", icon: NSImage(), bundleID: "com.apple.Safari")
        w.processes.activeApps = [restarted, w.chrome]
        w.processes.onAppsChanged?(w.processes.activeApps)
        await w.settle()
        #expect(w.created == before + 1)
        #expect(w.taps[1]?.app.processObjectIDs == [12])
        #expect(w.playing(w.safari) == [Self.mac, Self.homePod])
    }

    @Test("When moving an app fails, it is connected afresh on the wanted outputs")
    func failedMoveRecovers() async {
        let w = World(defaultUID: Self.homePod)
        await w.settle()
        let before = w.created
        w.taps[1]?.failsNextUpdate = true
        w.engine.setTickedOutputs(identifier: "com.apple.Safari", to: [Self.mac], visible: w.visible, mode: .single)
        await w.settle()
        #expect(w.created == before + 1)
        #expect(w.playing(w.safari) == [Self.mac])
    }

    @Test("Older settings keep their outputs", arguments: [(true, true, true), (true, false, false), (false, true, false)])
    func migration(mac: Bool, airPlay: Bool, multi: Bool) throws {
        let json = Data("{\"mirrorAirPlayToBuiltIn\":\(mac),\"playOnAirPlay\":\(airPlay)}".utf8)
        let s = try JSONDecoder().decode(AppSettings.self, from: json)
        #expect(s.multiOutput == multi && s.globalOutputs.mac == mac && s.globalOutputs.airPlay == airPlay)
    }

    @Test("The Settings window is parked with one pixel on the rightmost screen")
    func parkingSpot() {
        let one = CGRect(x: 0, y: 0, width: 1728, height: 1117)
        #expect(SoundSettingsAirPlay.parkingSpot(screens: [one]) == CGPoint(x: 1727, y: 1116))
        #expect(SoundSettingsAirPlay.parkingSpot(screens: [one, CGRect(x: 1728, y: 100, width: 1920, height: 1080)]) == CGPoint(x: 3647, y: 1016))
    }
}
