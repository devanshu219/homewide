// FineTune/Views/Settings/Tabs/AboutTab.swift
import AppKit
import SwiftUI

@MainActor
struct AboutTab: View {
    private var versionShort: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
    }

    private var yearText: String {
        let startYear = 2026
        let currentYear = Calendar.current.component(.year, from: .now)
        return startYear == currentYear ? "\(startYear)" : "\(startYear)-\(currentYear)"
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage ?? NSImage())
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)

                Text("Homewide")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.primary)

                Text("Version \(versionShort) (\(buildNumber))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)

                Text("A modified version of FineTune 1.9.0 by Ronit Singh")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            NativeGlassContainer(spacing: DesignTokens.Spacing.sm) {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    AboutLinkChip(
                        label: "Donate to FineTune",
                        icon: "heart.fill",
                        hoverIcon: "heart.fill",
                        hoverColor: .pink,
                        url: DesignTokens.Links.support,
                        isPrimary: true
                    )
                    AboutLinkChip(
                        label: "Original FineTune",
                        icon: "star",
                        hoverIcon: "star.fill",
                        hoverColor: .yellow,
                        url: DesignTokens.Links.original
                    )
                    AboutLinkChip(
                        label: "Source code",
                        icon: "chevron.left.forwardslash.chevron.right",
                        hoverIcon: "chevron.left.forwardslash.chevron.right",
                        hoverColor: .blue,
                        url: DesignTokens.Links.source
                    )
                }
            }

            footer
                .padding(.top, 16)
                .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Opens a text file that ships inside the app.
    @ViewBuilder
    private func documentLink(_ title: String, file: String) -> some View {
        if let url = Bundle.main.url(forResource: file, withExtension: "txt") {
            Button(title) { NSWorkspace.shared.open(url) }
                .buttonStyle(.link)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            documentLink("Licence: GPL-3.0", file: "LICENSE")
            Text("·")
            documentLink("Other software used", file: "THIRD-PARTY")
            Text("·")
            Text("© \(yearText) Ronit Singh and contributors. No warranty")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
