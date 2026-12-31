// FineTuneTests/OutputDelayLineTests.swift
import Testing
import Foundation
@testable import FineTune

@Suite("OutputDelayLine")
struct OutputDelayLineTests {

    private static func sine(_ frames: Int, channels: Int, freq: Double = 440, rate: Double = 48000) -> [Float] {
        var out = [Float](repeating: 0, count: frames * channels)
        for f in 0..<frames {
            let v = Float(sin(2 * Double.pi * freq * Double(f) / rate))
            for c in 0..<channels { out[f * channels + c] = v * (c == 0 ? 1 : -1) }
        }
        return out
    }

    private static func run(_ dl: OutputDelayLine, _ input: [Float], channels: Int, chunks: [Int]) -> [Float] {
        var out = [Float](repeating: 0, count: input.count)
        let total = input.count / channels
        var pos = 0, i = 0
        while pos < total {
            let len = min(chunks[i % chunks.count], total - pos)
            input.withUnsafeBufferPointer { ip in
                out.withUnsafeMutableBufferPointer { op in
                    dl.process(ip.baseAddress! + pos * channels, op.baseAddress! + pos * channels, frames: len)
                }
            }
            pos += len; i += 1
        }
        return out
    }

    @Test("Zero delay is identity")
    func zeroDelayIdentity() {
        let dl = OutputDelayLine(maxDelayFrames: 1000, channels: 2, crossfadeFrames: 480)
        let input = Self.sine(3000, channels: 2)
        let out = Self.run(dl, input, channels: 2, chunks: [64, 1, 333])
        #expect(out == input)
    }

    @Test("Impulse appears exactly N frames later on every channel", arguments: [0, 1, 7, 100, 999])
    func impulseExact(n: Int) {
        let dl = OutputDelayLine(maxDelayFrames: 1000, channels: 2, crossfadeFrames: 480)
        dl.setDelay(frames: n)
        var input = [Float](repeating: 0, count: 2 * 1200)
        input[0] = 1; input[1] = -1
        let out = Self.run(dl, input, channels: 2, chunks: [1, 64, 500, 635])
        for f in 0..<1200 {
            let expect: Float = f == n ? 1 : 0
            #expect(out[2 * f] == expect)
            #expect(out[2 * f + 1] == -expect)
        }
    }

    @Test("In-place equals out-of-place")
    func inPlaceMatches() {
        let a = OutputDelayLine(maxDelayFrames: 2000, channels: 2, crossfadeFrames: 480)
        let b = OutputDelayLine(maxDelayFrames: 2000, channels: 2, crossfadeFrames: 480)
        a.setDelay(frames: 700); b.setDelay(frames: 700)
        let input = Self.sine(4000, channels: 2)
        let ref = Self.run(a, input, channels: 2, chunks: [256])
        var buf = input
        buf.withUnsafeMutableBufferPointer { p in
            var pos = 0
            while pos < 4000 {
                let len = min(256, 4000 - pos)
                b.process(inPlace: p.baseAddress! + pos * 2, frames: len)
                pos += len
            }
        }
        #expect(buf == ref)
    }

