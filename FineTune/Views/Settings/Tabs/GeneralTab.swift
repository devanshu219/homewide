// FineTune/Views/Settings/Tabs/GeneralTab.swift
import SwiftUI

@MainActor
struct GeneralTab: View {
    @Bindable var settings: SettingsManager
    let audioEngine: AudioEngine
    @ObservedObject var updateManager: UpdateManager
    let onResetAll: () -> Void

    @State private var showResetConfirmation = false

    var body: some View {
        Form {
            startSection
            BrowserTabsSection(settings: settings, tabs: audioEngine.browserTabs)
            updateSection
            appearanceSection
            dataSection
        }
        .formStyle(.grouped)
        .confirmationDialog(
            "Reset all settings?",
            isPresented: $showResetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Reset", role: .destructive) { onResetAll() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This cannot be undone.")
        }
    }

    // MARK: - Every day

    private var startSection: some View {
        Section {
            Toggle("Open at login", isOn: $settings.appSettings.launchAtLogin)
            Toggle("Show level bars", isOn: $settings.appSettings.showLevelBars)
            Toggle(isOn: Binding(get: { settings.appSettings.alignAirPlayOutputs }, set: { audioEngine.setAlignAirPlayOutputs($0) })) {
                Text("Keep speakers in sync")
                Text("Delays the faster speakers so that everything plays at the same moment")
            }
            Toggle(isOn: $settings.appSettings.showDeviceDisconnectAlerts) {
                Text("Tell me when a speaker disconnects")
            }
            LabeledContent("Equalizer") {
                Button("Open…") { SettingsNavigation.shared.section = .equalizer }
            }
        }
        .toggleStyle(.switch)
    }

    // MARK: - Updates and reports

    private var updateSection: some View {
        Section {
            Toggle(isOn: $updateManager.automaticallyChecksForUpdates) {
                Text("Update automatically")
                Text("Looks for a new version once a day and asks before installing it")
            }
            .toggleStyle(.switch)
            LabeledContent {
                Button("Check now") { updateManager.checkForUpdates() }.disabled(!updateManager.canCheckForUpdates)
            } label: {
                Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?")")
                Text(updateManager.lastUpdateCheckDate.map { "Last checked \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "Not checked yet")
            }
            LabeledContent("Something went wrong?") {
                Button("Report…") { SettingsNavigation.shared.section = .report }
            }
        }
    }

    // MARK: - Look

    private var appearanceSection: some View {
        SettingsSection("Look") {
            SettingsRow("Theme") { ThemeTilePicker(selection: $settings.appSettings.appearance) }
            SettingsRow("Menu bar icon") { IconStyleSegmentedControl(selection: $settings.appSettings.menuBarIconStyle) }
            SettingsRow("Menu size") { PopupSizeTilePicker(selection: $settings.appSettings.popupSize) }
        }
    }

    // MARK: - Data

    private var dataSection: some View {
        SettingsSection("Data") {
            SettingsRow(
                "Reset All Settings",
                description: "Clear all volumes, EQ, and device routings"
            ) {
                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Text("Reset")
                }
                .buttonStyle(.bordered)
                .tint(.red)
                .controlSize(.regular)
            }
        }
    }
}
