// FineTune/Views/Components/ModeToggle.swift
import SwiftUI

/// A segmented control for switching between single and multi device modes
struct ModeToggle: View {
    @Binding var mode: DeviceSelectionMode

    @State private var hoveredOption: DeviceSelectionMode?

    private let options: [(mode: DeviceSelectionMode, label: String)] = [
        (.single, "Single"),
        (.multi, "Multi")
    ]

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.mode) { option in
                optionButton(option.mode, label: option.label)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .fill(DesignTokens.Colors.controlTrack)
        )
    }

    @ViewBuilder
    private func optionButton(_ optionMode: DeviceSelectionMode, label: String) -> some View {
        let isSelected = mode == optionMode
        let isHovered = hoveredOption == optionMode

        Button {
            withAnimation(DesignTokens.Animation.toggle) {
                mode = optionMode
            }
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.caption)
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(isSelected ? Color.white : Color.secondary, DesignTokens.Colors.accentPrimary)

                Text(label)
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .foregroundStyle(isSelected ? DesignTokens.Colors.textPrimary : DesignTokens.Colors.textSecondary)
            }
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Dimensions.segmentHeight)
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.controlInner, style: .continuous)
                    .fill(isSelected ? DesignTokens.Colors.controlFill : (isHovered ? DesignTokens.Colors.rowHover : Color.clear))
                    .shadow(color: .black.opacity(isSelected ? 0.12 : 0), radius: 1, y: 0.5)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .whenHovered { hovering in
            withAnimation(DesignTokens.Animation.hover) {
                hoveredOption = hovering ? optionMode : nil
            }
        }
    }
}

// MARK: - Previews

#Preview("Mode Toggle - Single Selected") {
    ComponentPreviewContainer {
        VStack(spacing: DesignTokens.Spacing.lg) {
            ModeToggle(mode: .constant(.single))
            ModeToggle(mode: .constant(.multi))
        }
        .frame(width: 180)
    }
}

#Preview("Mode Toggle Interactive") {
    struct InteractivePreview: View {
        @State private var mode: DeviceSelectionMode = .single

        var body: some View {
            ComponentPreviewContainer {
                VStack(spacing: DesignTokens.Spacing.md) {
                    ModeToggle(mode: $mode)
                        .frame(width: 180)

                    Text("Current: \(mode == .single ? "Single" : "Multi")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
    return InteractivePreview()
}
