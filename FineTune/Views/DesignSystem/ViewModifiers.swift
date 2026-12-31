// FineTune/Views/DesignSystem/ViewModifiers.swift
import SwiftUI

// MARK: - Row surface (flat at rest, hover / selected fill)

private struct RowSurfaceModifier: ViewModifier {
    let isHovered: Bool
    let isSelected: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: DesignTokens.Radius.row, style: .continuous)
                    .fill(fill)
                    .allowsHitTesting(false)
            )
            .overlay {
                if isSelected, contrast == .increased {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.row, style: .continuous)
                        .strokeBorder(DesignTokens.Colors.accentPrimary, lineWidth: 2)
                        .allowsHitTesting(false)
                }
            }
    }

    private var fill: Color {
        if isSelected { return DesignTokens.Colors.rowSelected }
        if isHovered { return DesignTokens.Colors.rowHover }
        return .clear
    }
}

// MARK: - Hoverable Row Modifier (flat-rest, hover-active per System Settings pattern)

struct HoverableRowModifier: ViewModifier {
    let isFocused: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, 6)
            // Flat at rest; hover reveals rowHover, keyboard focus rowSelected.
            .rowSurface(isHovered: isHovered, isSelected: isFocused)
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(DesignTokens.Animation.hover, value: isHovered)
            .animation(DesignTokens.Animation.hover, value: isFocused)
    }
}

// MARK: - Section Header Style Modifier

struct SectionHeaderStyleModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(DesignTokens.Typography.sectionHeader)
            .foregroundStyle(.secondary)
    }
}

// MARK: - Percentage Text Style Modifier

struct PercentageTextModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(DesignTokens.Typography.percentage)
            .foregroundStyle(DesignTokens.Colors.textSecondary)
            .frame(width: DesignTokens.Dimensions.percentageWidth, alignment: .trailing)
    }
}

// MARK: - Icon Button Style Modifier (Vibrancy-aware)

struct IconButtonStyleModifier: ViewModifier {
    let isActive: Bool
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .font(.body)
            .imageScale(.medium)
            .foregroundStyle(foregroundColor)
            .symbolRenderingMode(.hierarchical)  // Better vibrancy support
            .frame(minWidth: DesignTokens.Dimensions.minTouchTarget,
                   minHeight: DesignTokens.Dimensions.minTouchTarget)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(DesignTokens.Animation.hover, value: isHovered)
    }

    private var foregroundColor: Color {
        if isActive {
            return DesignTokens.Colors.mutedIndicator
        } else if isHovered {
            return DesignTokens.Colors.interactiveHover
        } else {
            return DesignTokens.Colors.interactiveDefault
        }
    }
}

// MARK: - Glass Button Style Modifier

/// Capsule glass button (macOS 26+) or material capsule with hairline (fallback).
/// Press response comes from the system glass `.interactive()`; no hover scale.
struct GlassButtonStyleModifier: ViewModifier {
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .nativeGlass(in: Capsule(), interactive: true, fallback: .ultraThinMaterial)
            .overlay {
                if !NativeGlass.isAvailable {
                    Capsule()
                        .strokeBorder(
                            isHovered ? DesignTokens.Colors.glassBorderHover : DesignTokens.Colors.glassBorder,
                            lineWidth: DesignTokens.Dimensions.hairline
                        )
                }
            }
            .contentShape(Capsule())
            .onHover { hovering in
                isHovered = hovering
            }
            .animation(DesignTokens.Animation.hover, value: isHovered)
    }
}

// MARK: - Native glass helpers (single home for macOS 26+ APIs)

enum NativeGlass {
    /// True when the Liquid Glass APIs exist at runtime.
    static var isAvailable: Bool {
        if #available(macOS 26.0, *) { return true }
        return false
    }
}

private struct NativeGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    let interactive: Bool
    let tint: Color?
    let fallback: Material

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content
                .background { shape.fill(DesignTokens.Colors.glassUnderlay).allowsHitTesting(false) }
                .glassEffect(glass, in: shape)
        } else {
            content
                .background {
                    shape.fill(fallback).allowsHitTesting(false)
                }
                .overlay {
                    shape.strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
                        .allowsHitTesting(false)
                }
        }
    }

    @available(macOS 26.0, *)
    private var glass: Glass {
        var g = Glass.regular
        if let tint { g = g.tint(tint) }
        if interactive { g = g.interactive() }
        return g
    }
}

