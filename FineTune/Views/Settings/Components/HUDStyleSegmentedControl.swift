// FineTune/Views/Settings/Components/HUDStyleSegmentedControl.swift
import SwiftUI

/// Compact thumbnail picker for `HUDStyle`. Mirrors the existing
/// `HUDStylePicker` thumbnails (Tahoe pill, Classic square + ticks) but
/// drops the title/description chrome so it fits a `CardRow` trailing slot.
@MainActor
struct HUDStyleSegmentedControl: View {
    @Binding var selection: HUDStyle

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var thumb

    var body: some View {
        HStack(spacing: 0) {
            ForEach(HUDStyle.allCases) { style in
                HUDStyleOption(style: style, isSelected: selection == style, thumb: thumb) {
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

private struct HUDStyleOption: View {
    let style: HUDStyle
    let isSelected: Bool
    let thumb: Namespace.ID
    let onSelect: () -> Void

    private var label: String {
        switch style {
        case .tahoe: return "Tahoe"
        case .classic: return "Classic"
        }
    }

    var body: some View {
        Button(action: onSelect) {
            thumbnail
                .frame(width: 52, height: 20)
                .frame(width: 60, height: DesignTokens.Dimensions.segmentHeight + 4)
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
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var tint: Color { isSelected ? Color.primary : Color.secondary }

    @ViewBuilder
    private var thumbnail: some View {
        switch style {
        case .tahoe: tahoeThumbnail
        case .classic: classicThumbnail
        }
    }

    /// Pill with a speaker dot and a level bar, standing in for the Tahoe HUD.
    private var tahoeThumbnail: some View {
        Capsule()
            .fill(tint.opacity(0.10))
            .frame(width: 44, height: 16)
            .overlay {
                Capsule()
                    .strokeBorder(tint.opacity(0.45), lineWidth: DesignTokens.Dimensions.hairline)
            }
            .overlay(alignment: .leading) {
                HStack(spacing: 3) {
                    Circle()
                        .fill(tint.opacity(0.7))
                        .frame(width: 3, height: 3)
                    Capsule()
                        .fill(tint.opacity(0.3))
                        .frame(height: 2)
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(tint)
                                .frame(width: 14, height: 2)
                        }
                }
                .padding(.horizontal, 7)
            }
    }

    /// Square tile with a speaker glyph and level ticks, standing in for the Classic HUD.
    private var classicThumbnail: some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(tint.opacity(0.10))
            .frame(width: 20, height: 20)
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(tint.opacity(0.45), lineWidth: DesignTokens.Dimensions.hairline)
            }
            .overlay {
                VStack(spacing: 2) {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 7, weight: .medium))
                        .foregroundStyle(tint.opacity(0.8))
                    HStack(spacing: 1) {
                        ForEach(0..<4) { idx in
                            RoundedRectangle(cornerRadius: 0.5)
                                .fill(idx < 2 ? tint : tint.opacity(0.3))
                                .frame(width: 2, height: 2)
                        }
                    }
                }
            }
    }
}
