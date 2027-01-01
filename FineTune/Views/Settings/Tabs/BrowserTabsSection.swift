// FineTune/Views/Settings/Tabs/BrowserTabsSection.swift
import SafariServices
import SwiftUI

/// Turns browser tabs on and helps to add the add-on, which every browser asks the user to do.
struct BrowserTabsSection: View {
    @Bindable var settings: SettingsManager
    let tabs: BrowserTabs
    @State private var errorMessage: String?
    @State private var isCopied = false

    var body: some View {
        Section {
            Toggle(isOn: Binding(
                get: { settings.appSettings.browserTabs },
                set: { settings.appSettings.browserTabs = $0; tabs.setEnabled($0) }
            )) {
                Text("Browser tabs")
                Text("Each tab gets its own speakers, volume and playback buttons. Needs an add-on in the browser")
            }
            .toggleStyle(.switch)
            if settings.appSettings.browserTabs {
                LabeledContent {
                    Button("Show add-on") { showAddOn() }
                } label: {
                    Text("Chrome, Brave and Edge")
                    Text("1. In the browser, open the Extensions page and turn on Developer mode.\n2. Click Show add-on, then drag the folder “Homewide Tabs” onto that page.\n3. Reload the tabs that are already open.")
                }
                if BrowserAddOn.isInSafari {
                    LabeledContent {
                        Button("Open Safari settings") { openSafariSettings() }
                    } label: {
                        Text("Safari")
                        Text("Tick Homewide Tabs, allow it on every website, then reload the tabs that are already open.")
                    }
                }
                LabeledContent {
                    Button(isCopied ? "Copied" : "Copy code") { copyCode() }
                } label: {
                    Text("Pairing code")
                    Text("Paste it once into the page that Homewide Tabs opens in each browser. To see that page again, click the add-on’s icon.")
                }
                Text(status)
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
        }
    }

    private var status: String {
        let names = tabs.connectedBrowsers.map(MenuBrowserHeader.name).sorted()
        return names.isEmpty ? "No browser connected" : "Connected: \(names.formatted(.list(type: .and)))"
    }

    private func openSafariSettings() {
        SFSafariApplication.showPreferencesForExtension(withIdentifier: BrowserAddOn.safariID) { error in
            let text = error.map { "Safari could not show the add-on: \($0.localizedDescription)" }
            Task { @MainActor in errorMessage = text }
        }
    }

    private func copyCode() {
        do {
            let code = try TabSecret.load()
            NSPasteboard.general.clearContents()
            // Clipboard managers leave out what is marked like this.
            NSPasteboard.general.setString("", forType: .init("org.nspasteboard.ConcealedType"))
            isCopied = NSPasteboard.general.setString(code, forType: .string)
            errorMessage = nil
        } catch {
            errorMessage = "The pairing code could not be saved: \(error.localizedDescription)"
        }
    }

    private func showAddOn() {
        do {
            NSWorkspace.shared.activateFileViewerSelecting([try BrowserAddOn.install()])
            errorMessage = nil
        } catch {
            errorMessage = "The add-on could not be copied: \(error.localizedDescription)"
        }
    }
}

/// The add-on's files. They are copied out of the app, because an update replaces the app while the browser uses them.
enum BrowserAddOn {
    static let safariID = "com.devanshu.homewide.tabs"
    static var isInSafari: Bool {
        Bundle.main.builtInPlugInsURL.map { FileManager.default.fileExists(atPath: $0.appending(path: "HomewideTabs.appex").path) } ?? false
    }

    static let files = ["manifest.json", "background.js", "content.js", "capture.js", "pair.html", "pair.js", "tab-icon.png"]

    static func install(in folder: URL = .applicationSupportDirectory.appending(path: "Homewide")) throws -> URL {
        let target = folder.appending(path: "Homewide Tabs")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        for file in files {
            guard let source = Bundle.main.resourceURL?.appending(path: file) else { throw CocoaError(.fileNoSuchFile) }
            try Data(contentsOf: source).write(to: target.appending(path: file), options: .atomic)
        }
        return target
    }
}
