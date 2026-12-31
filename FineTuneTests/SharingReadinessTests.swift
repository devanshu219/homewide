// FineTuneTests/SharingReadinessTests.swift
// What another person's Mac depends on: the log file, the problem report, our own update feed, other languages,
// newly connected headphones and measuring a new AirPlay connection.
import Foundation
import AppKit
import Testing
@testable import FineTune

@Suite("Ready to share")
@MainActor
struct SharingReadinessTests {
    private func makeFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Log file

    @Test("Unmarked text stays out of the macOS log but is in the app's own log")
    func logPrivacy() {
        let name = "Kitchen"
        let text: LogText = "device \(name) \(name, privacy: .public) \(3) \(1.2345, format: .fixed(precision: 2))"
        #expect(text.full == "device Kitchen Kitchen 3 1.23")
        #expect(text.redacted == "device <private> Kitchen 3 1.23")
    }

    @Test("The log keeps the newest lines and never grows past two files")
    func logRotates() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let log = AppLogFile(directory: folder, maxBytes: 1000)
        for i in 0..<100 { log.append("line \(i)") }
        log.flush()
        #expect(try String(contentsOf: log.url, encoding: .utf8).contains("line 99"))
        #expect(try Data(contentsOf: log.url).count <= 1000)
        #expect(try Data(contentsOf: log.olderURL).count <= 1000)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).count == 2)
    }

    @Test("Logging goes on after the log folder was deleted")
    func logSurvivesDeletedFolder() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let first = AppLogFile(directory: folder.appendingPathComponent("a/b"))
        first.append("hello")
        first.flush()
        #expect(try String(contentsOf: first.url, encoding: .utf8).hasSuffix("hello\n"))
    }

    // MARK: Problem report

    @Test("The report holds the log, settings and this app's crash reports, without the account name")
    func reportContents() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let home = NSHomeDirectory()
        let log = folder.appendingPathComponent("Homewide.log")
        try "opened \(home)/x for AA-BB-CC-DD-EE-02".write(to: log, atomically: true, encoding: .utf8)
        let settings = folder.appendingPathComponent("settings.json")
        try "{}".write(to: settings, atomically: true, encoding: .utf8)
        let crashes = folder.appendingPathComponent("crashes")
        try FileManager.default.createDirectory(at: crashes, withIntermediateDirectories: true)
        for name in ["Homewide-1.ips", "Safari-1.ips"] {
            try "{\"bundleID\":\"\(Bundle.main.bundleIdentifier ?? "com.devanshu.homewide")\"}".write(to: crashes.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let zip = try SupportReport.make(
            summary: "summary", sources: .init(logs: [log], crashFolder: crashes, settings: settings),
            in: folder.appendingPathComponent("out")
        )
        let unpacked = folder.appendingPathComponent("unpacked")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, unpacked.path]
        try ditto.run()
        ditto.waitUntilExit()
        let inner = unpacked.appendingPathComponent(zip.deletingPathExtension().lastPathComponent)
        let names = try FileManager.default.contentsOfDirectory(atPath: inner.path).sorted()
        #expect(names == ["Homewide-1.ips", "Homewide.log", "settings.json", "summary.txt"])
        #expect(try String(contentsOf: inner.appendingPathComponent("Homewide.log"), encoding: .utf8) == "opened ~/x for AA-xx-02")
    }

    // MARK: Updates and licence

    @Test("The app icon is Homewide's blue speaker, not the original's black record")
    func ownIcon() throws {
        let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
        let bitmap = try #require(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100, bitsPerSample: 8, samplesPerPixel: 4,
                                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        icon.draw(in: NSRect(x: 0, y: 0, width: 100, height: 100))
        NSGraphicsContext.restoreGraphicsState()
        let edge = try #require(bitmap.colorAt(x: 18, y: 50))
        #expect(edge.blueComponent > 0.6 && edge.redComponent < 0.5)
    }

    @Test("Updates come from our own signed feed, never from the original FineTune")
    func ownFeed() throws {
        let info = try #require(Bundle.main.infoDictionary)
        let feed = try #require(info["SUFeedURL"] as? String)
        #expect(feed.hasPrefix("https://devanshu219.github.io/"))
        #expect(!feed.contains("ronitsingh10"))
        #expect(Data(base64Encoded: info["SUPublicEDKey"] as? String ?? "")?.count == 32)
    }

    @Test("The licence and the notices of other software ship inside the app")
    func licences() throws {
        let licence = try #require(Bundle.main.url(forResource: "LICENSE", withExtension: "txt"))
        #expect(try String(contentsOf: licence, encoding: .utf8).contains("GNU GENERAL PUBLIC LICENSE"))
        let notices = try String(contentsOf: #require(Bundle.main.url(forResource: "THIRD-PARTY", withExtension: "txt")), encoding: .utf8)
        for name in ["Sparkle", "KeyboardShortcuts", "FluidMenuBarExtra"] { #expect(notices.contains(name)) }
    }

    // MARK: Other Macs

    @Test("AirPlay and built-in rows are found in other system languages")
    func otherLanguages() {
        #expect(SoundSettingsAirPlay.isAirPlay(.init(name: "x", type: "隔空播放")))
        #expect(SoundSettingsAirPlay.isAirPlay(.init(name: "x", type: "AirPlay")))
        #expect(SoundSettingsAirPlay.isBuiltIn(.init(name: "x", type: "Integriert")))
        #expect(!SoundSettingsAirPlay.isAirPlay(.init(name: "x", type: "Bluetooth")))
    }

    @Test("A missing system file still leaves the English names")
    func languageFallback() {
        #expect(SoundSettingsAirPlay.typeNames(for: ["no-such-key"], fallback: ["Built-in"]) == ["built-in"])
    }

    @Test("New Bluetooth headphones rank above the Mac's speakers, known ones keep their place")
    func newHeadphones() {
        let settings = SettingsManager(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        for uid in ["usb", "BuiltInSpeakerDevice", "old-headphones"] { settings.ensureDeviceInPriority(uid) }
        settings.ensureDeviceInPriority("new-headphones", aboveBuiltIn: true)
        settings.ensureDeviceInPriority("old-headphones", aboveBuiltIn: true)
        #expect(settings.devicePriorityOrder == ["usb", "new-headphones", "BuiltInSpeakerDevice", "old-headphones"])
    }

    @Test("A new connection is measured once, never headphones, and not when switched off")
    func measureOnce() {
        func should(_ correction: Int? = nil, enabled: Bool = true, tried: Set<String> = [], headphones: Bool = false) -> Bool {
            AudioEngine.shouldMeasure(uid: "b", enabled: enabled, correction: correction, tried: tried, isHeadphones: headphones)
        }
        #expect(should() && should(tried: ["a"]))
        #expect(!should(enabled: false) && !should(40) && !should(tried: ["b"]) && !should(headphones: true))
        #expect(BluetoothDeviceMonitor.address(ofOutput: "AA-BB-CC-DD-EE-03:output") == "aa-bb-cc-dd-ee-03")
        #expect(BluetoothDeviceMonitor.isWorn(minorClass: 6) && !BluetoothDeviceMonitor.isWorn(minorClass: 5))
    }

    @Test("The answer, the version and the Mac are at the top of the report")
    func reportAnswer() {
        let lines = SupportReport.systemSummary(answer: "  No sound on the TV \n").components(separatedBy: "\n")
        #expect(lines[0] == "What went wrong: No sound on the TV")
        #expect(lines[1].hasPrefix("Report made: 20"))
        #expect(lines[2].hasPrefix("Homewide "))
        #expect(lines[3].hasPrefix("macOS: "))
        #expect(lines[4].hasPrefix("Mac: "))
        #expect(SupportReport.systemSummary().hasPrefix("What went wrong: (not answered)"))
    }

    @Test("Numbers that identify this Mac are taken out of crash reports")
    func reportIdentifiers() {
        let text = #"{"crashReporterKey" : "9A1B", "bootSessionUUID":"77-88", "bug_type":"309"}"#
        #expect(SupportReport.scrub(text) == #"{"crashReporterKey" : "removed", "bootSessionUUID":"removed", "bug_type":"309"}"#)
    }

    @Test("A crash is offered once; the original FineTune's crashes and old ones never")
    func crashNotice() throws {
        let folder = try makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let suite = "CrashNotice-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notice = CrashNotice(folder: folder, defaults: defaults)
        func crash(_ name: String, _ bundleID: String, at date: Date) throws {
            let url = folder.appendingPathComponent(name)
            try "{\"bundleID\":\"\(bundleID)\"}".write(to: url, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let ours = Bundle.main.bundleIdentifier ?? "com.devanshu.homewide"
        let start = Date()
        try crash("Homewide-old.ips", ours, at: start.addingTimeInterval(-60))
        notice.start(now: start)
        notice.refresh()
        #expect(!notice.isShowing)
        try crash("Homewide-original.ips", "com.other.app", at: start.addingTimeInterval(60))
        notice.refresh()
        #expect(!notice.isShowing)
        try crash("Homewide-new.ips", ours, at: start.addingTimeInterval(60))
        notice.start(now: start.addingTimeInterval(90)) // the next launch keeps the first date
        notice.refresh()
        #expect(notice.isShowing)
        notice.dismiss(now: start.addingTimeInterval(120))
        notice.refresh()
        #expect(!notice.isShowing)
    }

    // MARK: Memory

    @Test("The alert volume is read the way macOS stores it", arguments: [
        (nil, 1.0), (0.0, 0.0), (0.7788008, 0.75), (0.6065307, 0.5), (0.4723665, 0.25), (0.4065697, 0.1), (1.0, 1.0),
    ] as [(Double?, Double)])
    func alertVolume(stored: Double?, expected: Double) {
        #expect(abs(Double(DeviceVolumeMonitor.alertVolume(fromStored: stored)) - expected) < 0.001)
    }

    @Test("The headphone list is not in memory until a search panel opens, and leaves with the last one")
    func catalogLifetime() async throws {
        let manager = AutoEQProfileManager()
        #expect(manager.catalogEntries.isEmpty)
        manager.openCatalog()
        manager.openCatalog()
        #expect(manager.catalogState == .loading)
        manager.closeCatalog()
        #expect(manager.catalogState != .idle)
        manager.closeCatalog()
        #expect(manager.catalogState == .idle)
        try await Task.sleep(for: .milliseconds(600))
        #expect(manager.catalogEntries.isEmpty)
        #expect(manager.search(query: "a").totalCount == 0)
    }
}
