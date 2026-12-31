// FineTuneTests/BrowserTabsTests.swift
import AVFoundation
import Foundation
import os
import Testing
@testable import FineTune

@MainActor
@Suite("Browser tabs", .serialized)
struct BrowserTabsTests {
    @MainActor
    private final class FakePlayer: TabSoundPlaying {
        let pid: pid_t = 4242
        let box = OSAllocatedUnfairLock(initialState: Data())
        var received: Data { box.withLock { $0 } }
        var isStopped = false
        var sink: @Sendable (Data) -> Void { { [box] data in box.withLock { $0.append(data) } } }
        func stop() { isStopped = true }
    }

    @MainActor private final class Made { var players: [FakePlayer] = [] }

    /// The real local connection, with this test in the place of the browser add-on.
    @MainActor
    private final class World {
        static var nextPort: UInt16 = 47900
        let settings = SettingsManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let engine: AudioEngine
        let tabs: BrowserTabs
        let socket: URLSessionWebSocketTask
        var players: [FakePlayer] { made.players }
        private let made: Made
        let tab = "homewide.tab.com.test.browser.7.0"

        init(memory: Duration = .seconds(60), origin: String = "chrome-extension://\(TabLink.chromiumAddOnID)") async throws {
            Self.nextPort += 1
            settings.appSettings.browserTabs = true
            let devices = MockAudioDeviceMonitor()
            let permission = AudioRecordingPermission()
            permission.status = .authorized
            engine = AudioEngine(
                permission: permission, settingsManager: settings, autoEQProfileManager: AutoEQProfileManager(), deviceProvider: devices,
                processMonitor: StubProcessMonitor(), deviceVolumeMonitor: MockDeviceVolumeProviding(deviceMonitor: devices),
                tapFactory: { app, uids, _ in RecordingProcessTapController(app: app, deviceUIDs: uids) }, startMonitorsAutomatically: false
            )
            let made = Made()
            self.made = made
            tabs = BrowserTabs(link: TabLink(port: Self.nextPort), memory: memory, findBrowser: { _ in "com.test.browser" }, makePlayer: { _ in
                let player = FakePlayer(); made.players.append(player); return player
            })
            var request = URLRequest(url: URL(string: "ws://127.0.0.1:\(Self.nextPort)")!)
            request.setValue(origin, forHTTPHeaderField: "Origin")
            socket = URLSession.shared.webSocketTask(with: request)
            engine.browserTabs = tabs
            tabs.attach(engine)
            try await Task.sleep(for: .milliseconds(200))
            socket.resume()
        }

        func say(_ json: String) async throws { try await socket.send(.string(json)) }
        func state(playing: Bool = true, capturing: Bool = false) async throws {
            try await say(#"{"type":"state","id":"7.0","title":"Song","site":"a.test","playing":\#(playing),"volume":0.5,"muted":false,"capturing":\#(capturing)}"#)
        }
        func next() async throws -> [String: Any] {
            guard case .string(let text) = try await socket.receive() else { return [:] }
            return try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
        }
        func until(_ what: String, _ condition: () -> Bool) async {
            for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
            #expect(condition(), "\(what)")
        }
        func close() { socket.cancel(with: .goingAway, reason: nil); tabs.setEnabled(false) }
    }

    @Test("only the add-on may connect, never a web page")
    func origins() async throws {
        #expect(TabLink.isAllowed(origin: "chrome-extension://\(TabLink.chromiumAddOnID)"))
        for origin in [nil, "", "https://evil.test", "http://127.0.0.1", "null", "chrome-extension://aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"] {
            #expect(!TabLink.isAllowed(origin: origin))
        }
        let world = try await World(origin: "https://evil.test")
        await #expect(throws: (any Error).self) { try await world.state(); _ = try await world.next() }
        #expect(world.tabs.tabs.isEmpty)
        world.close()
    }

