// FineTune/Audio/Sync/OutputSyncLayout.swift
import AudioToolbox
import Foundation
import Synchronization

/// Which sub-device feeds one output stream of the aggregate, and on which channels.
nonisolated struct OutputStreamRoute: Equatable, Sendable {
    /// Index into `subDeviceUIDs`, or -1 for a stream that must stay silent.
    let subDeviceIndex: Int
    /// Channel indices within that stream for the stereo pair (clamped to the stream's channels at render time).
    let left: Int
    let right: Int
}

/// Volume of one output, ramped over a buffer so a moving slider does not click. RT-safe.
nonisolated final class OutputGain: @unchecked Sendable {
    private let target = Atomic<UInt32>(Float(1).bitPattern)
    // Audio-thread state. The first buffer starts at the target.
    private var current: Float = 1
    private var primed = false

    /// Any thread.
    func set(_ gain: Float) { target.store(max(0, min(1, gain)).bitPattern, ordering: .relaxed) }

    /// Audio thread.
    @inline(__always) func process(_ samples: UnsafeMutablePointer<Float>, frames: Int, channels: Int) {
        let goal = Float(bitPattern: target.load(ordering: .relaxed))
        if !primed { primed = true; current = goal }
        guard frames > 0, goal != 1 || current != 1 else { return }
        let step = (goal - current) / Float(frames)
        for f in 0..<frames {
            let gain = current + step * Float(f + 1)
            for c in 0..<channels { samples[f * channels + c] *= gain }
        }
        current = goal
    }
}