    @Test("Delay change crossfades over exactly crossfadeFrames as a linear blend")
    func crossfadeIsLinearBlend() {
        let dl = OutputDelayLine(maxDelayFrames: 2000, channels: 1, crossfadeFrames: 480)
        let x: [Float] = (0..<2000).map { Float($0 % 97) / 97 - 0.5 }
        var out = [Float](repeating: 0, count: 2000)
        dl.process(x, &out, frames: 1000)
        dl.setDelay(frames: 300)
        x.withUnsafeBufferPointer { p in
            out.withUnsafeMutableBufferPointer { o in
                dl.process(p.baseAddress! + 1000, o.baseAddress! + 1000, frames: 700)
            }
        }
        for k in 0..<480 {
            let n = 1000 + k
            let mix = Float(k + 1) / 480
            #expect(abs(out[n] - (x[n] * (1 - mix) + x[n - 300] * mix)) < 1e-6)
        }
        for n in 1480..<1700 { #expect(abs(out[n] - x[n - 300]) < 1e-6) }
        #expect(dl.currentDelayFrames == 300)
    }

    @Test("Delay change has no click: no sample step beyond the input's own step")
    func noClick() {
        let rate = 48000.0
        let frames = 20000
        let input = Self.sine(frames, channels: 1, freq: 440, rate: rate)
        var inputStep: Float = 0
        for n in 1..<frames { inputStep = max(inputStep, abs(input[n] - input[n - 1])) }
        let dl = OutputDelayLine(sampleRate: rate, channels: 1)
        var out = [Float](repeating: 0, count: frames)
        input.withUnsafeBufferPointer { ip in
            out.withUnsafeMutableBufferPointer { op in
                let i = ip.baseAddress!, o = op.baseAddress!
                dl.process(i, o, frames: 2000)
                dl.setDelay(frames: 24000 / 2)   // 250 ms
                dl.process(i + 2000, o + 2000, frames: 5000)
                dl.setDelay(frames: 300)
                dl.process(i + 7000, o + 7000, frames: 13000)
            }
        }
        var outStep: Float = 0
        for n in 1..<frames { outStep = max(outStep, abs(out[n] - out[n - 1])) }
        // A blend of two taps of a 440 Hz sine can step at most a little more than the input's step.
        #expect(outStep < inputStep * 1.5)
        #expect(out.map { abs($0) }.max()! <= 1.0 + 1e-6)
    }

    @Test("Request mid-fade waits and is applied after the fade, without a snap")
    func retargetMidFade() {
        func run(retarget: Bool) -> (jump: Float, tailOK: Bool) {
            let dl = OutputDelayLine(maxDelayFrames: 4000, channels: 1, crossfadeFrames: 480)
            let frames = 6000
            let s = Self.sine(frames, channels: 1)
            var out = [Float](repeating: 0, count: frames)
            s.withUnsafeBufferPointer { sp in
                out.withUnsafeMutableBufferPointer { op in
                    let i = sp.baseAddress!, d = op.baseAddress!
                    dl.process(i, d, frames: 1000)
                    dl.setDelay(frames: 2000)
                    dl.process(i + 1000, d + 1000, frames: 240)
                    if retarget { dl.setDelay(frames: 0) }
                    dl.process(i + 1240, d + 1240, frames: frames - 1240)
                }
            }
            var jump: Float = 0
            for n in 1..<frames { jump = max(jump, abs(out[n] - out[n - 1])) }
            let want = retarget ? 0 : 2000
            return (jump, abs(out[frames - 1] - s[frames - 1 - want]) < 1e-6)
        }
        let plain = run(retarget: false), re = run(retarget: true)
        #expect(plain.jump < 0.08)
        #expect(re.jump < 0.08)
        #expect(plain.tailOK)
        #expect(re.tailOK)
    }

    @Test("setDelay clamps to 0...max")
    func clamps() {
        let dl = OutputDelayLine(maxDelayFrames: 1000, channels: 2, crossfadeFrames: 48)
        dl.setDelay(frames: 5000)
        #expect(dl.requestedDelayFrames == 1000)
        dl.setDelay(frames: -5)
        #expect(dl.requestedDelayFrames == 0)
        dl.setDelay(frames: 123)
        #expect(dl.requestedDelayFrames == 123)
    }

    @Test("First process after init adopts the target without a fade")
    func firstProcessAdopts() {
        let dl = OutputDelayLine(maxDelayFrames: 1000, channels: 1, crossfadeFrames: 480)
        dl.setDelay(frames: 100)
        var input = [Float](repeating: 0, count: 300)
        input[0] = 1
        var out = [Float](repeating: 0, count: 300)
        dl.process(input, &out, frames: 300)
        #expect(out[100] == 1)
        #expect(out.enumerated().allSatisfy { $0.offset == 100 || $0.element == 0 })
    }

    @Test("reset zeroes history and re-primes")
    func resetPrimes() {
        let dl = OutputDelayLine(maxDelayFrames: 1000, channels: 1, crossfadeFrames: 480)
        let ones = [Float](repeating: 1, count: 500)
        var out = [Float](repeating: 0, count: 500)
        dl.process(ones, &out, frames: 500)
        dl.setDelay(frames: 200)
        dl.reset()
        dl.process([Float](repeating: 0, count: 500), &out, frames: 500)
        #expect(out.allSatisfy { $0 == 0 })
        #expect(dl.currentDelayFrames == 200)
    }

    @Test("Convenience init sizes: 4 s and 10 ms at common rates", arguments: [44100.0, 48000.0, 96000.0])
    func convenienceSizes(rate: Double) {
        let dl = OutputDelayLine(sampleRate: rate, channels: 2)
        #expect(dl.maxDelayFrames == Int((4.0 * rate).rounded(.up)))
        #expect(dl.crossfadeFrames == Int(rate * 0.010))
        #expect(dl.channels == 2)
    }

    @Test("Long run in odd chunk sizes matches a reference delay")
    func longRunMatchesReference() {
        let delay = 4801
        let total = 1_000_000
        let dl = OutputDelayLine(maxDelayFrames: 6000, channels: 2, crossfadeFrames: 480)
        dl.setDelay(frames: delay)
        var input = [Float](repeating: 0, count: total * 2)
        var seed: UInt32 = 12345
        for i in 0..<input.count {
            seed = seed &* 1664525 &+ 1013904223
            input[i] = Float(seed >> 8) / Float(1 << 24) * 2 - 1
        }
        let out = Self.run(dl, input, channels: 2, chunks: [1, 7, 512, 4096])
        var mismatches = 0
        for f in 0..<total {
            for c in 0..<2 {
                let expect: Float = f >= delay ? input[(f - delay) * 2 + c] : 0
                if out[f * 2 + c] != expect { mismatches += 1 }
            }
        }
        #expect(mismatches == 0)
    }
}
