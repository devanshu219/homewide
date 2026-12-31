// FineTune/Audio/Tabs/TabPlayer.swift
import AVFoundation
import os

/// Plays the sound of one browser tab. It runs as a process of its own, because macOS lets Homewide send the sound of
/// a process to other speakers. To the rest of the app the tab is then one more app.
enum TabPlayer {
    static let argument = "--tab-player"

    /// Reads 16-bit stereo samples from standard input until Homewide closes it.
    static func run(sampleRate: Double) -> Never {
        let buffer = TabSoundBuffer(sampleRate: sampleRate)
        let engine = AVAudioEngine()
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)!
        let source = AVAudioSourceNode(format: format) { _, _, frames, list in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard channels.count == 2, let left = channels[0].mData, let right = channels[1].mData else { return noErr }
            buffer.read(Int(frames), left: left.assumingMemoryBound(to: Float.self), right: right.assumingMemoryBound(to: Float.self))
            return noErr
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        // The engine stops by itself when the default speaker changes.
        let observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { _ in
            try? engine.start()
        }
        do { try engine.start() } catch { exit(1) }
        Thread.detachNewThread {
            var rest = Data()
            while true {
                let data = FileHandle.standardInput.availableData
                if data.isEmpty { exit(0) }
                rest.append(data)
                let whole = rest.count / 4 * 4
                rest.prefix(whole).withUnsafeBytes { buffer.write($0.bindMemory(to: Int16.self)) }
                rest = Data(rest.dropFirst(whole))
            }
        }
        withExtendedLifetime((engine, observer)) { RunLoop.main.run() }
        exit(0)
    }
}

/// Holds a little sound, so that a late piece from the browser is not heard as a gap.
final class TabSoundBuffer: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock()
    private var samples: [Float]
    private var readIndex = 0
    private var filled = 0
    private var isFilling = true
    /// Sound to collect before playing, and the most to hold. More than that would only add delay.
    private let start: Int, limit: Int
    private var gaps = 0, reportedGaps = 0, lastWrite = Date.distantPast
    private static let logger = os.Logger(subsystem: Bundle.main.bundleIdentifier ?? "Homewide", category: "TabPlayer")

    init(sampleRate: Double) {
        start = Int(sampleRate * 0.12)
        limit = Int(sampleRate * 0.4)
        samples = [Float](repeating: 0, count: Int(sampleRate) * 2)
    }

    private var capacity: Int { samples.count / 2 }

    func write(_ input: UnsafeBufferPointer<Int16>) {
        lock.lock()
        defer { lock.unlock() }
        let wait = Int(Date().timeIntervalSince(lastWrite) * 1000)
        lastWrite = Date()
        // Written here and not while playing: the sound thread must never wait.
        if gaps != reportedGaps {
            reportedGaps = gaps
            Self.logger.notice("Ran out of sound, \(self.gaps) since start. The browser's last piece took \(wait) ms")
        }
        for frame in max(0, input.count / 2 - capacity)..<max(0, input.count / 2) {
            let at = (readIndex + filled) % capacity * 2
            samples[at] = Float(input[frame * 2]) / 32768
            samples[at + 1] = Float(input[frame * 2 + 1]) / 32768
            if filled < capacity { filled += 1 } else { readIndex = (readIndex + 1) % capacity }
        }
        // The browser's clock runs a little faster than the speaker's: drop the oldest sound now and then.
        if filled > limit {
            Self.logger.notice("Dropped \(self.filled - self.start) samples that came too fast")
            readIndex = (readIndex + filled - start) % capacity
            filled = start
        }
    }

    func read(_ frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>) {
        lock.lock()
        defer { lock.unlock() }
        if isFilling, filled >= start { isFilling = false }
        for frame in 0..<frames {
            guard !isFilling, filled > 0 else {
                if !isFilling { gaps += 1 }
                isFilling = true
                left[frame] = 0
                right[frame] = 0
                continue
            }
            left[frame] = samples[readIndex * 2]
            right[frame] = samples[readIndex * 2 + 1]
            readIndex = (readIndex + 1) % capacity
            filled -= 1
        }
    }
}
