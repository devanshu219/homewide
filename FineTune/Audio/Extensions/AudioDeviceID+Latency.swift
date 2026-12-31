// FineTune/Audio/Extensions/AudioDeviceID+Latency.swift
import AudioToolbox
import Foundation

// MARK: - Output Latency

nonisolated extension AudioDeviceID {
    /// Output-scope presentation latency in frames:
    /// kAudioDevicePropertyLatency + kAudioDevicePropertySafetyOffset
    /// + kAudioStreamPropertyLatency of the first output stream. Missing properties count as 0.
    func readOutputLatencyFrames() -> UInt32 {
        let deviceLatency: UInt32 = (try? read(kAudioDevicePropertyLatency, scope: .output, defaultValue: UInt32(0))) ?? 0
        let safety: UInt32 = (try? read(kAudioDevicePropertySafetyOffset, scope: .output, defaultValue: UInt32(0))) ?? 0

        var streamLatency: UInt32 = 0
        if let first = firstOutputStreamObject() {
            streamLatency = (try? first.read(kAudioStreamPropertyLatency, defaultValue: UInt32(0))) ?? 0
        }

        // Saturating adds: a misbehaving driver must not trap the app.
        let partial = deviceLatency.addingReportingOverflow(safety)
        let total = partial.partialValue.addingReportingOverflow(streamLatency)
        return partial.overflow || total.overflow ? UInt32.max : total.partialValue
    }

    /// First output stream object, read without the empty-array hazard of `readArray`.
    private func firstOutputStreamObject() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: kAudioObjectPropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr,
              size >= UInt32(MemoryLayout<AudioObjectID>.size) else { return nil }
        var streams = [AudioObjectID](repeating: AudioObjectID(kAudioObjectUnknown), count: Int(size) / MemoryLayout<AudioObjectID>.size)
        var readSize = size
        let err = streams.withUnsafeMutableBufferPointer { buf in
            AudioObjectGetPropertyData(self, &address, 0, nil, &readSize, buf.baseAddress!)
        }
        guard err == noErr, let first = streams.first, first != AudioObjectID(kAudioObjectUnknown) else { return nil }
        return first
    }

    /// `readOutputLatencyFrames()` converted at the nominal sample rate (48000 if unreadable), rounded to ms.
    func readOutputLatencyMs() -> Int {
        let frames = readOutputLatencyFrames()
        let rate = (try? readNominalSampleRate()) ?? 48000
        guard rate > 0 else { return 0 }
        return Int((Double(frames) / rate * 1000).rounded())
    }

    /// kAudioHardwarePropertyTranslateUIDToDevice; nil when the UID is unknown.
    static func fromUID(_ uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var cfUID = uid as CFString
        let err = withUnsafeMutablePointer(to: &cfUID) { uidPtr in
            AudioObjectGetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &address,
                UInt32(MemoryLayout<CFString>.size),
                uidPtr,
                &size,
                &deviceID
            )
        }
        guard err == noErr, deviceID != AudioDeviceID(kAudioObjectUnknown) else { return nil }
        return deviceID
    }
}
