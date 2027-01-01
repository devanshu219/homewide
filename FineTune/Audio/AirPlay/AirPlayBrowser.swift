// FineTune/Audio/AirPlay/AirPlayBrowser.swift
import Foundation
import Network
import Observation

/// Finds AirPlay speakers and TVs on the network while the menu is open, the same ones the Mac's Sound menu offers.
/// macOS lists them in Core Audio only once they are connected. Needs the Local Network permission, not Accessibility.
@Observable
@MainActor
final class AirPlayBrowser {

    nonisolated struct Receiver: Equatable, Sendable {
        let name: String
        let symbol: String
    }

    private(set) var receivers: [Receiver] = []
    /// macOS refused the search: Homewide is off under Privacy & Security > Local Network.
    private(set) var isDenied = false

    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var pending: Task<Void, Never>?
    private let logger = Logger(subsystem: "com.devanshu.homewide", category: "AirPlayBrowser")

    func start() {
        // Unit tests must not depend on the speakers in the house.
        guard browser == nil, ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_airplay._tcp", domain: nil), using: NWParameters())
        browser.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated { self?.stateChanged(state) }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> (name: String, txt: [String: String])? in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                guard case .bonjour(let record) = result.metadata else { return (name, [:]) }
                return (name, record.dictionary)
            }
            MainActor.assumeIsolated { self?.updateSoon(Self.receivers(from: found, thisMac: Host.current().localizedName)) }
        }
        self.browser = browser
        browser.start(queue: .main)
    }

    func stop() {
        pending?.cancel()
        browser?.cancel()
        browser = nil
    }

    /// Answers arrive one by one. The list changes once they have settled, so the rows do not jump under the pointer.
    private func updateSoon(_ found: [Receiver]) {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.update(found) }
        }
    }

    func update(_ found: [Receiver]) {
        guard found != receivers else { return }
        receivers = found
        logger.info("[AIRPLAY] \(found.count) speakers or TVs on the network")
    }

    private func stateChanged(_ state: NWBrowser.State) {
        switch state {
        case .ready: isDenied = false
        case .waiting(let error), .failed(let error):
            if case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) { isDenied = true }
            logger.warning("[AIRPLAY] Search stopped: \(error.localizedDescription)")
            if case .failed = state { stop() }
        default: break
        }
    }

    // MARK: Pure logic (unit tested)

    /// One entry per name, sorted, without this Mac. Both halves of a stereo pair announce themselves; the Sound list
    /// shows the pair once, under the name of the group.
    nonisolated static func receivers(from found: [(name: String, txt: [String: String])], thisMac: String?) -> [Receiver] {
        var seen = Set<String>()
        return found.compactMap { item -> Receiver? in
            let name = item.txt["tsid"] != nil ? item.txt["gpn"] ?? item.name : item.name
            guard !name.isEmpty, name != thisMac, seen.insert(name).inserted else { return nil }
            return Receiver(name: name, symbol: symbol(for: item.txt))
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    nonisolated static func symbol(for txt: [String: String]) -> String {
        let model = txt["model"] ?? ""
        if model.hasPrefix("AudioAccessory") { return "homepod.fill" }
        if model.hasPrefix("AppleTV") { return "appletv.fill" }
        if model.hasPrefix("Mac") || model.hasPrefix("iMac") { return "desktopcomputer" }
        // Only TVs and streaming boxes name the company that built AirPlay in.
        return txt["integrator"] != nil ? "tv" : "airplayaudio"
    }
}
