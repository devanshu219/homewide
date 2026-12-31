// FineTune/Audio/Engine/SoundGapLog.swift
import CoreAudio
import Foundation
import os

private nonisolated let logger = Logger(subsystem: "com.devanshu.homewide", category: "SoundGap")

/// Writes a line when macOS says an output of ours missed its deadline, which is heard as a click or a gap.
/// Without it a problem report cannot tell "the sound broke up" from "nothing happened".
nonisolated enum SoundGapLog {
    private struct State {
        var names: [AudioObjectID: String] = [:]
        var total = 0
        var unlogged = 0
        var lastLine = Date.distantPast
    }

    private static let state = OSAllocatedUnfairLock(initialState: State())
    static var total: Int { state.withLock { $0.total } }

    private static func overloadAddress() -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: kAudioDeviceProcessorOverload,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // A plain function, not a block: it holds nothing that could outlive the device.
    private static let listener: AudioObjectPropertyListenerProc = { device, _, _, _ in
        SoundGapLog.record(device)
        return noErr
    }

    static func watch(_ device: AudioObjectID, app: String) {
        state.withLock { $0.names[device] = app }
        var address = overloadAddress()
        AudioObjectAddPropertyListener(device, &address, listener, nil)
    }

    static func unwatch(_ device: AudioObjectID) {
        guard state.withLock({ $0.names.removeValue(forKey: device) }) != nil else { return }
        var address = overloadAddress()
        AudioObjectRemovePropertyListener(device, &address, listener, nil)
    }

    /// One line per ten seconds at most, so a struggling Mac does not fill the log.
    static func record(_ device: AudioObjectID, now: Date = Date()) {
        let line: String? = state.withLock { state in
            state.total += 1
            state.unlogged += 1
            guard now.timeIntervalSince(state.lastLine) >= 10 else { return nil }
            defer { state.unlogged = 0; state.lastLine = now }
            return "Sound gap: \(state.names[device] ?? "an app"), \(state.unlogged) since the last line, \(state.total) since start"
        }
        if let line { logger.warning("\(line)") }
    }
}
