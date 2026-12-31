// FineTune/Views/Settings/Components/AboutLinkChip.swift
import AppKit
import SwiftUI

/// Capsule link button used on the About tab (glass on macOS 26+, bordered below).
///
/// - Default: icon swaps to the filled `hoverIcon` in `hoverColor` on hover.
/// - `isPrimary`: icon is always filled in `hoverColor`.
@MainActor
struct AboutLinkChip: View {
    let label: String
    let icon: String
    let hoverIcon: String
    let hoverColor: Color
    let url: URL
    var isPrimary: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false

    private var resolvedIcon: String {
        isPrimary || isHovered ? hoverIcon : icon
    }

    private var resolvedIconColor: Color {
        isPrimary || isHovered ? hoverColor : Color.secondary
    }

    var body: some View {
        Button {
            NSWorkspace.shared.open(url)
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: resolvedIcon)
                    .imageScale(.medium)
                    .foregroundStyle(resolvedIconColor)
                    .contentTransition(.symbolEffect(.replace))
                Text(label)
                    .font(.callout)
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, DesignTokens.Spacing.xxs)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .controlSize(.regular)
        .onHover { hovering in
            withAnimation(reduceMotion ? nil : DesignTokens.Animation.hover) {
                isHovered = hovering
            }
        }
        .accessibilityLabel(label)
    }
}

// MARK: - Previews

#Preview("About Link Chip") {
    HStack(spacing: 8) {
        AboutLinkChip(
            label: "Donate",
            icon: "heart.fill",
            hoverIcon: "heart.fill",
            hoverColor: .pink,
            url: DesignTokens.Links.support,
            isPrimary: true
        )
        AboutLinkChip(
            label: "Star on GitHub",
            icon: "star",
            hoverIcon: "star.fill",
            hoverColor: .yellow,
            url: DesignTokens.Links.original
        )
    }
    .padding(24)
    .frame(width: 520, height: 80)
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}