/// Real-time data for one aggregate (one IOProc). Built on the main thread before `AudioDeviceStart`,
/// never mutated structurally afterwards; only the delay targets change.
nonisolated final class OutputSyncLayout: @unchecked Sendable {
    static let scratchCapacityFrames = 16384

    // Main-thread facts
    let subDeviceUIDs: [String]
    let sampleRate: Double
    let channels: Int
    let routes: [OutputStreamRoute]
    let isDegraded: Bool

    // RT-visible storage (allocated in init, fixed size)
    let scratch: UnsafeMutablePointer<Float>
    let scratchList: UnsafeMutableAudioBufferListPointer
    let deviceOut: UnsafeMutablePointer<Float>
    let lineTable: UnsafeMutablePointer<Unmanaged<OutputDelayLine>>
    let routeTable: UnsafeMutablePointer<OutputStreamRoute>
    private let ownedLines: [OutputDelayLine]       // keeps lines alive; main thread only
    private var appliedMs: [Int]                    // main thread only
    private let ownedGains: [OutputGain]            // keeps gains alive; main thread only
    let gainTable: UnsafeMutablePointer<Unmanaged<OutputGain>>

    init(subDeviceUIDs: [String], routes: [OutputStreamRoute], sampleRate: Double, channels: Int, isDegraded: Bool) {
        precondition(channels > 0)
        self.subDeviceUIDs = subDeviceUIDs
        self.routes = routes
        self.sampleRate = sampleRate
        self.channels = channels
        self.isDegraded = isDegraded

        let cap = Self.scratchCapacityFrames
        let n = subDeviceUIDs.count
        scratch = .allocate(capacity: cap * channels)
        scratch.initialize(repeating: 0, count: cap * channels)
        scratchList = AudioBufferList.allocate(maximumBuffers: 1)
        scratchList[0] = AudioBuffer(mNumberChannels: UInt32(channels),
                                     mDataByteSize: UInt32(cap * channels * MemoryLayout<Float>.size),
                                     mData: UnsafeMutableRawPointer(scratch))
        deviceOut = .allocate(capacity: max(1, n * cap * channels))
        deviceOut.initialize(repeating: 0, count: max(1, n * cap * channels))

        let lines = (0..<n).map { _ in OutputDelayLine(sampleRate: sampleRate, channels: channels) }
        ownedLines = lines
        lineTable = .allocate(capacity: max(1, n))
        for (i, l) in lines.enumerated() { (lineTable + i).initialize(to: Unmanaged.passUnretained(l)) }
        let gains = (0..<n).map { _ in OutputGain() }
        ownedGains = gains
        gainTable = .allocate(capacity: max(1, n))
        for (i, g) in gains.enumerated() { (gainTable + i).initialize(to: Unmanaged.passUnretained(g)) }
        routeTable = .allocate(capacity: max(1, routes.count))
        for (i, r) in routes.enumerated() { (routeTable + i).initialize(to: r) }
        appliedMs = Array(repeating: 0, count: n)
    }

    deinit {
        scratch.deallocate()
        scratchList.unsafeMutablePointer.deallocate()
        deviceOut.deallocate()
        lineTable.deallocate()
        routeTable.deallocate()
        gainTable.deallocate()
    }

    /// Main thread. Converts plan ms to frames at `sampleRate` and stores each line's target atomically.
    func apply(_ plan: OutputSyncPlan) {
        for (i, uid) in subDeviceUIDs.enumerated() {
            let ms = plan.delayMs(for: uid)
            appliedMs[i] = ms
            ownedLines[i].setDelay(frames: OutputSyncPlanner.frames(forMs: ms, sampleRate: sampleRate))
            ownedGains[i].set(plan.gain(for: uid))
        }
    }

    /// Main thread. Volume of one output, applied within one buffer.
    func setGain(_ gain: Float, for uid: String) {
        guard let i = subDeviceUIDs.firstIndex(of: uid) else { return }
        ownedGains[i].set(gain)
    }

    /// Main thread, for UI/diagnostics.
    func requestedDelayMs(forSubDevice index: Int) -> Int {
        appliedMs.indices.contains(index) ? appliedMs[index] : 0
    }

    /// Audio thread. Prepares scratchList[0].mDataByteSize for `frames` frames.
    /// Returns false when the frames exceed scratch capacity.
    @inline(__always) func prepareScratch(frames: Int) -> Bool {
        guard frames >= 0, frames <= Self.scratchCapacityFrames else { return false }
        scratchList[0].mDataByteSize = UInt32(frames * channels * MemoryLayout<Float>.size)
        return true
    }

    /// Audio thread. Runs every sub-device's delay line once over the rendered scratch, then writes each
    /// output stream from its sub-device's delayed copy. Allocation-free, lock-free.
    @inline(__always) func fanOut(frames: Int, to outputBuffers: UnsafeMutableAudioBufferListPointer) {
        let ch = channels
        let cap = Self.scratchCapacityFrames
        let n = subDeviceUIDs.count
        let ok = frames >= 0 && frames <= cap
        let frameCount = ok ? frames : 0

        if ok {
            for i in 0..<n {
                lineTable[i].takeUnretainedValue().process(
                    UnsafePointer(scratch), deviceOut + i * cap * ch, frames: frameCount)
                gainTable[i].takeUnretainedValue().process(deviceOut + i * cap * ch, frames: frameCount, channels: ch)
            }
        }

        for b in 0..<outputBuffers.count {
            let buf = outputBuffers[b]
            guard let raw = buf.mData else { continue }
            let byteSize = Int(buf.mDataByteSize)
            memset(raw, 0, byteSize)
            guard ok, b < routes.count else { continue }
            let route = routeTable[b]
            guard route.subDeviceIndex >= 0, route.subDeviceIndex < n else { continue }
            let outCh = Int(buf.mNumberChannels)
            guard outCh > 0 else { continue }
            let availFrames = byteSize / (outCh * MemoryLayout<Float>.size)
            let count = min(frameCount, availFrames)
            let src = deviceOut + route.subDeviceIndex * cap * ch
            let dst = raw.assumingMemoryBound(to: Float.self)
            let l = min(max(route.left, 0), outCh - 1)
            let r = min(max(route.right, 0), outCh - 1)
            if ch >= 2 {
                if l == r {
                    for f in 0..<count { dst[f * outCh + l] = 0.5 * (src[f * ch] + src[f * ch + 1]) }
                } else {
                    for f in 0..<count {
                        dst[f * outCh + l] = src[f * ch]
                        dst[f * outCh + r] = src[f * ch + 1]
                    }
                }
            } else {
                for f in 0..<count {
                    dst[f * outCh + l] = src[f]
                    if r != l { dst[f * outCh + r] = src[f] }
                }
            }
        }
    }

    /// Pure, main thread. Builds the routes for an aggregate (see DESIGN-AIRPLAY-SYNC.md 2.3).
    static func makeRoutes(
        perSubDeviceOutputStreams: [Int],
        perSubDevicePreferredStereo: [(left: Int, right: Int)],
        aggregateOutputStreamCount: Int,
        isStacked: Bool,
        aggregateStreamOwners: [Int]? = nil
    ) -> (routes: [OutputStreamRoute], isDegraded: Bool) {
        let total = max(0, aggregateOutputStreamCount)
        // Owner-based mapping (when the HAL reveals which sub-device owns each aggregate stream):
        // does not rely on streams being ordered like the sub-device list.
        if !isStacked, let owners = aggregateStreamOwners, owners.count == total, total > 0,
           owners.allSatisfy({ $0 >= 0 && $0 < perSubDeviceOutputStreams.count }) {
            var seen = Set<Int>()
            var routes: [OutputStreamRoute] = []
            for owner in owners {
                if seen.insert(owner).inserted {
                    var pair = (left: 0, right: 1)
                    if perSubDeviceOutputStreams[owner] == 1, owner < perSubDevicePreferredStereo.count {
                        let p = perSubDevicePreferredStereo[owner]
                        if p.left >= 0, p.right >= 0 { pair = p }
                    }
                    routes.append(OutputStreamRoute(subDeviceIndex: owner, left: pair.left, right: pair.right))
                } else {
                    routes.append(OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1))
                }
            }
            return (routes, false)
        }
        if isStacked {
            guard total > 0 else { return ([], false) }
            var r = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1)]
            r += Array(repeating: OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1), count: total - 1)
            return (r, false)
        }
        let counts = perSubDeviceOutputStreams.map { max(0, $0) }
        if counts.reduce(0, +) != total {
            return (Array(repeating: OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1), count: total), true)
        }
        var routes: [OutputStreamRoute] = []
        for (i, c) in counts.enumerated() {
            for s in 0..<c {
                if s == 0 {
                    var pair = (left: 0, right: 1)
                    if c == 1, i < perSubDevicePreferredStereo.count {
                        let p = perSubDevicePreferredStereo[i]
                        if p.left >= 0, p.right >= 0 { pair = p }
                    }
                    routes.append(OutputStreamRoute(subDeviceIndex: i, left: pair.left, right: pair.right))
                } else {
                    routes.append(OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1))
                }
            }
        }
        return (routes, false)
    }
}
