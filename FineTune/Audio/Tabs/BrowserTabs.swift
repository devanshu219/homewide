// FineTune/Audio/Tabs/BrowserTabs.swift
import AppKit
import Darwin
import os

/// The browser tabs that play something, and the sound of those that have speakers of their own.
@Observable
@MainActor
final class BrowserTabs {
    private(set) var tabs: [BrowserTab] = []
    /// Why the last choice did not work, for the menu.
    var message: String?
    /// Browsers whose add-on is connected now.
    var connectedBrowsers: Set<String> { Set(browsers.values) }

    private var browsers: [Int: String] = [:]
    @ObservationIgnored private weak var engine: AudioEngine?
    @ObservationIgnored private let link: TabLink
    @ObservationIgnored private let findBrowser: (UInt16) async -> String?
    @ObservationIgnored private let makePlayer: (Double) -> (any TabSoundPlaying)?
    /// Messages that arrive before it is known which browser sent them.
    @ObservationIgnored private var waiting: [Int: [TabMessage]] = [:]
    @ObservationIgnored private var routes: [String: (connection: Int, id: String)] = [:]
    /// The routes that send their sound straight to a player.
    @ObservationIgnored private var playing: [String: (connection: Int, id: String)] = [:]
    @ObservationIgnored private var asked: Set<String> = []
    @ObservationIgnored private var players: [String: any TabSoundPlaying] = [:]
    /// A page that loads again keeps its tab's speakers if it is back within this time.
    @ObservationIgnored private let memory: Duration

    init(link: TabLink = TabLink(), memory: Duration = .seconds(60),
         findBrowser: @escaping (UInt16) async -> String? = BrowserFinder.bundleID,
         makePlayer: @escaping (Double) -> (any TabSoundPlaying)? = { TabPlayerProcess(sampleRate: $0) }) {
        self.link = link
        self.memory = memory
        self.findBrowser = findBrowser
        self.makePlayer = makePlayer
        link.onOpen = { [weak self] connection, port in self?.opened(connection, port: port) }
        link.onMessage = { [weak self] connection, message in self?.received(message, from: connection) }
        link.onClose = { [weak self] connection in self?.closed(connection) }
    }

    func attach(_ engine: AudioEngine) {
        self.engine = engine
        engine.settingsManager.forgetTabs()
        setEnabled(engine.settingsManager.appSettings.browserTabs)
    }

    func setEnabled(_ enabled: Bool) {
        if enabled { link.start() } else { link.stop() }
    }

    /// The tabs of one browser, those that play first.
    func tabs(of bundleID: String?) -> [BrowserTab] {
        let own = tabs.filter { $0.browserBundleID == bundleID }
        return own.filter(\.isPlaying) + own.filter { !$0.isPlaying }
    }

    /// The tab behind a sound process, as an app for the audio engine.
    func app(for pid: pid_t) -> AudioApp? {
        guard let id = players.first(where: { $0.value.pid == pid })?.key else { return nil }
        let tab = tabs.first { $0.id == id }
        return AudioApp(id: pid, processObjectIDs: [], name: tab?.name ?? "Tab",
                        icon: DisplayableApp.loadIcon(bundleID: tab?.browserBundleID), bundleID: id)
    }

    // MARK: Actions

    func perform(_ action: PlaybackController.Action, for tab: BrowserTab) {
        send(["type": action == .back ? "back" : action == .forward ? "forward" : "playPause"], to: tab.id)
    }

    func setVolume(_ volume: Double, for tab: BrowserTab) { send(["type": "volume", "value": volume], to: tab.id) }
    func setMuted(_ muted: Bool, for tab: BrowserTab) { send(["type": "mute", "value": muted], to: tab.id) }

    /// Call after the speakers of a tab were changed.
    func outputsChanged(for id: String) {
        guard let tab = tabs.first(where: { $0.id == id }), let engine else { return }
        if engine.followsEverything(identifier: id) {
            if tab.isTakenOver || asked.contains(id) { send(["type": "release"], to: id) }
            asked.remove(id)
        } else if !tab.isTakenOver, !asked.contains(id) {
            message = nil
            asked.insert(id)
            send(["type": "capture"], to: id)
        }
    }

    // MARK: Messages from the browsers

    private func send(_ message: [String: any Sendable], to id: String) {
        guard let route = routes[id] else { return }
        link.send(message.merging(["id": route.id]) { $1 }, to: route.connection)
    }

    private func opened(_ connection: Int, port: UInt16) {
        waiting[connection] = []
        Task {
            let browser = await findBrowser(port)
            // Closed meanwhile.
            guard let early = waiting.removeValue(forKey: connection) else { return }
            browsers[connection] = browser ?? "unknown"
            early.forEach { received($0, from: connection) }
        }
    }

