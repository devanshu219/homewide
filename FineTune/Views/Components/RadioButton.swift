// FineTune/Views/Components/RadioButton.swift
import SwiftUI

/// A radio-style button for selecting default device
struct RadioButton: View {
    let isSelected: Bool
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isSelected ? DesignTokens.Colors.defaultDevice : (isHovered ? DesignTokens.Colors.controlFillHover : DesignTokens.Colors.controlFill))
                if !isSelected {
                    Circle()
                        .strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
                } else {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 14, height: 14)
                .frame(
                    minWidth: DesignTokens.Dimensions.minTouchTarget,
                    minHeight: DesignTokens.Dimensions.minTouchTarget
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
        }
        .help(isSelected ? "Default device" : "Set as default")
        .animation(DesignTokens.Animation.hover, value: isHovered)
    }

    private var buttonColor: Color {
        isHovered ? DesignTokens.Colors.interactiveHover : DesignTokens.Colors.interactiveDefault
    }
}

// MARK: - Previews

#Preview("Radio Buttons") {
    ComponentPreviewContainer {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                RadioButton(isSelected: true) {}
                Text("MacBook Pro Speakers")
            }

            HStack {
                RadioButton(isSelected: false) {}
                Text("AirPods Pro")
            }

            HStack {
                RadioButton(isSelected: false) {}
                Text("External Display")
            }
        }
    }
}
