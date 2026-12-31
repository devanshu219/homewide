// FineTune/Views/Settings/Tabs/ReportTab.swift
import SwiftUI

/// Makes one file that holds what is needed to find a problem. Nothing is sent until the user shares it.
@MainActor
struct ReportTab: View {
    @State private var answer = ""
    @State private var report: URL?
    @State private var isMakingReport = false
    @State private var failed = false

    var body: some View {
        Form {
            SettingsSection("What went wrong?") {
                TextField(
                    "What went wrong?", text: $answer,
                    prompt: Text("For example: the sound stopped when I connected my headphones").foregroundStyle(.tertiary), axis: .vertical
                )
                .labelsHidden()
                .lineLimit(3...6)
                .accessibilityLabel("What went wrong?")
            }
            SettingsSection("Report") {
                SettingsRow(
                    report == nil ? "Make a report" : "Report ready",
                    description: failed
                        ? "The report could not be made. Try again"
                        : "One file with your answer, the app's log, crash reports and settings. It includes the names of your apps and speakers. Nothing is sent until you share it"
                ) {
                    if let report {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([report]) }
                            ShareLink("Share", item: report)
                        }
                        .buttonStyle(.bordered)
                    } else {
                        Button("Make report") { Task { await makeReport() } }
                            .buttonStyle(.bordered)
                            .disabled(isMakingReport)
                    }
                }
            }
        }
        .formStyle(.grouped)
        // A report made earlier would miss a changed answer and what happened since.
        .onChange(of: answer) { report = nil }
        .onDisappear { report = nil }
    }

    private func makeReport() async {
        isMakingReport = true
        defer { isMakingReport = false }
        let answer = answer
        let made = try? await Task.detached(priority: .userInitiated) {
            try SupportReport.make(summary: SupportReport.systemSummary(answer: answer), in: SupportReport.folder)
        }.value
        failed = made == nil
        guard let made else { return }
        report = made
        CrashNotice.shared.dismiss()
    }
}