    private func received(_ message: TabMessage, from connection: Int) {
        if waiting[connection] != nil {
            if waiting[connection]!.count < 500 { waiting[connection]!.append(message) }
            return
        }
        guard let browser = browsers[connection], message.id.count < 64 else { return }
        let id = "\(BrowserTab.prefix)\(browser).\(message.id)"
        switch message.type {
        case "state":
            guard let tab = BrowserTab(message, id: id, browserBundleID: browser) else { return }
            routes[id] = (connection, message.id)
            if let index = tabs.firstIndex(where: { $0.id == id }) { if tabs[index] != tab { tabs[index] = tab } } else { tabs.append(tab) }
            if tab.isTakenOver { asked.remove(id) } else { stopPlayer(id) }
            if tab.isPlaying || tab.isTakenOver { outputsChanged(for: id) }
        case "sound":
            guard let tab = tabs.first(where: { $0.id == id }), let text = message.data, let data = Data(base64Encoded: text) else { return }
            if players[id] == nil { startPlayer(for: tab, sampleRate: min(192_000, max(8000, message.rate ?? 48000))) }
            players[id]?.sink(data)
        case "refused":
            guard let tab = tabs.first(where: { $0.id == id }) else { return }
            asked.remove(id)
            stopPlayer(id)
            engine?.followEverything(identifier: id)
            self.message = BrowserTab.explanation(message.reason, name: tab.name)
        case "gone": remove(id)
        default: break
        }
    }

    private func closed(_ connection: Int) {
        waiting[connection] = nil
        browsers[connection] = nil
        for (id, route) in routes where route.connection == connection { remove(id) }
    }

    private func remove(_ id: String) {
        tabs.removeAll { $0.id == id }
        routes[id] = nil
        asked.remove(id)
        stopPlayer(id)
        Task { [memory] in
            try? await Task.sleep(for: memory)
            if routes[id] == nil { engine?.settingsManager.forgetTabs { $0 == id } }
        }
    }

    private func startPlayer(for tab: BrowserTab, sampleRate: Double) {
        guard let player = makePlayer(sampleRate) else { return }
        players[tab.id] = player
        if let route = routes[tab.id] { playing[tab.id] = route; link.setSink(player.sink, connection: route.connection, id: route.id) }
        // As loud as it was a moment ago, when it still came out of the browser.
        guard let engine else { return }
        let browser = engine.apps.first { $0.bundleID == tab.browserBundleID }
        let gain = browser.map { engine.getVolume(for: $0) } ?? engine.getVolumeForInactive(identifier: tab.browserBundleID)
        engine.setVolumeForInactive(identifier: tab.id, to: gain)
    }

    private func stopPlayer(_ id: String) {
        guard let player = players.removeValue(forKey: id) else { return }
        if let route = playing.removeValue(forKey: id) { link.setSink(nil, connection: route.connection, id: route.id) }
        player.stop()
    }
}

@MainActor
protocol TabSoundPlaying: AnyObject {
    var pid: pid_t { get }
    /// Takes the samples, from any thread.
    var sink: @Sendable (Data) -> Void { get }
    func stop()
}

/// The process that plays one tab, see `TabPlayer`.
@MainActor
final class TabPlayerProcess: TabSoundPlaying {
    private let process = Process()
    private let input = Pipe()
    private let queue = DispatchQueue(label: "homewide.tab-player", qos: .userInteractive)

    var pid: pid_t { process.processIdentifier }

    init?(sampleRate: Double) {
        process.executableURL = Bundle.main.executableURL
        process.arguments = [TabPlayer.argument, String(sampleRate)]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        // Without this, a player that ended would take Homewide with it.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try process.run() } catch { return nil }
    }

    var sink: @Sendable (Data) -> Void {
        let handle = input.fileHandleForWriting
        return { [queue] samples in queue.async { try? handle.write(contentsOf: samples) } }
    }

    func stop() {
        let handle = input.fileHandleForWriting
        queue.async { try? handle.close() }
    }
}

/// Finds out which browser opened a connection.
enum BrowserFinder {
    static func bundleID(forLocalPort port: UInt16) async -> String? {
        guard let data = await Subprocess.run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP@127.0.0.1:\(port)", "-sTCP:ESTABLISHED", "-Fpn"]) else { return nil }
        guard let pid = pid(in: String(decoding: data, as: UTF8.self), port: port) else { return nil }
        return await MainActor.run {
            let running = { (pid: pid_t) in NSRunningApplication(processIdentifier: pid) }
            return AudioProcessMonitor.findResponsibleApp(for: pid, runningApp: running)?.bundleIdentifier
        }
    }

    /// `lsof -Fpn` prints a process as "p123" and then its connections as "n127.0.0.1:50000->127.0.0.1:47831".
    static func pid(in output: String, port: UInt16) -> pid_t? {
        var current: pid_t?
        for line in output.split(separator: "\n") {
            if line.hasPrefix("p") { current = pid_t(line.dropFirst()) }
            if line.hasPrefix("n127.0.0.1:\(port)->") { return current }
        }
        return nil
    }
}
