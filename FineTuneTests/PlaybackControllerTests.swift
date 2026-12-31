// FineTuneTests/PlaybackControllerTests.swift
import Foundation
import Testing
@testable import FineTune

@MainActor
@Suite("Playback buttons")
struct PlaybackControllerTests {
    @MainActor
    private final class Record {
        var now: PlaybackController.NowPlaying?
        var sent: [PlaybackController.Command] = []
        var scripts: [String] = []
        var scriptWorks = true
    }

    private func make(_ record: Record, running: Set<String> = []) -> PlaybackController {
        PlaybackController(
            read: { await MainActor.run { record.now } },
            sendCommand: { record.sent.append($0) },
            runScript: { script in await MainActor.run { record.scripts.append(script); return record.scriptWorks } },
            isRunning: { running.contains($0) }
        )
    }

    @Test("only the now-playing app has buttons, matched by its helper's parent too")
    func onlyNowPlaying() async {
        let record = Record()
        record.now = .init(app: "com.apple.WebKit.GPU", parent: "com.apple.Safari", playing: true, commands: [0, 1, 2, 4])
        let playback = make(record)
        await playback.refresh()
        #expect(playback.controls(for: "com.apple.Safari") == .init(isPlaying: true, available: [.playPause, .forward]))
        #expect(playback.controls(for: "com.google.Chrome") == nil)
        #expect(playback.controls(for: nil) == nil)
    }

    @Test("a command is dropped when another app became the now-playing one meanwhile")
    func neverControlsAnotherApp() async {
        let record = Record()
        record.now = .init(app: "com.google.Chrome", playing: true, commands: [2])
        let playback = make(record)
        await playback.refresh()
        record.now = .init(app: "org.videolan.vlc", playing: true, commands: [2])
        await playback.perform(.playPause, for: "com.google.Chrome", appName: "Chrome")
        #expect(record.sent.isEmpty && record.scripts.isEmpty)
        #expect(playback.controls(for: "com.google.Chrome") == nil)
    }

    @Test("Music and Spotify are told by name while another app is now playing, and never started")
    func scriptable() async {
        let record = Record()
        record.now = .init(app: "com.google.Chrome", playing: true, commands: [2])
        let playback = make(record, running: ["com.spotify.client"])
        await playback.refresh()
        #expect(playback.controls(for: "com.spotify.client", isAudible: true)?.isPlaying == true)
        #expect(playback.controls(for: "com.apple.Music") == nil, "Music is not running")
        await playback.perform(.back, for: "com.spotify.client", appName: "Spotify")
        #expect(record.scripts == ["tell application id \"com.spotify.client\" to previous track"])
        await playback.perform(.playPause, for: "com.apple.Music", appName: "Music")
        #expect(record.scripts.count == 1 && record.sent.isEmpty)
    }

    @Test("a refused permission says where to allow it")
    func refused() async {
        let record = Record()
        record.scriptWorks = false
        let playback = make(record, running: ["com.apple.Music"])
        await playback.perform(.playPause, for: "com.apple.Music", appName: "Music")
        #expect(playback.errorMessage?.contains("Automation") == true)
    }

    @Test("back and forward fall back to a jump where the app has no tracks")
    func commandChoice() {
        #expect(PlaybackController.command(for: .forward, supported: [4, 17]) == .next)
        #expect(PlaybackController.command(for: .forward, supported: [17]) == .skipForward)
        #expect(PlaybackController.command(for: .back, supported: [18]) == .skipBackward)
        #expect(PlaybackController.command(for: .back, supported: [2]) == nil)
        #expect(PlaybackController.command(for: .playPause, supported: [0, 1]) == .toggle)
    }

    @Test("the level bar is empty at silence and full at 0 dB")
    func levelBar() {
        #expect(MenuLevelBar.height(for: 0) == 0)
        #expect(MenuLevelBar.height(for: .nan) == 0)
        #expect(MenuLevelBar.height(for: 1) == 1)
        #expect(MenuLevelBar.height(for: 4) == 1)
        #expect(abs(MenuLevelBar.height(for: 0.0631) - 0.5) < 0.01)
    }
}
