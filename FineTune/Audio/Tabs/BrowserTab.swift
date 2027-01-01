// FineTune/Audio/Tabs/BrowserTab.swift
import AppKit

/// One browser tab that plays, or played, something.
struct BrowserTab: Identifiable, Equatable {
    /// Also the tab's identifier in the audio engine, where a tab with its own speakers is an app like any other.
    let id: String
    let browserBundleID: String
    var title: String
    var site: String
    var isPlaying: Bool
    /// The page's own volume, 0 to 1.
    var volume: Double
    var isMuted: Bool
    /// Homewide plays the sound and the browser no longer does.
    var isTakenOver: Bool

    static let prefix = "homewide.tab."
    static func isTab(_ identifier: String?) -> Bool { identifier?.hasPrefix(prefix) == true }

    var name: String { title.isEmpty ? (site.isEmpty ? "Tab" : site) : title }
}

/// What the add-on sends. Every page can put anything in its title, so lengths are limited.
struct TabMessage: Decodable {
    var type: String
    var id: String
    var title: String?
    var site: String?
    var playing: Bool?
    var volume: Double?
    var muted: Bool?
    var capturing: Bool?
    var rate: Double?
    var data: String?
    var reason: String?
    /// Only while the two sides prove who they are, see `TabSecret`.
    var nonce: String?
    var proof: String?
}

extension BrowserTab {
    init?(_ message: TabMessage, id: String, browserBundleID: String) {
        guard message.type == "state" else { return nil }
        self.init(
            id: id, browserBundleID: browserBundleID,
            title: String((message.title ?? "").prefix(200)), site: String((message.site ?? "").prefix(100)),
            isPlaying: message.playing ?? false, volume: min(1, max(0, message.volume ?? 1)),
            isMuted: message.muted ?? false, isTakenOver: message.capturing ?? false
        )
    }

    /// What to tell the user when the browser cannot hand over a tab's sound.
    static func explanation(_ reason: String?, name: String) -> String {
        switch reason {
        case "click": "Click once anywhere on the page “\(name)”, then choose its speakers again."
        case "protected": "“\(name)” is copy-protected, so the browser does not hand over its sound. It plays on the browser's speakers."
        case "live": "“\(name)” is a live call or stream that the browser does not hand over. It plays on the browser's speakers."
        case "foreign": "“\(name)” plays from another website, and the browser does not hand that sound over. It plays on the browser's speakers."
        default: "“\(name)” could not get its own speakers. It plays on the browser's speakers."
        }
    }
}
