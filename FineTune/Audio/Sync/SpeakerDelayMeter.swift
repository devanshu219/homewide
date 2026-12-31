// FineTune/Audio/Sync/SpeakerDelayMeter.swift
import Accelerate
import AudioToolbox
import Foundation

/// Measures how much later an AirPlay speaker is heard than another output. macOS reports one fixed latency for every
/// AirPlay connection, but the real one changes per connection, so only listening gives the true number.
///
/// Both speakers play short soft sweeps in turn through one combined output of the same shape apps are played with,
/// while the Mac's microphone listens. The recording stays in memory and is dropped after the calculation.
nonisolated enum SpeakerDelayMeter {
    enum Failure: Error, Equatable { case noMicrophone, outputUnavailable, notHeard(airPlay: Bool), unstable }

    /// Each speaker plays once per period; the AirPlay speaker half a period after the other one.
    static let period = 2.0
    static let rounds = 6
    /// The first round is not used: an idle AirPlay speaker fades in.
    static let skippedRounds = 1
    private static let sweepSeconds = 0.06

    /// Each speaker has its own frequency range: the Mac's speakers are far louder at its own microphone, and with a
    /// shared range their sweep was mistaken for the AirPlay speaker's.
    static func sweep(airPlay: Bool, sampleRate: Double) -> [Float] {
        let n = Int(sweepSeconds * sampleRate)
        let (from, to) = airPlay ? (1500.0, 3500.0) : (4500.0, 7500.0)
        return (0..<n).map { i in
            let t = Double(i) / sampleRate
            let phase = 2 * Double.pi * (from * t + (to - from) / (2 * sweepSeconds) * t * t)
            return Float(sin(phase) * 0.5 * (1 - cos(2 * Double.pi * Double(i) / Double(n))))
        }
    }

    /// Position (seconds within the period) at which `sweep` is heard, or nil when it does not stand out or moves.
    static func arrival(of sweep: [Float], in recording: [Float], sampleRate: Double) throws -> Double? {
        let frames = Int(period * sampleRate)
        let first = skippedRounds, last = recording.count / frames - 1
        guard last - first >= 2 else { return nil }
        // Rounds are folded onto each other: the sweep repeats exactly, room noise and music do not.
        func folded(_ rounds: [Int]) -> (time: Double, contrast: Float) {
            var sum = [Float](repeating: 0, count: frames)
            for round in rounds {
                let start = round * frames
                let end = min(recording.count, start + frames + sweep.count - 1)
                var part = Array(recording[start..<end])
                part += [Float](repeating: 0, count: frames + sweep.count - 1 - part.count)
                var match = [Float](repeating: 0, count: frames)
                vDSP_conv(part, 1, sweep, 1, &match, 1, vDSP_Length(frames), vDSP_Length(sweep.count))
                vDSP_vabs(match, 1, &match, 1, vDSP_Length(frames))
                // One loud click must not decide the result.
                let typical = max(vDSP.mean(match), .leastNormalMagnitude)
                var ceiling = typical * 25, floor: Float = 0
                vDSP_vclip(match, 1, &floor, &ceiling, &match, 1, vDSP_Length(frames))
                vDSP.add(sum, vDSP.divide(match, typical), result: &sum)
            }
            // The peak of the energy around each moment; the raw match oscillates within a sweep.
            let window = max(1, Int(0.0005 * sampleRate))
            var smooth = [Float](repeating: 0, count: frames)
            let padded = sum + sum.prefix(window)
            vDSP_vswsum(padded, 1, &smooth, 1, vDSP_Length(frames), vDSP_Length(window))
            let peak = vDSP.indexOfMaximum(smooth)
            return (Double(Int(peak.0) + window / 2) / sampleRate, peak.1 / max(vDSP.mean(smooth), .leastNormalMagnitude))
        }
        let all = Array(first..<last)
        let whole = folded(all)
        guard whole.contrast >= 5 else { return nil }
        let halves = [folded(all.filter { $0 % 2 == 0 }), folded(all.filter { $0 % 2 == 1 })]
        guard halves.allSatisfy({ abs(wrapped($0.time - whole.time)) < 0.015 }) else { throw Failure.unstable }
        return whole.time
    }

    /// The nearest equivalent within half a period of zero.
    static func wrapped(_ seconds: Double) -> Double { seconds - (seconds / period).rounded() * period }

    /// Milliseconds the AirPlay speaker is heard after the reference, from one recording of `play`. `expectedMs` is the
    /// reported difference and picks the right period.
    static func delayMs(in recording: [Float], sampleRate: Double, expectedMs: Int) throws -> Int {
        guard let reference = try arrival(of: sweep(airPlay: false, sampleRate: sampleRate), in: recording, sampleRate: sampleRate)
        else { throw Failure.notHeard(airPlay: false) }
        guard let airPlay = try arrival(of: sweep(airPlay: true, sampleRate: sampleRate), in: recording, sampleRate: sampleRate)
        else { throw Failure.notHeard(airPlay: true) }
        let expected = Double(expectedMs) / 1000
        let difference = airPlay - period / 2 - reference
        return Int(((expected + wrapped(difference - expected)) * 1000).rounded())
    }

    // MARK: - Hardware

    /// Plays and listens for about 13 seconds, then calculates. Never call on the main thread.
    static func measure(referenceUID: String, airPlayUID: String, microphone: AudioDeviceID, expectedMs: Int) throws -> Int {
        let (recording, rate) = try record(referenceUID: referenceUID, airPlayUID: airPlayUID, microphone: microphone)
        return try delayMs(in: recording, sampleRate: rate, expectedMs: expectedMs)
    }

    private final class Player: @unchecked Sendable {
        let sweeps: [[Float]]
        let frames: Int
        var position = 0
        init(sampleRate: Double) {
            sweeps = [sweep(airPlay: false, sampleRate: sampleRate), sweep(airPlay: true, sampleRate: sampleRate)]
            frames = Int(period * sampleRate)
        }
        /// Audio thread. Stream 0 belongs to the reference output, stream 1 to the AirPlay speaker.
        func render(_ list: UnsafeMutableAudioBufferListPointer) {
            var written = 0
            for (index, buffer) in list.enumerated() {
                guard let data = buffer.mData, buffer.mNumberChannels > 0 else { continue }
                memset(data, 0, Int(buffer.mDataByteSize))
                let channels = Int(buffer.mNumberChannels)
                let count = Int(buffer.mDataByteSize) / (4 * channels)
                written = max(written, count)
                guard index < 2 else { continue }
                let out = data.assumingMemoryBound(to: Float.self)
                sweeps[index].withUnsafeBufferPointer { sweep in
                    for f in 0..<count {
                        let at = (position + f + (index == 1 ? frames / 2 : 0)) % frames
                        guard at < sweep.count else { continue }
                        for c in 0..<min(2, channels) { out[f * channels + c] = sweep[at] * 0.5 }
                    }
                }
            }
            position += written
        }
    }

    private final class Recorder: @unchecked Sendable {
        let samples: UnsafeMutablePointer<Float>
        let capacity: Int
        var count = 0
        init(capacity: Int) {
            self.capacity = capacity
            samples = .allocate(capacity: capacity)
            samples.initialize(repeating: 0, count: capacity)
        }
        deinit { samples.deallocate() }
        /// Audio thread.
        func capture(_ list: UnsafeMutableAudioBufferListPointer) {
            guard let buffer = list.first, let data = buffer.mData, buffer.mNumberChannels > 0 else { return }
            let channels = Int(buffer.mNumberChannels)
            let input = data.assumingMemoryBound(to: Float.self)
            for f in 0..<min(Int(buffer.mDataByteSize) / (4 * channels), capacity - count) {
                var sum: Float = 0
                for c in 0..<channels { sum += input[f * channels + c] }
                samples[count] = sum / Float(channels)
                count += 1
            }
        }
    }

    private static func sampleRate(_ device: AudioObjectID) -> Double {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, size = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &rate) == noErr && rate > 0 ? rate : 48000
    }

    private static func record(referenceUID: String, airPlayUID: String, microphone: AudioDeviceID) throws -> ([Float], Double) {
        let description: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Homewide sync check",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: referenceUID,
            kAudioAggregateDeviceClockDeviceKey: referenceUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: referenceUID, kAudioSubDeviceDriftCompensationKey: false],
                [kAudioSubDeviceUIDKey: airPlayUID, kAudioSubDeviceDriftCompensationKey: true]
            ]
        ]
        var output = AudioObjectID(kAudioObjectUnknown)
        guard AudioHardwareCreateAggregateDevice(description as CFDictionary, &output) == noErr else { throw Failure.outputUnavailable }
        defer { AudioHardwareDestroyAggregateDevice(output) }
        Thread.sleep(forTimeInterval: 0.5)

        let micRate = sampleRate(microphone)
        let player = Player(sampleRate: sampleRate(output))
        let recorder = Recorder(capacity: Int(Double(rounds) * period * micRate))
        var playProc: AudioDeviceIOProcID?, micProc: AudioDeviceIOProcID?
        guard AudioDeviceCreateIOProcIDWithBlock(&playProc, output, nil, { _, _, _, out, _ in
            player.render(UnsafeMutableAudioBufferListPointer(out))
        }) == noErr, let playProc else { throw Failure.outputUnavailable }
        defer { AudioDeviceDestroyIOProcID(output, playProc) }
        guard AudioDeviceCreateIOProcIDWithBlock(&micProc, microphone, nil, { _, input, _, _, _ in
            recorder.capture(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        }) == noErr, let micProc else { throw Failure.noMicrophone }
        defer { AudioDeviceDestroyIOProcID(microphone, micProc) }

        guard AudioDeviceStart(output, playProc) == noErr else { throw Failure.outputUnavailable }
        defer { AudioDeviceStop(output, playProc) }
        guard AudioDeviceStart(microphone, micProc) == noErr else { throw Failure.noMicrophone }
        Thread.sleep(forTimeInterval: Double(rounds) * period + 0.3)
        AudioDeviceStop(microphone, micProc)
        guard recorder.count > Int(period * micRate) * 4 else { throw Failure.noMicrophone }
        return (Array(UnsafeBufferPointer(start: recorder.samples, count: recorder.count)), micRate)
    }
}
