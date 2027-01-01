// FineTune/Audio/Sync/OutputSyncPlanner.swift
import Foundation

/// Live facts about one hardware output device, read on the main thread.
nonisolated struct OutputLatencyInfo: Equatable, Sendable {
    let uid: String
    let transport: TransportType
    /// Reported presentation latency in ms.
    let latencyMs: Int
}

/// Result of planning. Value type; pushed from AudioEngine to every tap controller.
nonisolated struct OutputSyncPlan: Equatable, Sendable {
    static let inactive = OutputSyncPlan(isActive: false, delayMsByUID: [:], clampedUIDs: [])

    /// false = original behaviour everywhere (no layouts, stacked aggregates, no added delay).
    let isActive: Bool
    /// Added delay per hardware output UID, 0...OutputDelayLine.maxDelayMs.
    let delayMsByUID: [String: Int]
    /// UIDs whose computed delay hit the 0 or max clamp (UI shows a hint).
    let clampedUIDs: Set<String>
    /// Offsets the user set, kept for apps that play on several outputs without an AirPlay speaker.
    var offsetsMs: [String: Int] = [:]
    /// Gain of outputs without a volume control of their own.
    var gains: [String: Float] = [:]
    /// Real latency of every output, present when a Bluetooth speaker or TV among them was measured. Lets apps that
    /// play on several outputs without an AirPlay speaker line up as well.
    var latencyMsByUID: [String: Int] = [:]
    var measured: Set<String> = []

    /// 0 when inactive or when the UID is not in the plan.
    func delayMs(for uid: String) -> Int {
        guard isActive else { return 0 }
        return delayMsByUID[uid] ?? 0
    }

    func gain(for uid: String) -> Float { gains[uid] ?? 1 }

    /// The part one app needs for the outputs it plays on. With an AirPlay speaker that is the AirPlay alignment.
    /// Without one it is what was measured or set by hand: a slow Bluetooth speaker (an Echo, for example) is brought
    /// in line by delaying the others. An app on a single output is never delayed.
    func forTap(outputs: [String], hasAirPlay: Bool) -> OutputSyncPlan {
        let several = outputs.count > 1
        if hasAirPlay, isActive {
            return OutputSyncPlan(isActive: true, delayMsByUID: delayMsByUID, clampedUIDs: clampedUIDs, gains: several ? gains : [:])
        }
        let useLatency = !measured.isDisjoint(with: outputs)
        let own = Dictionary(outputs.map { ($0, (offsetsMs[$0] ?? 0) - (useLatency ? latencyMsByUID[$0] ?? 0 : 0)) }, uniquingKeysWith: { a, _ in a })
        let ownGains = gains.filter { own[$0.key] != nil }
        guard several, own.values.contains(where: { $0 != 0 }) || !ownGains.isEmpty else { return .inactive }
        // The output that must be earliest gets no delay and the others wait for it.
        let earliest = own.values.min() ?? 0
        return OutputSyncPlan(isActive: true, delayMsByUID: own.mapValues { min($0 - earliest, OutputSyncPlanner.maxDelayMs) },
                              clampedUIDs: [], gains: ownGains)
    }
}

nonisolated enum OutputSyncPlanner {
    static let offsetRangeMs: ClosedRange<Int> = -2000...3000
    static let maxDelayMs: Int = OutputDelayLine.maxDelayMs

    static func clampOffset(_ ms: Int) -> Int {
        min(max(ms, offsetRangeMs.lowerBound), offsetRangeMs.upperBound)
    }

    /// Pure. With no AirPlay output in use (or alignment off) nothing is delayed automatically; `forTap` adds what the
    /// user set by hand.
    static func plan(
        alignmentEnabled: Bool,
        activeOutputs: [OutputLatencyInfo],
        offsetsMs: [String: Int],
        gains: [String: Float] = [:],
        measured: Set<String> = []
    ) -> OutputSyncPlan {
        let active = Set(activeOutputs.map(\.uid))
        // Of every output, also those nothing plays on yet: an app that moves there needs the gain from the first sample.
        let usedGains = gains
        guard alignmentEnabled else {
            return OutputSyncPlan(isActive: false, delayMsByUID: [:], clampedUIDs: [], gains: usedGains)
        }
        let usedOffsets = offsetsMs.filter { active.contains($0.key) && $0.value != 0 }.mapValues(clampOffset)
        let airplay = activeOutputs.filter { $0.transport == .airPlay }
        let usedMeasured = measured.intersection(active)
        let latencies = usedMeasured.isEmpty ? [:] : Dictionary(activeOutputs.map { ($0.uid, $0.latencyMs) }, uniquingKeysWith: { a, _ in a })
        guard !airplay.isEmpty else {
            return OutputSyncPlan(isActive: false, delayMsByUID: [:], clampedUIDs: [], offsetsMs: usedOffsets, gains: usedGains,
                                  latencyMsByUID: latencies, measured: usedMeasured)
        }
        // A measured Bluetooth speaker can be later than the AirPlay speaker; then that one waits too.
        let slowestAirPlay = airplay.map(\.latencyMs).max() ?? 0
        let ref = max(slowestAirPlay, activeOutputs.filter { usedMeasured.contains($0.uid) }.map(\.latencyMs).max() ?? 0)

        var delays: [String: Int] = [:]
        var clamped = Set<String>()
        for o in activeOutputs {
            let base = max(0, ref - (o.transport == .airPlay ? slowestAirPlay : o.latencyMs))
            let raw = base + clampOffset(offsetsMs[o.uid] ?? 0)
            let delay = min(max(raw, 0), maxDelayMs)
            if delay != raw { clamped.insert(o.uid) }
            delays[o.uid] = delay
        }
        return OutputSyncPlan(isActive: true, delayMsByUID: delays, clampedUIDs: clamped, offsetsMs: usedOffsets, gains: usedGains,
                              latencyMsByUID: latencies, measured: usedMeasured)
    }

    /// ms to frames at `sampleRate`, rounded to nearest, never negative.
    static func frames(forMs ms: Int, sampleRate: Double) -> Int {
        guard sampleRate > 0 else { return 0 }
        return max(0, Int((Double(ms) * sampleRate / 1000).rounded()))
    }

    /// Latency frames to ms at `sampleRate` (rate <= 0 gives 0), rounded to nearest.
    static func milliseconds(forFrames frames: UInt32, sampleRate: Double) -> Int {
        guard sampleRate > 0 else { return 0 }
        return Int((Double(frames) / sampleRate * 1000).rounded())
    }
}
