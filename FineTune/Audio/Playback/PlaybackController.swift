// FineTune/Audio/Playback/PlaybackController.swift
import AppKit
import Observation

/// Back, play/pause and forward for one app.
///
/// macOS only accepts media commands for the app it calls "now playing": a command addressed to another app still
/// reaches that one (measured on macOS 27 with two test players). So an app gets buttons only while it is the now-playing
/// app. Music and Spotify are the exception, because each can be told by AppleScript.
@Observable
@MainActor
final class PlaybackController {

    enum Action: CaseIterable { case back, playPause, forward }

    /// The app macOS sends media commands to, and the commands it accepts.
    struct NowPlaying: Equatable, Decodable, Sendable {
        var app: String
        /// Safari plays through a helper process; this is Safari itself.
        var parent: String?
        var playing: Bool
        var commands: [Int]

        func belongs(to bundleID: String) -> Bool { app == bundleID || parent == bundleID }
    }

    struct Controls: Equatable {
        var isPlaying: Bool
        var available: Set<Action>
    }

    /// Numbers of the macOS media commands.
    enum Command: Int32 { case toggle = 2, next = 4, previous = 5, skipForward = 17, skipBackward = 18 }

    /// Apps that can be told individually, with the words each uses for back, play/pause and forward.
    static let scriptable: [String: [Action: String]] = [
        "com.apple.Music": [.back: "back track", .playPause: "playpause", .forward: "next track"],
        "com.spotify.client": [.back: "previous track", .playPause: "playpause", .forward: "next track"],
    ]

    private(set) var nowPlaying: NowPlaying?
    /// What Music and Spotify last announced about themselves.
    private(set) var announcedPlaying: [String: Bool] = [:]
    private(set) var errorMessage: String?

    private let read: @Sendable () async -> NowPlaying?
    private let sendCommand: (Command) -> Void
    private let runScript: @Sendable (String) async -> Bool
    private let isRunning: (String) -> Bool
    private var polling: Task<Void, Never>?
    private var observers: [NSObjectProtocol] = []

    init(
        read: @escaping @Sendable () async -> NowPlaying? = { await MediaRemote.read() },
        sendCommand: @escaping (Command) -> Void = { MediaRemote.send($0) },
        runScript: @escaping @Sendable (String) async -> Bool = { await Subprocess.osascript(["-e", $0]) != nil },
        isRunning: @escaping (String) -> Bool = { !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty }
    ) {
        self.read = read
        self.sendCommand = sendCommand
        self.runScript = runScript
        self.isRunning = isRunning
        for (name, bundleID) in [("com.apple.Music.playerInfo", "com.apple.Music"),
                                 ("com.spotify.client.PlaybackStateChanged", "com.spotify.client")] {
            observers.append(DistributedNotificationCenter.default().addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] note in
                let state = note.userInfo?["Player State"] as? String
                MainActor.assumeIsolated { self?.announcedPlaying[bundleID] = state == "Playing" }
            })
        }
    }

    isolated deinit {
        polling?.cancel()
        for observer in observers { DistributedNotificationCenter.default().removeObserver(observer) }
    }

    /// Reads what is playing while the menu is open, and not otherwise.
    func setActive(_ active: Bool) {
        polling?.cancel()
        polling = nil
        guard active else { errorMessage = nil; return }
        polling = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func refresh() async {
        let latest = await read()
        guard !Task.isCancelled else { return }
        if latest != nowPlaying { nowPlaying = latest }
    }

    /// Nil when no button could be trusted to control this app and only this app. `isAudible` stands in until Music or
    /// Spotify has announced its state.
    func controls(for bundleID: String?, isAudible: Bool = false) -> Controls? {
        guard let bundleID else { return nil }
        if let nowPlaying, nowPlaying.belongs(to: bundleID) {
            let available = Action.allCases.filter { Self.command(for: $0, supported: nowPlaying.commands) != nil }
            return available.isEmpty ? nil : Controls(isPlaying: nowPlaying.playing, available: Set(available))
        }
        guard Self.scriptable[bundleID] != nil, isRunning(bundleID) else { return nil }
        return Controls(isPlaying: announcedPlaying[bundleID] ?? isAudible, available: Set(Action.allCases))
    }

    func perform(_ action: Action, for bundleID: String, appName: String) async {
        errorMessage = nil
        // Another app may have become the now-playing one since the menu was drawn.
        nowPlaying = await read()
        if let current = nowPlaying, current.belongs(to: bundleID) {
            guard let command = Self.command(for: action, supported: current.commands) else { return }
            sendCommand(command)
            if action == .playPause { nowPlaying?.playing.toggle() }
        } else if let words = Self.scriptable[bundleID]?[action], isRunning(bundleID) {
            if await runScript("tell application id \"\(bundleID)\" to \(words)") {
                if action == .playPause { announcedPlaying[bundleID]?.toggle() }
            } else {
                errorMessage = "Allow Homewide to control \(appName) in System Settings > Privacy & Security > Automation."
            }
        }
        try? await Task.sleep(for: .milliseconds(500))
        await refresh()
    }

    /// Next and previous where the app has them, else a jump within what is playing.
    static func command(for action: Action, supported: [Int]) -> Command? {
        let wanted: [Command] = switch action {
        case .back: [.previous, .skipBackward]
        case .playPause: [.toggle]
        case .forward: [.next, .skipForward]
        }
        if action == .playPause, supported.contains(where: { (0...2).contains($0) }) { return .toggle }
        return wanted.first { supported.contains(Int($0.rawValue)) }
    }
}

