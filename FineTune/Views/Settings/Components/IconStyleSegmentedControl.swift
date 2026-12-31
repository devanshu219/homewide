// FineTune/Views/Settings/Components/IconStyleSegmentedControl.swift
import SwiftUI

/// Compact segmented selector for `MenuBarIconStyle`. Lifted out of the
/// previous `SettingsIconPickerRow` so it can drop into a `CardRow`'s
/// trailing slot without dragging row chrome along with it.
@MainActor
struct IconStyleSegmentedControl: View {
    @Binding var selection: MenuBarIconStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(MenuBarIconStyle.allCases) { style in
                IconOption(style: style, isSelected: selection == style, thumb: thumb) {
                    withAnimation(reduceMotion ? nil : DesignTokens.Animation.toggle) {
                        selection = style
                    }
                }
            }
        }
        .padding(2)
        .background {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .fill(DesignTokens.Colors.controlTrack)
        }
    }
}

private struct IconOption: View {
    let style: MenuBarIconStyle
    let isSelected: Bool
    let thumb: Namespace.ID
    let onSelect: () -> Void

    var body: some View {
        Button(action: onSelect) {
            Group {
                if style.isSystemSymbol {
                    Image(systemName: style.iconName)
                        .imageScale(.medium)
                        .symbolRenderingMode(.hierarchical)
                } else {
                    Image(style.iconName)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: 14, height: 14)
                }
            }
            .font(.body)
            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
            .frame(minWidth: DesignTokens.Dimensions.segmentMinWidth + 6,
                   minHeight: DesignTokens.Dimensions.segmentHeight)
            .contentShape(Rectangle())
            .background {
                if isSelected {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.controlInner, style: .continuous)
                        .fill(DesignTokens.Colors.controlFill)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 0.5)
                        .matchedGeometryEffect(id: "thumb", in: thumb)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(style.rawValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Previews

#Preview("Icon Style Segmented Control") {
    VStack(spacing: 16) {
        IconStyleSegmentedControl(selection: .constant(.default))
        IconStyleSegmentedControl(selection: .constant(.speaker))
        IconStyleSegmentedControl(selection: .constant(.equalizer))
    }
    .padding()
    .frame(width: 300)
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}
