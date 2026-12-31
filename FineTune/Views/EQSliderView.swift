// FineTune/Views/EQSliderView.swift
import SwiftUI

struct EQSliderView: View {
    let frequency: String
    @Binding var gain: Float
    let range: ClosedRange<Float> = -12...12

    // Local state for smooth visual updates
    @State private var localGain: Float = 0
    @State private var isDragging: Bool = false

    private var trackWidth: CGFloat { DesignTokens.Dimensions.sliderTrackHeight }
    private let thumbSize: CGFloat = 14
    private let verticalPadding: CGFloat = 8

    private func formatGain(_ gain: Float) -> String {
        let rounded = Int(gain.rounded())
        return rounded >= 0 ? "+\(rounded)dB" : "\(rounded)dB"
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geo in
                // Thumb travels within padded range
                let travelHeight = geo.size.height - (verticalPadding * 2)
                let normalizedGain = CGFloat((localGain - range.lowerBound) / (range.upperBound - range.lowerBound))
                let thumbY = verticalPadding + travelHeight * (1 - normalizedGain)

                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                isDragging = true
                                // Map touch to padded range
                                let normalizedY = (value.location.y - verticalPadding) / travelHeight
                                let normalized = 1 - normalizedY
                                let clamped = min(max(normalized, 0), 1)
                                let newGain = Float(clamped) * (range.upperBound - range.lowerBound) + range.lowerBound
                                localGain = newGain
                                gain = newGain
                            }
                            .onEnded { _ in
                                isDragging = false
                            }
                    )
                    .scrollWheelStep($gain, in: range)
                    .overlay {
                        // All visuals - no hit testing
                        ZStack {
                            // Track (full height)
                            Capsule()
                                .fill(DesignTokens.Colors.sliderTrack)
                                .frame(width: trackWidth)

                            // Fill from the 0 dB centre to the thumb
                            let centerY = verticalPadding + travelHeight / 2
                            if abs(thumbY - centerY) > thumbSize / 2 + 2 {
                                Capsule()
                                    .fill(Color.accentColor)
                                    .frame(width: trackWidth, height: abs(thumbY - centerY))
                                    .position(x: geo.size.width / 2, y: (thumbY + centerY) / 2)
                            }

                            // Single 0 dB tick
                            Rectangle()
                                .fill(DesignTokens.Colors.unityMarker)
                                .frame(width: 8, height: 1)
                                .position(x: geo.size.width / 2, y: centerY)

                            // Plain knob thumb
                            Circle()
                                .fill(Color.white)
                                .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                                .frame(width: thumbSize, height: thumbSize)
                                .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                                .position(x: geo.size.width / 2, y: thumbY)

                            // dB value label (appears during drag)
                            if isDragging {
                                Text(formatGain(localGain))
                                    .font(.caption2.weight(.medium).monospacedDigit())
                                    .foregroundStyle(.primary)
                                    .fixedSize()
                                    .position(x: geo.size.width / 2, y: thumbY - thumbSize / 2 - 10)
                            }
                        }
                        .allowsHitTesting(false)
                    }
            }

            VStack(spacing: 0) {
                Text(frequency)
                    .font(DesignTokens.Typography.eqLabel)
                    .foregroundStyle(.secondary)
                Text("Hz")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear {
            localGain = gain  // Initialize from binding
        }
        .onChange(of: gain) { _, newValue in
            localGain = newValue  // Sync from external changes
        }
    }
}

#Preview {
    HStack(spacing: 8) {
        EQSliderView(frequency: "32", gain: .constant(6))
        EQSliderView(frequency: "1k", gain: .constant(0))
        EQSliderView(frequency: "16k", gain: .constant(-6))
    }
    .frame(width: 120, height: 120)
    .padding()
    .darkGlassBackground()
    .environment(\.colorScheme, .dark)
}