    @Test("a tab is listed under its browser and told what to do")
    func controls() async throws {
        let world = try await World()
        try await world.state()
        await world.until("listed") { world.tabs.tabs.count == 1 }
        let tab = try #require(world.tabs.tabs(of: "com.test.browser").first)
        #expect(tab.id == world.tab && tab.name == "Song" && tab.isPlaying && tab.volume == 0.5)
        world.tabs.perform(.forward, for: tab)
        let forward = try await world.next()
        #expect(forward["type"] as? String == "forward" && forward["id"] as? String == "7.0")
        world.tabs.setVolume(0.25, for: tab)
        #expect(try await world.next()["value"] as? Double == 0.25)
        try await world.say(#"{"type":"gone","id":"7.0"}"#)
        await world.until("gone") { world.tabs.tabs.isEmpty }
        world.close()
    }

    @Test("own speakers: Homewide takes the sound over, plays it as one more app, and gives it back")
    func takeOver() async throws {
        let world = try await World()
        world.engine.setVolumeForInactive(identifier: "com.test.browser", to: 0.4)
        try await world.state()
        await world.until("listed") { world.tabs.tabs.count == 1 }
        world.engine.setOutputOverride(identifier: world.tab, AppOutputOverride(mac: true, airPlay: false))
        #expect(try await world.next()["type"] as? String == "capture")
        try await world.state(capturing: true)
        try await world.say(#"{"type":"sound","id":"7.0","rate":48000,"data":"AQACAA=="}"#)
        await world.until("sound arrived") { world.players.first?.received == Data([1, 0, 2, 0]) }
        // The next piece must not need the main thread, which this test keeps busy.
        try await world.say(#"{"type":"sound","id":"7.0","rate":48000,"data":"AwAEAA=="}"#)
        usleep(300_000)
        #expect(world.players.first?.received == Data([1, 0, 2, 0, 3, 0, 4, 0]))
        #expect(world.tabs.app(for: 4242)?.bundleID == world.tab)
        #expect(world.engine.getVolumeForInactive(identifier: world.tab) == 0.4, "as loud as in the browser")
        world.engine.followEverything(identifier: world.tab)
        #expect(try await world.next()["type"] as? String == "release")
        try await world.state(capturing: false)
        await world.until("player ended") { world.players.first?.isStopped == true }
        #expect(world.tabs.app(for: 4242) == nil)
        world.close()
    }

    @Test("a refusal keeps the tab on the browser's speakers and says why")
    func refusal() async throws {
        let world = try await World()
        try await world.state()
        await world.until("listed") { world.tabs.tabs.count == 1 }
        world.engine.setOutputOverride(identifier: world.tab, AppOutputOverride(mac: true, airPlay: false))
        _ = try await world.next()
        try await world.say(#"{"type":"refused","id":"7.0","reason":"protected"}"#)
        await world.until("explained") { world.tabs.message?.contains("copy-protected") == true }
        #expect(world.engine.followsEverything(identifier: world.tab))
        world.close()
    }

    @Test("a page that loads again keeps its speakers, a closed tab leaves nothing behind")
    func memory() async throws {
        let world = try await World(memory: .milliseconds(600))
        try await world.state()
        await world.until("listed") { world.tabs.tabs.count == 1 }
        world.engine.setOutputOverride(identifier: world.tab, AppOutputOverride(mac: true, airPlay: false))
        _ = try await world.next()
        try await world.say(#"{"type":"gone","id":"7.0"}"#)
        await world.until("gone") { world.tabs.tabs.isEmpty }
        try await world.state()
        #expect(try await world.next()["type"] as? String == "capture", "asked again after the reload")
        try await Task.sleep(for: .milliseconds(800))
        #expect(world.settings.outputOverride(for: world.tab) != nil)
        world.close()
        await world.until("forgotten") { world.settings.outputOverride(for: world.tab) == nil }
        #expect(world.tabs.tabs.isEmpty)
    }

    @Test("reads the browser's process from lsof")
    func finder() {
        let output = "p120\nf33\nn127.0.0.1:47831->127.0.0.1:50000\np77\nf9\nn127.0.0.1:50000->127.0.0.1:47831\n"
        #expect(BrowserFinder.pid(in: output, port: 50000) == 77)
        #expect(BrowserFinder.pid(in: output, port: 50001) == nil)
    }

    @Test("the buffer waits for some sound, plays it in order, and never grows")
    func buffer() {
        let buffer = TabSoundBuffer(sampleRate: 1000)
        var left = [Float](repeating: 9, count: 120), right = left
        func write(_ range: Range<Int>) { range.flatMap { [Int16($0), Int16(-$0)] }.withUnsafeBufferPointer(buffer.write) }
        write(1..<61)
        buffer.read(120, left: &left, right: &right)
        #expect(left.allSatisfy { $0 == 0 }, "still collecting")
        write(61..<121)
        buffer.read(120, left: &left, right: &right)
        #expect(left == (1...120).map { Float($0) / 32768 } && right == (1...120).map { Float(-$0) / 32768 })
        for start in stride(from: 0, to: 5000, by: 100) { write(start..<start + 100) }
        buffer.read(120, left: &left, right: &right)
        #expect(left[0] * 32768 > 4500, "old sound was dropped")
    }

    @Test("the add-on is part of the app and its id is the one that may connect")
    func addOn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let target = try BrowserAddOn.install(in: folder)
        _ = try BrowserAddOn.install(in: folder)
        #expect(try Set(FileManager.default.contentsOfDirectory(atPath: target.path)) == Set(BrowserAddOn.files))
        let manifest = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: target.appending(path: "manifest.json"))) as? [String: Any])
        #expect(manifest["manifest_version"] as? Int == 3)
    }
}
