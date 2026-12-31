// FineTune/Utilities/AppLog.swift
import Foundation
import os

/// Text of one log line. Mirrors the interpolation options of `os.Logger` that this app uses, and keeps two versions:
/// `full` for the app's own log file, `redacted` for the macOS log, where unmarked text stays private as before.
nonisolated struct LogText: ExpressibleByStringInterpolation, Sendable {
    enum Privacy { case `public`, `private` }
    enum Format { case fixed(precision: Int) }

    private(set) var full: String
    private(set) var redacted: String

    init(stringLiteral value: String) { full = value; redacted = value }
    init(stringInterpolation: Interpolation) { full = stringInterpolation.full; redacted = stringInterpolation.redacted }

    struct Interpolation: StringInterpolationProtocol {
        var full = ""
        var redacted = ""

        init(literalCapacity: Int, interpolationCount: Int) { full.reserveCapacity(literalCapacity) }

        mutating func appendLiteral(_ literal: String) { full += literal; redacted += literal }

        mutating func appendInterpolation<T>(_ value: @autoclosure () -> T, privacy: Privacy? = nil) {
            let value = value()
            let text = String(describing: value)
            full += text
            let isScalar = value is any BinaryInteger || value is any BinaryFloatingPoint || value is Bool
            redacted += privacy == .public || (privacy == nil && isScalar) ? text : "<private>"
        }

        mutating func appendInterpolation<T: BinaryFloatingPoint & CVarArg>(_ value: @autoclosure () -> T, format: Format) {
            guard case .fixed(let precision) = format else { return }
            appendLiteral(String(format: "%.\(precision)f", value()))
        }
    }
}

/// Stands in for `os.Logger` in the whole app: every message goes to the macOS log and to the app's own log file.
/// macOS drops info and debug messages within hours, so a problem reported a day later left nothing to read.
/// Never call it on the audio thread: it allocates.
nonisolated struct Logger: Sendable {
    private let system: os.Logger
    private let category: String

    init(subsystem: String, category: String) {
        system = os.Logger(subsystem: subsystem, category: category)
        self.category = category
    }

    func debug(_ message: LogText) { log(message, .debug, "debug") }
    func info(_ message: LogText) { log(message, .info, "info") }
    func warning(_ message: LogText) { log(message, .error, "WARNING") }
    func error(_ message: LogText) { log(message, .error, "ERROR") }

    private func log(_ message: LogText, _ type: OSLogType, _ label: String) {
        system.log(level: type, "\(message.redacted, privacy: .public)")
        AppLogFile.shared?.append("\(label) [\(category)] \(message.full)")
    }
}

/// `~/Library/Logs/Homewide/Homewide.log`, plus one older file. At most about 4 MB together.
nonisolated final class AppLogFile: @unchecked Sendable {
    /// nil in unit tests, so they do not write into the user's log.
    static let shared: AppLogFile? = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil
        ? AppLogFile(directory: FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Homewide", isDirectory: true))
        : nil

    let url: URL
    let olderURL: URL
    private let maxBytes: UInt64
    /// Everything below is only touched on this queue.
    private let queue = DispatchQueue(label: "Homewide.log", qos: .utility)
    private var handle: FileHandle?
    private var size: UInt64 = 0
    private let timestamp: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    init(directory: URL, maxBytes: UInt64 = 2_000_000) {
        url = directory.appendingPathComponent("Homewide.log")
        olderURL = directory.appendingPathComponent("Homewide.older.log")
        self.maxBytes = maxBytes
    }

    func append(_ line: String) {
        let now = Date()
        queue.async { [self] in
            let data = Data("\(timestamp.string(from: now)) \(line)\n".utf8)
            if handle != nil, size + UInt64(data.count) > maxBytes { rotate() }
            if handle == nil { open() }
            guard let handle else { return }
            do {
                try handle.write(contentsOf: data)
                size += UInt64(data.count)
            } catch {
                // The disk may be full or the folder deleted: start over with the next line.
                try? handle.close()
                self.handle = nil
            }
        }
    }

    /// Returns once every line appended so far is in the file.
    func flush() { queue.sync {} }

    private func open() {
        let files = FileManager.default
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !files.fileExists(atPath: url.path) { files.createFile(atPath: url.path, contents: nil) }
        handle = try? FileHandle(forWritingTo: url)
        size = (try? handle?.seekToEnd()) ?? 0
    }

    private func rotate() {
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: olderURL)
        try? FileManager.default.moveItem(at: url, to: olderURL)
    }
}
