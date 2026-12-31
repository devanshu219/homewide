// FineTune/Utilities/SupportReport.swift
import ApplicationServices
import AVFoundation
import Foundation

/// Builds the zip a user sends when something goes wrong: the app's log, its crash reports, its settings and
/// facts about the Mac. Nothing leaves the Mac until the user picks how to send the file.
nonisolated enum SupportReport {
    struct Sources {
        var logs: [URL]
        var crashFolder: URL
        var settings: URL

        static var standard: Sources {
            let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            return Sources(
                logs: AppLogFile.shared.map { [$0.url, $0.olderURL] } ?? [],
                crashFolder: library.appendingPathComponent("Logs/DiagnosticReports", isDirectory: true),
                settings: library.appendingPathComponent("Application Support/Homewide/settings.json")
            )
        }
    }

    /// Not the Desktop or Downloads: macOS would ask for permission first.
    static var folder: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Homewide/Reports", isDirectory: true)
    }

    enum Failure: Error { case zipFailed }

    /// Writes `Homewide report <date>.zip` into `folder`. `summary` is the text of the first file in it.
    static func make(summary: String, sources: Sources = .standard, in folder: URL, now: Date = Date()) throws -> URL {
        let files = FileManager.default
        AppLogFile.shared?.flush()
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
        let name = "Homewide report \(stamp.string(from: now))"
        let work = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let content = work.appendingPathComponent(name, isDirectory: true)
        try files.createDirectory(at: content, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: work) }

        try scrub(summary).write(to: content.appendingPathComponent("summary.txt"), atomically: true, encoding: .utf8)
        for source in sources.logs + [sources.settings] + crashReports(in: sources.crashFolder) {
            guard let data = try? Data(contentsOf: source) else { continue }
            try scrub(String(decoding: data, as: UTF8.self))
                .write(to: content.appendingPathComponent(source.lastPathComponent), atomically: true, encoding: .utf8)
        }

        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        let zip = folder.appendingPathComponent("\(name).zip")
        try? files.removeItem(at: zip)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--keepParent", content.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw Failure.zipFailed }
        return zip
    }

    /// The five newest crash or hang reports of this app. The executable is called Homewide.
    static func crashReports(in folder: URL, bundleID: String = Bundle.main.bundleIdentifier ?? "com.devanshu.homewide") -> [URL] {
        let found = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return Array(
            found.filter { $0.lastPathComponent.hasPrefix("Homewide") && isOurs($0, bundleID: bundleID) }
                .sorted { modified($0) > modified($1) }.prefix(5)
        )
    }

    static func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    /// The original FineTune's reports have the same file names. The bundle identifier is near the top of every kind.
    private static func isOurs(_ url: URL, bundleID: String) -> Bool {
        guard let file = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? file.close() }
        let top = (try? file.read(upToCount: 8192)) ?? Data()
        return String(decoding: top, as: UTF8.self).contains(bundleID)
    }

    /// Removes the account name from paths, the middle of Bluetooth hardware addresses, and the numbers in crash
    /// reports that identify this Mac.
    static func scrub(_ text: String, home: String = NSHomeDirectory()) -> String {
        text.replacingOccurrences(of: home, with: "~")
            .replacingOccurrences(of: home.replacingOccurrences(of: "/", with: "\\/"), with: "~")
            .replacingOccurrences(
                of: "\\b([0-9A-Fa-f]{2})([-:])(?:[0-9A-Fa-f]{2}\\2){4}([0-9A-Fa-f]{2})\\b",
                with: "$1$2xx$2$3", options: .regularExpression
            )
            .replacingOccurrences(
                of: "(\"(?:crashReporterKey|bootSessionUUID|sleepWakeUUID|deviceIdentifierForVendor)\"\\s*:\\s*\")[^\"]*",
                with: "$1removed", options: .regularExpression
            )
    }

    static var versionText: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] ?? "?") (\(info?["CFBundleVersion"] ?? "?"))"
    }

    private static func deviceLines() -> [String] {
        ((try? AudioObjectID.readDeviceList()) ?? []).map { device in
            "- \((try? device.readDeviceName()) ?? "?") | \(device.readTransportType()) | \((try? device.readDeviceUID()) ?? "?")"
        }
    }

    /// `answer` is what the user typed for "What went wrong?".
    static func systemSummary(answer: String = "", now: Date = Date()) -> String {
        func sysctl(_ key: String) -> String {
            var size = 0
            guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return "?" }
            var value = [UInt8](repeating: 0, count: size)
            guard sysctlbyname(key, &value, &size, nil, 0) == 0 else { return "?" }
            return String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
        }
        let trimmed = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        let when = now.formatted(Date.ISO8601FormatStyle(timeZone: .current))
        return """
        What went wrong: \(trimmed.isEmpty ? "(not answered)" : trimmed)
        Report made: \(when)
        Homewide \(versionText)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Mac: \(sysctl("hw.model")), \(sysctl("machdep.cpu.brand_string"))
        Language: \(Locale.preferredLanguages.first ?? "?")
        App location: \(Bundle.main.bundlePath)
        Accessibility allowed: \(AXIsProcessTrusted())
        Microphone allowed: \(AVCaptureDevice.authorizationStatus(for: .audio) == .authorized)
        Sound gaps since start: \(SoundGapLog.total)

        Audio devices:
        \(deviceLines().joined(separator: "\n"))
        """
    }
}
