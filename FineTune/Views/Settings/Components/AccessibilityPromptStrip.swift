// FineTune/Views/Settings/Components/AccessibilityPromptStrip.swift
import SwiftUI

/// Inline strip prompting the user to grant Accessibility trust so the
/// media-key tap can be installed. Lifted out of the previous
/// `MediaKeyControlRow` so it can compose cleanly inside a `SettingsCard`.
///
/// Renders two states: untrusted (Grant button) and post-grant flourish
/// (animated checkmark + "Granted" pill). The flourish duration is owned
/// here because the parent only knows about the trust flag, not the
/// transient celebration window.
@MainActor
struct AccessibilityPromptStrip: View {
    @Bindable var accessibility: AccessibilityPermissionService

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showingGrantedFlourish = false
    @State private var flourishTask: Task<Void, Never>?

    private static let flourishDuration: Duration = .milliseconds(1200)

    var body: some View {
        LabeledContent {
            if showingGrantedFlourish {
                grantedPill
            } else {
                Button("Grant") { accessibility.requestAccess() }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentColor)
                    .controlSize(.regular)
                    .accessibilityHint("Registers Homewide in the Accessibility list and opens System Settings.")
            }
        } label: {
            Label {
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: showingGrantedFlourish ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .symbolRenderingMode(.monochrome)
                    .foregroundStyle(iconColor)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .animation(
            reduceMotion ? .linear(duration: 0.15) : DesignTokens.Animation.toggle,
            value: showingGrantedFlourish
        )
        .onChange(of: accessibility.isTrustedCached) { oldValue, newValue in
            if !oldValue, newValue { triggerGrantedFlourish() }
        }
    }

    @ViewBuilder
    private var grantedPill: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Circle()
                .fill(DesignTokens.Colors.vuGreen)
                .frame(width: 6, height: 6)
            Text("Granted")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Capsule().fill(DesignTokens.Colors.controlTrack))
    }

    private var iconColor: Color {
        showingGrantedFlourish ? DesignTokens.Colors.vuGreen : DesignTokens.Colors.warningTint
    }

    private var message: String {
        showingGrantedFlourish
            ? "Access granted — volume keys now control Homewide."
            : "Homewide needs Accessibility to intercept F10 / F11 / F12."
    }

    private func triggerGrantedFlourish() {
        flourishTask?.cancel()
        showingGrantedFlourish = true
        flourishTask = Task { @MainActor in
            try? await Task.sleep(for: Self.flourishDuration)
            guard !Task.isCancelled else { return }
            showingGrantedFlourish = false
        }
    }
}
