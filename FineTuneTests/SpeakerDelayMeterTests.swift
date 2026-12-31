// The delay meter on synthetic recordings, and the per-connection correction it produces.
import Testing
import Foundation
@testable import FineTune

@Suite("AirPlay delay meter")
struct SpeakerDelayMeterTests {
    private let rate = 48000.0

    /// What the microphone hears: both speakers, noise, and a start offset.
    private func recording(delayMs: Double, reference: Float = 0.1, airPlay: Float = 0.02, noise: Float = 0.003, start: Double = 0.3) -> [Float] {
        let period = Int(SpeakerDelayMeter.period * rate)
        var out = [Float](repeating: 0, count: period * SpeakerDelayMeter.rounds)
        var seed: UInt64 = 42
        for i in out.indices {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            out[i] = (Float(seed >> 40) / Float(1 << 24) - 0.5) * 2 * noise
        }
        for (isAirPlay, level, at) in [(false, reference, start), (true, airPlay, start + SpeakerDelayMeter.period / 2 + delayMs / 1000)] {
            let sweep = SpeakerDelayMeter.sweep(airPlay: isAirPlay, sampleRate: rate)
            for round in -1..<SpeakerDelayMeter.rounds {
                let begin = round * period + Int(at * rate)
                for (i, v) in sweep.enumerated() where out.indices.contains(begin + i) { out[begin + i] += v * level }
            }
        }
        return out
    }

    @Test("Finds the delay for normal, bad and early connections", arguments: [340.0, 640, 1100, 100])
    func finds(delay: Double) throws {
        let ms = try SpeakerDelayMeter.delayMs(in: recording(delayMs: delay), sampleRate: rate, expectedMs: 403)
        #expect(abs(Double(ms) - delay) <= 1)
    }

    @Test("A Mac 30 times louder than the HomePod is not mistaken for it")
    func loudReference() throws {
        let ms = try SpeakerDelayMeter.delayMs(in: recording(delayMs: 420, reference: 0.6, airPlay: 0.02), sampleRate: rate, expectedMs: 403)
        #expect(abs(ms - 420) <= 1)
    }

    @Test("A silent speaker is reported, never guessed")
    func silent() {
        #expect(throws: SpeakerDelayMeter.Failure.self) {
            try SpeakerDelayMeter.delayMs(in: recording(delayMs: 420, airPlay: 0), sampleRate: rate, expectedMs: 403)
        }
        #expect(throws: SpeakerDelayMeter.Failure.self) {
            try SpeakerDelayMeter.delayMs(in: recording(delayMs: 420, reference: 0), sampleRate: rate, expectedMs: 403)
        }
    }

    @Test("The correction moves only the outputs beside the AirPlay speaker, and only for its connection")
    @MainActor func correction() {
        let infos = ["mac": OutputLatencyInfo(uid: "mac", transport: .builtIn, latencyMs: 17),
                     "pod": OutputLatencyInfo(uid: "pod", transport: .airPlay, latencyMs: 420)]
        let c = OutputSyncCoordinator(latencyProvider: { infos[$0] }, expand: { _ in nil })
        func mac() -> Int { c.computePlan(routedUIDs: ["mac", "pod"], alignmentEnabled: true, offsetsMs: [:]).delayMs(for: "mac") }
        #expect(mac() == 403)
        c.latencyCorrectionMs = ["pod": 237]
        #expect(mac() == 640)
        #expect(c.computePlan(routedUIDs: ["mac", "pod"], alignmentEnabled: true, offsetsMs: [:]).delayMs(for: "pod") == 0)
        c.latencyCorrectionMs = ["older-connection": 237]
        #expect(mac() == 403)
    }
}
