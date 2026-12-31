// FineTune/Views/Components/LiquidGlassSlider.swift
import SwiftUI

/// A slider using native SwiftUI Slider for Liquid Glass effect on macOS 26+
/// Styled to match the minimal track appearance of device sliders
struct LiquidGlassSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let showUnityMarker: Bool
    let onEditingChanged: ((Bool) -> Void)?

    @State private var isEditing = false
    @State private var isHovered = false

    /// Show thumb only when hovering or dragging
    private var showThumb: Bool {
        isHovered || isEditing
    }

    init(
        value: Binding<Double>,
        in range: ClosedRange<Double> = 0...1,
        showUnityMarker: Bool = false,
        onEditingChanged: ((Bool) -> Void)? = nil
    ) {
        self._value = value
        self.range = range
        self.showUnityMarker = showUnityMarker
        self.onEditingChanged = onEditingChanged
    }

    /// Distance from the track end to the centre of the native thumb, measured from the real control.
    private static let nativeThumbInset: CGFloat = 7.75
    private static let nativeBandHeight: CGFloat = 12
    @State private var isBackingDrag = false

    private func backingStrip(width: CGFloat) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named(Self.space))
                    .onChanged { drag in
                        if !isBackingDrag { isBackingDrag = true; onEditingChanged?(true) }
                        let inset = Self.nativeThumbInset
                        let fraction = (drag.location.x - inset) / max(1, width - 2 * inset)
                        let clamped = min(max(fraction, 0), 1)
                        value = range.lowerBound + clamped * (range.upperBound - range.lowerBound)
                    }
                    .onEnded { _ in
                        isBackingDrag = false
                        onEditingChanged?(false)
                    }
            )
    }

    private static let space = "LiquidGlassSliderSpace"
    @Environment(\.volumeControlName) private var controlName
    @Environment(\.colorSchemeContrast) private var contrast

    private let trackHeight: CGFloat = DesignTokens.Dimensions.sliderTrackHeight

    private var normalizedValue: Double {
        (value - range.lowerBound) / (range.upperBound - range.lowerBound)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // Custom track overlay (always visible, hides native track)
                ZStack(alignment: .leading) {
                    // Track background
                    Capsule()
                        .fill(DesignTokens.Colors.sliderTrack)
                        .frame(height: trackHeight)

                    // Filled track
                    Capsule()
                        .fill(DesignTokens.Colors.accentPrimary)
                        .frame(width: max(trackHeight, geo.size.width * normalizedValue), height: trackHeight)
                }
                .frame(maxHeight: .infinity)
                .allowsHitTesting(false)

                // Unity marker at 50% (horizontally centered, vertically centered via frame)
                if showUnityMarker {
                    HStack {
                        Spacer()
                        Rectangle()
                            .fill(DesignTokens.Colors.unityMarker)
                            .frame(width: 1, height: 8)
                        Spacer()
                    }
                    .frame(maxHeight: .infinity)
                    .allowsHitTesting(false)
                }

                // The native slider only reacts inside a 12 pt band. A press just above or below it used to fall through
                // to the row behind (a device row then made that device the system output, jumping the output
                // between the Mac and the HomePod), so this backing layer takes those presses and moves the value.
                VStack(spacing: 0) {
                    backingStrip(width: geo.size.width)
                    Color.clear.frame(height: Self.nativeBandHeight).allowsHitTesting(false)
                    backingStrip(width: geo.size.width)
                }

                // Native SwiftUI Slider - gets Liquid Glass thumb on macOS 26+
                // Thumb only visible on hover/drag
                Slider(value: $value, in: range) { editing in
                    isEditing = editing
                    onEditingChanged?(editing)
                }
                .controlSize(.mini)
                .tint(.clear)  // Hide native track, we draw our own
                .accessibilityLabel(controlName.isEmpty ? "Volume" : "\(controlName) volume")
                .opacity(showThumb || contrast == .increased ? 1 : 0.01)  // Nearly invisible when not hovered, but still interactive
            }
        }
        .frame(height: DesignTokens.Dimensions.sliderHitHeight)
        .coordinateSpace(name: Self.space)
        .onHover { hovering in
            isHovered = hovering
        }
    }
}

// MARK: - Preview

#Preview("Liquid Glass Slider") {
    struct PreviewWrapper: View {
        @State private var value: Double = 0.5

        var body: some View {
            VStack(spacing: 30) {
                LiquidGlassSlider(value: $value, showUnityMarker: true)
                    .frame(width: 200)

                Text("\(Int(value * 200))%")
                    .foregroundStyle(.secondary)
            }
            .padding(40)
            .background(Color.black)
        }
    }
    return PreviewWrapper()
}
