// FineTune/Views/Menu/MenuVolume.swift
import SwiftUI

/// Speaker button, system slider and percentage. `value` is the slider position, 0 to 1.
struct MenuVolumeRow: View {
    let name: String
    let value: Double
    let isMuted: Bool
    var isFocused = false
    let onChange: (Double) -> Void
    let onMute: () -> Void

    /// The dragged value. A device reports its volume late, so its older answers must not pull the knob back.
    @State private var dragged: Double?
    @State private var isDragging = false

    private var shown: Double { dragged ?? value }

    var body: some View {
        HStack(spacing: 8) {
            Button(isMuted ? "Unmute \(name)" : "Mute \(name)", systemImage: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill", action: onMute)
                .labelStyle(.iconOnly)
                .buttonStyle(MenuIconButtonStyle())
                .help(isMuted ? "Unmute" : "Mute")
            Slider(value: Binding(get: { shown }, set: { dragged = $0; onChange($0) }), in: 0...1) { editing in
                isDragging = editing
                guard !editing else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !isDragging { dragged = nil }
                }
            }
            .controlSize(.small)
            .opacity(isMuted ? 0.5 : 1)
            .accessibilityLabel("\(name) volume")
            EditablePercentage(
                percentage: Binding(get: { isMuted ? 0 : Int((shown * 100).rounded()) }, set: { onChange(Double($0) / 100) }),
                range: 0...100,
                isRowFocused: isFocused
            )
            .frame(width: 40, alignment: .trailing)
            // The field has its own inset; without this its number ends left of the ones in the rows.
            .padding(.trailing, -4)
        }
        .environment(\.volumeControlName, name)
    }
}

/// One vertical bar, green to yellow to red. It reads the level only while the menu is open.
struct MenuLevelBar: View {
    let isActive: Bool
    let level: () -> Float
    @State private var fraction: Double = 0

    var body: some View {
        Capsule()
            .fill(MenuStyle.controlFill)
            .overlay {
                LinearGradient(colors: [.red, .yellow, .green, .green], startPoint: .top, endPoint: .bottom)
                    .clipShape(Capsule())
                    .mask(alignment: .bottom) {
                        GeometryReader { area in
                            Rectangle().frame(height: area.size.height * fraction).frame(maxHeight: .infinity, alignment: .bottom)
                        }
                    }
            }
            .frame(width: 4, height: MenuStyle.iconColumn)
            .accessibilityHidden(true)
            .task(id: isActive) {
                fraction = 0
                while isActive, !Task.isCancelled {
                    // Falls slower than it rises, as level meters do, so it is calm to look at.
                    let next = max(Self.height(for: level()), fraction - 0.06)
                    if abs(next - fraction) > 0.005 { fraction = next }
                    try? await Task.sleep(for: .milliseconds(50))
                }
            }
    }

    /// -48 dB is empty and 0 dB is full.
    static func height(for level: Float) -> Double {
        guard level.isFinite, level > 0 else { return 0 }
        return min(max(Double(20 * log10(level)) / 48 + 1, 0), 1)
    }
}
