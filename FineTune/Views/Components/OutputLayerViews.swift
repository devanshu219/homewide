// FineTune/Views/Components/OutputLayerViews.swift
import SwiftUI

/// Timing of each speaker that has a delay of its own. Shown only while it plays together with another output.
struct SpeakerTimingRows: View {
    let audioEngine: AudioEngine

    var body: some View {
        ForEach(audioEngine.speakersToAlign) { SpeakerTimingRow(audioEngine: audioEngine, speaker: $0) }
    }
}

private struct SpeakerTimingRow: View {
    let audioEngine: AudioEngine
    let speaker: AudioDevice

    var body: some View {
        let correction = audioEngine.timingCorrectionMs(for: speaker.uid)
        let name = DeviceDisplayName.title(for: speaker)
        let isMeasuring = audioEngine.timingState(for: speaker.uid) == .measuring
        HStack(spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(name) timing")
                    .font(DesignTokens.Typography.rowName)
                    .foregroundStyle(DesignTokens.Colors.textPrimary)
                Text(status(correction))
                    .font(DesignTokens.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: DesignTokens.Spacing.xs)
            nudge("minus", "\(name) sounds early", -10, correction, speaker.uid)
            nudge("plus", "\(name) sounds late", 10, correction, speaker.uid)
            Button(isMeasuring ? "Listening…" : "Sync now") {
                Task { await audioEngine.measureTiming(of: speaker) }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("Plays soft test sounds for 13 seconds and listens with the microphone")
        }
        .disabled(audioEngine.isMeasuringTiming)
        .frame(minHeight: DesignTokens.Dimensions.rowContentHeight)
    }

    private func status(_ correction: Int?) -> String {
        switch audioEngine.timingState(for: speaker.uid) {
        case .measuring: "Playing test sounds, 13 seconds"
        case .failed(let message): message
        case .idle: correction.map { "Adjusted by \(SyncOffsetFormat.label($0))" } ?? "Echo? Sync once per connection"
        }
    }

    private func nudge(_ symbol: String, _ label: String, _ step: Int, _ correction: Int?, _ uid: String) -> some View {
        Button {
            let large = NSEvent.modifierFlags.contains(.option)
            audioEngine.setTimingCorrection((correction ?? 0) + step * (large ? 10 : 1), for: uid)
        } label: {
            Image(systemName: symbol).frame(width: 14, height: 14)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.circle)
        .controlSize(.small)
        .help("\(label): 10 ms. Hold Option for 100 ms")
        .accessibilityLabel(label)
    }
}
