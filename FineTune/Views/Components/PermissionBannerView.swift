// FineTune/Views/Components/PermissionBannerView.swift
import SwiftUI

struct PermissionBannerView: View {
    let permission: AudioRecordingPermission

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(DesignTokens.Colors.warningTint)

            Text("Homewide cannot change any sound yet")
                .font(.body.weight(.semibold))
                .foregroundStyle(.primary)

            Group {
                if permission.status == .denied {
                    Text("Turn on Homewide in System Settings > Privacy & Security > Screen & System Audio Recording, in the list System Audio Recording Only. Then quit Homewide and open it again.")
                } else {
                    Text("macOS will ask to allow system audio recording. The sound is not saved.")
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)

            actionButton
        }
        .frame(maxWidth: .infinity)
        .padding(DesignTokens.Spacing.md)
        .cardBackground()
        .padding(.vertical, DesignTokens.Spacing.sm)
    }

    @ViewBuilder
    private var actionButton: some View {
        if permission.status == .denied {
            Button("Open System Settings") {
                openSystemAudioSettings()
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
            .controlSize(.small)
        } else {
            Button("Grant Access") {
                permission.request()
            }
            .buttonStyle(.borderedProminent)
            .tint(.accentColor)
            .controlSize(.small)
        }
    }

    private func openSystemAudioSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }
}