private struct NativeGlassButtonModifier: ViewModifier {
    let prominent: Bool

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent)
            } else {
                content.buttonStyle(.glass)
            }
        } else {
            if prominent {
                content.buttonStyle(.borderedProminent)
            } else {
                content.buttonStyle(.bordered)
            }
        }
    }
}

private struct NativeScrollEdgeModifier: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectStyle(.soft, for: .vertical)
        } else {
            content
        }
    }
}

/// GlassEffectContainer(spacing:) on 26+, plain content below.
struct NativeGlassContainer<Content: View>: View {
    private let spacing: CGFloat?
    private let content: Content

    init(spacing: CGFloat? = nil, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

// MARK: - Menu item highlight environment

private struct MenuItemHighlightedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True while a dropdown / picker menu row is under the pointer (accent highlight).
    var menuItemIsHighlighted: Bool {
        get { self[MenuItemHighlightedKey.self] }
        set { self[MenuItemHighlightedKey.self] = newValue }
    }
}

// MARK: - Menu panel & capsule trigger

private struct MenuPanelBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.menu, style: .continuous)
        if #available(macOS 26.0, *) {
            content
                .background { shape.fill(DesignTokens.Colors.glassUnderlay).allowsHitTesting(false) }
                .glassEffect(.regular, in: shape)
        } else {
            content
                .background(
                    VisualEffectBackground(material: .menu, blendingMode: .behindWindow)
                        .clipShape(shape)
                )
                .overlay {
                    shape.strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
                        .allowsHitTesting(false)
                }
        }
    }
}

private struct CapsuleTriggerModifier: ViewModifier {
    let isHovered: Bool

    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 10)
            .frame(minHeight: DesignTokens.Dimensions.controlHeightSmall)
            .background {
                Capsule().fill(isHovered ? DesignTokens.Colors.controlFillHover : DesignTokens.Colors.controlFill)
            }
            .overlay {
                Capsule()
                    .strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
    }
}

// MARK: - Inset panel / card backgrounds

private struct InsetPanelBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: DesignTokens.Radius.insetPanel, style: .continuous)
                .fill(DesignTokens.Colors.insetPanelFill)
        }
    }
}

