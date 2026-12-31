// FineTune/Utilities/CrashNotice.swift
import Foundation
import Observation

/// Tells the popup that the app crashed since the user last saw it, so it can offer a problem report.
@Observable
@MainActor
final class CrashNotice {
    static let shared = CrashNotice()
    private static let seenKey = "crashNoticeSeen"

    private(set) var isShowing = false
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults

    init(folder: URL = SupportReport.Sources.standard.crashFolder, defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
    }

    /// Crashes from before the first launch are not this version's.
    func start(now: Date = Date()) {
        if defaults.object(forKey: Self.seenKey) == nil { defaults.set(now, forKey: Self.seenKey) }
    }

    /// Cheap enough for every time the popup opens. macOS can take a few seconds to write a crash report, so
    /// looking only at launch would miss it.
    func refresh() {
        guard let seen = defaults.object(forKey: Self.seenKey) as? Date else { return }
        let crashed = SupportReport.crashReports(in: folder).contains {
            $0.pathExtension == "ips" && SupportReport.modified($0) > seen
        }
        if crashed != isShowing { isShowing = crashed }
    }

    func dismiss(now: Date = Date()) {
        defaults.set(now, forKey: Self.seenKey)
        isShowing = false
    }
}
