// FineTune/Audio/AirPlay/AirPlayConnector.swift
import Foundation
import Observation

/// Keeps track of the user's AirPlay speakers and reconnects one on request.
///
/// macOS removes the AirPlay output from every app's device list as soon as the system output moves away from it.
/// This remembers the speaker names (read from System Settings > Sound) and selects one again through
/// `SoundSettingsAirPlay`, so a HomePod is one click away even when it is not in the list.
@Observable
@MainActor
final class AirPlayConnector {

    enum Phase: Equatable {
        case idle
        case scanning
        case connecting(String)
        case failed(String)
    }

    private(set) var phase: Phase = .idle
    /// The speaker the last failed attempt was for, so its message is shown on its own row.
    private(set) var failedSpeaker: String?

    /// What is on the network right now. Searches only while the menu is open.
    let browser = AirPlayBrowser()

    private let settings: SettingsManager
    private let isConnected: () -> Bool
    /// Changes with every AirPlay connection, so moving from one speaker to another is noticed. nil when none is connected.
    private let session: () -> String?
    private let logger = Logger(subsystem: "com.devanshu.homewide", category: "AirPlayConnector")
    private let listSpeakers: () async -> Result<[String], SoundSettingsAirPlay.Failure>
    private let connectSpeaker: (String) async -> Result<Void, SoundSettingsAirPlay.Failure>
    private let requestTrust: () -> Void
    private let connectTimeout: Duration
    /// Called with the speaker name whenever a connection to it succeeded.
    var onConnected: ((String) -> Void)?

    init(
        settings: SettingsManager,
        isConnected: @escaping () -> Bool,
        session: @escaping () -> String? = { nil },
        listSpeakers: @escaping () async -> Result<[String], SoundSettingsAirPlay.Failure> = { await SoundSettingsAirPlay.listSpeakers() },
        connectSpeaker: @escaping (String) async -> Result<Void, SoundSettingsAirPlay.Failure> = { await SoundSettingsAirPlay.connect(name: $0) },
        requestTrust: @escaping () -> Void = { SoundSettingsAirPlay.requestTrust() },
        connectTimeout: Duration = .seconds(20)
    ) {
        self.settings = settings
        self.isConnected = isConnected
        self.session = session
        self.listSpeakers = listSpeakers
        self.connectSpeaker = connectSpeaker
        self.requestTrust = requestTrust
        self.connectTimeout = connectTimeout
    }

    /// The speakers on the network, else those read from System Settings, plus the one connected last.
    var knownSpeakers: [String] {
        let found = browser.receivers.map(\.name)
        let known = found.isEmpty ? settings.appSettings.knownAirPlaySpeakers : found
        if let last = settings.appSettings.lastAirPlaySpeaker, !known.contains(last) { return [last] + known }
        return known
    }

    /// The speaker used last, else the first one found.
    var preferredSpeaker: String? { settings.appSettings.lastAirPlaySpeaker ?? knownSpeakers.first }

    func symbol(for speaker: String) -> String {
        browser.receivers.first { $0.name == speaker }?.symbol ?? "homepod.fill"
    }

    var isBusy: Bool {
        switch phase {
        case .scanning, .connecting: return true
        case .idle, .failed: return false
        }
    }

    var errorMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    /// Reads the speaker names from System Settings and remembers them.
    func refreshSpeakers() async {
        guard !isBusy else { return }
        phase = .scanning
        failedSpeaker = nil
        switch await listSpeakers() {
        case .success(let names):
            if !names.isEmpty { remember(names) }
            phase = names.isEmpty ? .failed("No AirPlay speakers found. Is it on and on the same Wi-Fi? Echo and Google speakers connect over Bluetooth.") : .idle
        case .failure(let failure):
            if failure == .notTrusted { requestTrust() }
            phase = .failed(Self.message(for: failure, speaker: nil))
        }
    }

    /// Connects `name`, or the preferred speaker. Resolves once the AirPlay output exists or the attempt failed.
    /// `asksForAccess` is false for a reconnect the user did not ask for: that must not open a permission question.
    func connect(_ name: String? = nil, asksForAccess: Bool = true) async {
        guard !isBusy else { return }
        guard let speaker = name ?? preferredSpeaker else {
            await refreshSpeakers()
            return
        }
        phase = .connecting(speaker)
        failedSpeaker = speaker
        let before = session()
        logger.info("[AIRPLAY] Connecting \(speaker)")
        switch await connectSpeaker(speaker) {
        case .failure(let failure):
            logger.warning("[AIRPLAY] \(speaker) not connected: \(String(describing: failure), privacy: .public)")
            if failure == .notTrusted, asksForAccess { requestTrust() }
            phase = .failed(Self.message(for: failure, speaker: speaker))
        case .success:
            if await waitUntilConnected(replacing: before) {
                logger.info("[AIRPLAY] \(speaker) connected")
                var appSettings = settings.appSettings
                appSettings.lastAirPlaySpeaker = speaker
                settings.appSettings = appSettings
                phase = .idle
                onConnected?(speaker)
            } else {
                logger.warning("[AIRPLAY] \(speaker) was selected but no output appeared")
                phase = .failed("\(speaker) did not connect. Check that it is on. A TV may show a code to type on the Mac.")
            }
        }
    }

    func clearError() {
        if case .failed = phase { phase = .idle }
    }

    // MARK: Private

    private func remember(_ names: [String]) {
        var appSettings = settings.appSettings
        guard appSettings.knownAirPlaySpeakers != names else { return }
        appSettings.knownAirPlaySpeakers = names
        settings.appSettings = appSettings
    }

    private func waitUntilConnected(replacing before: String?) async -> Bool {
        func isNew() -> Bool { isConnected() && (before == nil || session() != before) }
        let deadline = ContinuousClock.now + connectTimeout
        while ContinuousClock.now < deadline {
            if isNew() { return true }
            try? await Task.sleep(for: .milliseconds(300))
        }
        return isNew()
    }

    static func message(for failure: SoundSettingsAirPlay.Failure, speaker: String?) -> String {
        switch failure {
        case .notTrusted:
            return "Allow Homewide in System Settings > Privacy & Security > Accessibility, then try again."
        case .settingsUnavailable:
            return "Could not open System Settings > Sound. Try again in a moment."
        case .speakerNotListed(let name):
            return "\(name) is not available right now. Is it on and on the same Wi-Fi?"
        case .selectionFailed:
            return "Could not select \(speaker ?? "the speaker") in System Settings > Sound."
        }
    }
}