// MARK: - macOS media commands

/// macOS tells only its own programs what is playing, so the question is asked through `osascript`. Sending a command
/// works from any app.
enum MediaRemote {
    private static let question = """
    ObjC.import('Foundation');
    function run() {
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      const request = $.NSClassFromString('MRNowPlayingRequest');
      const client = request.localNowPlayingPlayerPath.client;
      const commands = [], list = request.localSupportedCommands;
      for (let i = 0; i < Number(list.count); i++) {
        const c = list.objectAtIndex(i);
        if (c.isEnabled) commands.push(Number(c.command));
      }
      const parent = ObjC.unwrap(client.parentApplicationBundleIdentifier);
      return JSON.stringify({ app: ObjC.unwrap(client.bundleIdentifier), parent: parent || null, playing: !!request.localIsPlaying, commands });
    }
    """

    static func read() async -> PlaybackController.NowPlaying? {
        guard let data = await Subprocess.osascript(["-l", "JavaScript", "-e", question]) else { return nil }
        return try? JSONDecoder().decode(PlaybackController.NowPlaying.self, from: data)
    }

    private typealias SendCommand = @convention(c) (Int32, CFDictionary?) -> Bool
    private static let sendFunction: SendCommand? = {
        guard let library = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
              let symbol = dlsym(library, "MRMediaRemoteSendCommand") else { return nil }
        return unsafeBitCast(symbol, to: SendCommand.self)
    }()

    static func send(_ command: PlaybackController.Command) {
        let isSkip = command == .skipForward || command == .skipBackward
        _ = sendFunction?(command.rawValue, isSkip ? ["kMRMediaRemoteOptionSkipInterval": 15] as CFDictionary : nil)
    }
}

enum Subprocess {
    /// The output of `osascript`, or nil when it failed.
    static func osascript(_ arguments: [String]) async -> Data? { await run("/usr/bin/osascript", arguments) }

    /// What a command prints, or nil when it failed.
    static func run(_ path: String, _ arguments: [String]) async -> Data? {
        await withCheckedContinuation { continuation in
            let process = Process(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { done in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: done.terminationStatus == 0 ? data : nil)
            }
            do { try process.run() } catch { process.terminationHandler = nil; continuation.resume(returning: nil) }
        }
    }
}
