// FineTune/Audio/Engine/GroupVolume.swift
import AudioToolbox
import Foundation

/// Moves outputs that play together by the same step, so the balance the user set between them stays. An output that
/// reaches silence or full volume first remembers how far it was pushed, and comes back to the same balance.
nonisolated struct GroupVolumeBalance {
    private var pushed: [AudioDeviceID: (wanted: Double, applied: Double)] = [:]

    /// New slider position for one output. `remembers` is false when the leading output could not move itself: then
    /// there is no balance to return to, and repeated presses must not pile up.
    mutating func next(for id: AudioDeviceID, current: Double, delta: Double, remembers: Bool) -> Double {
        // Any other change of this output (its own slider, for example) makes the memory void.
        let base = pushed[id].flatMap { abs($0.applied - current) < 0.02 ? $0.wanted : nil } ?? current
        let wanted = min(2, max(-1, base + delta))
        let applied = min(1, max(0, wanted))
        pushed[id] = remembers ? (wanted, applied) : nil
        return applied
    }
}

/// Tells a volume change made in macOS (Control Center, System Settings, Siri, a key this app does not catch) from the
/// echo of this app's own write and from an output that is still finding its volume after it connected.
nonisolated struct ExternalVolumeFilter {
    static let ownWriteEcho: TimeInterval = 1
    static let settling: TimeInterval = 4

    private var ownWrites: [AudioDeviceID: Date] = [:]
    private var appeared: [AudioDeviceID: Date] = [:]

    mutating func noteOwnWrite(_ id: AudioDeviceID, at now: Date = Date()) { ownWrites[id] = now }
    mutating func noteAppeared(_ id: AudioDeviceID, at now: Date = Date()) { appeared[id] = now }
    mutating func forget(_ id: AudioDeviceID) { ownWrites[id] = nil; appeared[id] = nil }

    func isExternal(_ id: AudioDeviceID, at now: Date = Date()) -> Bool {
        if let write = ownWrites[id], now.timeIntervalSince(write) < Self.ownWriteEcho { return false }
        if let start = appeared[id], now.timeIntervalSince(start) < Self.settling { return false }
        return true
    }
}