private struct CardBackgroundModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                    .fill(DesignTokens.Colors.cardFill)
            }
            .overlay {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                    .strokeBorder(DesignTokens.Colors.cardStroke, lineWidth: DesignTokens.Dimensions.hairline)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Vibrancy Icon Modifier

/// Applies proper vibrancy styling to SF Symbols
struct VibrancyIconModifier: ViewModifier {
    let style: VibrancyStyle

    enum VibrancyStyle {
        case primary   // Full brightness
        case secondary // Slightly muted
        case tertiary  // More muted
    }

    func body(content: Content) -> some View {
        content
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(foregroundColor)
    }

    private var foregroundColor: Color {
        switch style {
        case .primary:
            return .primary
        case .secondary:
            return .secondary
        case .tertiary:
            return DesignTokens.Colors.textTertiary
        }
    }
}

// MARK: - View Extensions

extension View {
    /// Applies hoverable row styling (forwards to floatingGlassRow)
    func hoverableRow(isFocused: Bool = false) -> some View {
        modifier(HoverableRowModifier(isFocused: isFocused))
    }

    /// Applies section header text styling (subheadline semibold, secondary)
    func sectionHeaderStyle() -> some View {
        modifier(SectionHeaderStyleModifier())
    }

    /// Applies percentage display styling (monospace, secondary, fixed width)
    func percentageStyle() -> some View {
        modifier(PercentageTextModifier())
    }

    /// Applies icon button styling with hover state (vibrancy-aware)
    func iconButtonStyle(isActive: Bool = false) -> some View {
        modifier(IconButtonStyleModifier(isActive: isActive))
    }

    /// Applies glass button styling
    func glassButtonStyle() -> some View {
        modifier(GlassButtonStyleModifier())
    }

    /// Glass on 26+, material fallback below. Draws `Colors.glassUnderlay` under the glass.
    func nativeGlass<S: InsettableShape>(in shape: S, interactive: Bool = false, tint: Color? = nil,
                               fallback: Material = .regularMaterial) -> some View {
        modifier(NativeGlassModifier(shape: shape, interactive: interactive, tint: tint, fallback: fallback))
    }

    /// `.glass` / `.glassProminent` on 26+; `.bordered` / `.borderedProminent` below.
    func nativeGlassButton(prominent: Bool = false) -> some View {
        modifier(NativeGlassButtonModifier(prominent: prominent))
    }

    /// Soft vertical scroll-edge effect on 26+; no-op below.
    func nativeScrollEdge() -> some View {
        modifier(NativeScrollEdgeModifier())
    }

    /// Row background: clear / rowHover / rowSelected in a continuous `Radius.row` rectangle.
    func rowSurface(isHovered: Bool, isSelected: Bool) -> some View {
        modifier(RowSurfaceModifier(isHovered: isHovered, isSelected: isSelected))
    }

    /// Popover / dropdown panel surface: glass on 26+, `.menu` material + hairline below.
    func menuPanelBackground() -> some View {
        modifier(MenuPanelBackgroundModifier())
    }

    /// Pop-up / dropdown trigger look: 22 pt capsule, controlFill, hairline.
    func capsuleTrigger(isHovered: Bool = false) -> some View {
        modifier(CapsuleTriggerModifier(isHovered: isHovered))
    }

    /// Inset panel inside an expanded row.
    func insetPanelBackground() -> some View {
        modifier(InsetPanelBackgroundModifier())
    }

    /// Card: cardFill + hairline stroke in a continuous `Radius.card` rectangle.
    func cardBackground() -> some View {
        modifier(CardBackgroundModifier())
    }

    /// Applies vibrancy styling to SF Symbol icons
    func vibrancyIcon(_ style: VibrancyIconModifier.VibrancyStyle = .secondary) -> some View {
        modifier(VibrancyIconModifier(style: style))
    }
}

// MARK: - Previews

#Preview("Floating Glass Row") {
    VStack(spacing: 8) {
        HStack {
            Image(systemName: "music.note")
                .vibrancyIcon()
            Text("Spotify")
            Spacer()
            Text("75%")
                .percentageStyle()
        }
        .hoverableRow()

        HStack {
            Image(systemName: "video")
                .vibrancyIcon()
            Text("Zoom")
            Spacer()
            Text("100%")
                .percentageStyle()
        }
        .hoverableRow()
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}

#Preview("Section Header") {
    VStack(alignment: .leading, spacing: 16) {
        Text("Output Devices")
            .sectionHeaderStyle()

        Text("Apps")
            .sectionHeaderStyle()
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}

#Preview("Percentage Text") {
    HStack {
        Text("100%").percentageStyle()
        Text("75%").percentageStyle()
        Text("0%").percentageStyle()
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}

#Preview("Icon Button Styles") {
    HStack(spacing: 16) {
        Button { } label: {
            Image(systemName: "speaker.wave.2.fill")
        }
        .iconButtonStyle(isActive: false)

        Button { } label: {
            Image(systemName: "speaker.slash.fill")
        }
        .iconButtonStyle(isActive: true)

        Button { } label: {
            Image(systemName: "slider.vertical.3")
        }
        .iconButtonStyle(isActive: false)
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}

#Preview("Glass Button") {
    HStack(spacing: 16) {
        Button { } label: {
            Label("Settings", systemImage: "gear")
        }
        .glassButtonStyle()

        Button { } label: {
            Label("Quit", systemImage: "power")
        }
        .glassButtonStyle()
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}

#Preview("Vibrancy Icons") {
    HStack(spacing: 20) {
        VStack {
            Image(systemName: "headphones")
                .font(.title)
                .vibrancyIcon(.primary)
            Text("Primary")
                .font(.caption)
        }

        VStack {
            Image(systemName: "headphones")
                .font(.title)
                .vibrancyIcon(.secondary)
            Text("Secondary")
                .font(.caption)
        }

        VStack {
            Image(systemName: "headphones")
                .font(.title)
                .vibrancyIcon(.tertiary)
            Text("Tertiary")
                .font(.caption)
        }
    }
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}
