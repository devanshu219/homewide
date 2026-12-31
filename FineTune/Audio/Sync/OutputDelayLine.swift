// FineTune/Audio/Sync/OutputDelayLine.swift
import Foundation
import Synchronization

/// Fixed-capacity interleaved Float32 delay line. RT-safe: `process` never allocates, locks or logs.
/// `setDelay(frames:)` may be called from any thread (relaxed atomic store); the audio thread
/// applies it with a linear crossfade between the old and new read taps.
nonisolated final class OutputDelayLine: @unchecked Sendable {
    /// Hard ceiling for any delay this app will request (planner clamps to the same value).
    static let maxDelayMs: Int = 4000
    /// Crossfade between read taps when the delay changes.
    static let crossfadeMs: Double = 10

    let maxDelayFrames: Int
    let channels: Int
    let crossfadeFrames: Int

    private let buffer: UnsafeMutablePointer<Float>
    private let size: Int            // frames in the ring (maxDelayFrames + 1)
    private let requested = Atomic<Int>(0)

    // Audio-thread state.
    private var writePos = 0
    private var delay = 0
    private var fromDelay = 0
    private var fadePos = 0          // == crossfadeFrames means no fade in progress
    private var primed = false       // first process() after init/reset adopts the target without fading

    init(maxDelayFrames: Int, channels: Int, crossfadeFrames: Int) {
        precondition(maxDelayFrames >= 0 && channels > 0)
        self.maxDelayFrames = maxDelayFrames
        self.channels = channels
        self.crossfadeFrames = max(1, crossfadeFrames)
        size = maxDelayFrames + 1
        fadePos = self.crossfadeFrames
        buffer = .allocate(capacity: size * channels)
        buffer.initialize(repeating: 0, count: size * channels)
    }

    convenience init(sampleRate: Double, channels: Int) {
        let rate = sampleRate > 0 ? sampleRate : 48000
        self.init(
            maxDelayFrames: Int((Double(Self.maxDelayMs) / 1000 * rate).rounded(.up)),
            channels: channels,
            crossfadeFrames: max(1, Int(rate * Self.crossfadeMs / 1000))
        )
    }

    deinit { buffer.deallocate() }

    /// Any thread. Clamped to 0...maxDelayFrames.
    func setDelay(frames: Int) {
        requested.store(max(0, min(frames, maxDelayFrames)), ordering: .relaxed)
    }

    /// Any thread. Last requested (clamped) value.
    var requestedDelayFrames: Int { requested.load(ordering: .relaxed) }

    /// Audio thread only. Delay currently being read (the target of a fade in progress).
    var currentDelayFrames: Int { delay }

    /// Audio thread. `input` and `output` hold `frames * channels` interleaved samples. In-place is
    /// allowed: every frame is written to the ring before its output sample is produced.
    func process(_ input: UnsafePointer<Float>, _ output: UnsafeMutablePointer<Float>, frames: Int) {
        if !primed {
            primed = true
            let want = requested.load(ordering: .relaxed)
            if want != delay { delay = want; fromDelay = want }
        } else if fadePos >= crossfadeFrames {
            startFadeIfRequested()
        }
        let ch = channels
        let fadeLength = crossfadeFrames
        for f in 0..<frames {
            let w = writePos * ch
            for c in 0..<ch { buffer[w + c] = input[f * ch + c] }
            var newIdx = writePos - delay
            if newIdx < 0 { newIdx += size }
            let newRead = newIdx * ch
            if fadePos < fadeLength {
                var oldIdx = writePos - fromDelay
                if oldIdx < 0 { oldIdx += size }
                let oldRead = oldIdx * ch
                let mix = Float(fadePos + 1) / Float(fadeLength)
                for c in 0..<ch {
                    output[f * ch + c] = buffer[oldRead + c] * (1 - mix) + buffer[newRead + c] * mix
                }
                fadePos += 1
                // A request that arrived mid-fade waits until the fade is complete.
                if fadePos >= fadeLength { startFadeIfRequested() }
            } else {
                for c in 0..<ch { output[f * ch + c] = buffer[newRead + c] }
            }
            writePos += 1
            if writePos == size { writePos = 0 }
        }
    }

    func process(inPlace samples: UnsafeMutablePointer<Float>, frames: Int) {
        process(UnsafePointer(samples), samples, frames: frames)
    }

    private func startFadeIfRequested() {
        let want = requested.load(ordering: .relaxed)
        if want != delay {
            fromDelay = delay
            delay = want
            fadePos = 0
        }
    }

    /// Only while the IOProc is stopped (zeroes the ring, re-primes).
    func reset() {
        buffer.update(repeating: 0, count: size * channels)
        writePos = 0
        fadePos = crossfadeFrames
        primed = false
        delay = max(0, min(requested.load(ordering: .relaxed), maxDelayFrames))
        fromDelay = delay
    }
}
