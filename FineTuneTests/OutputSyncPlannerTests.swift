// FineTuneTests/OutputSyncPlannerTests.swift
import Testing
@testable import FineTune

@Suite("OutputSyncPlanner")
struct OutputSyncPlannerTests {
    private let homePod = OutputLatencyInfo(uid: "pod", transport: .airPlay, latencyMs: 500)
    private let mac = OutputLatencyInfo(uid: "mac", transport: .builtIn, latencyMs: 10)

    @Test("Alignment disabled gives inactive")
    func disabled() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: false, activeOutputs: [homePod, mac], offsetsMs: [:])
        #expect(p == .inactive)
        #expect(p.isActive == false)
    }

    @Test("No AirPlay output means no automatic delay; offsets are kept for apps on several outputs")
    func noAirPlay() {
        let usb = OutputLatencyInfo(uid: "usb", transport: .usb, latencyMs: 30)
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [mac, usb], offsetsMs: ["mac": 200, "usb": -50])
        #expect(!p.isActive && p.offsetsMs == ["mac": 200, "usb": -50])
        #expect(p.delayMs(for: "mac") == 0)
        #expect(p.delayMs(for: "usb") == 0)
        let empty = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [], offsetsMs: [:])
        #expect(empty == .inactive)
    }

    @Test("AirPlay 500 + built-in 10 gives 0 / 490")
    func basic() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, mac], offsetsMs: [:])
        #expect(p.isActive)
        #expect(p.delayMs(for: "pod") == 0)
        #expect(p.delayMs(for: "mac") == 490)
        #expect(p.clampedUIDs.isEmpty)
        #expect(p.delayMs(for: "unknown") == 0)
    }

    @Test("AirPlay alone is active with zero delay")
    func airPlayAlone() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod], offsetsMs: [:])
        #expect(p.isActive)
        #expect(p.delayMs(for: "pod") == 0)
    }

    @Test("Offsets add to both kinds")
    func offsets() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, mac],
                                       offsetsMs: ["pod": 120, "mac": -90])
        #expect(p.delayMs(for: "pod") == 120)
        #expect(p.delayMs(for: "mac") == 400)
    }

    @Test("Negative AirPlay offset clamps to 0 and is marked clamped")
    func negativeAirPlay() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, mac], offsetsMs: ["pod": -300])
        #expect(p.delayMs(for: "pod") == 0)
        #expect(p.clampedUIDs == ["pod"])
    }

    @Test("Offset more negative than base clamps non-AirPlay to 0")
    func negativeBeyondBase() {
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, mac], offsetsMs: ["mac": -500])
        #expect(p.delayMs(for: "mac") == 0)
        #expect(p.clampedUIDs == ["mac"])
    }

    @Test("The 4000 cap is applied and marked clamped")
    func cap() {
        let slow = OutputLatencyInfo(uid: "pod", transport: .airPlay, latencyMs: 3900)
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [slow, mac], offsetsMs: ["mac": 3000])
        #expect(p.delayMs(for: "mac") == 4000)
        #expect(p.clampedUIDs == ["mac"])
        let p2 = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod], offsetsMs: ["pod": 99999])
        #expect(p2.delayMs(for: "pod") == 3000)   // offset itself is clamped to 3000, not the total
    }

    @Test("Two AirPlay devices: reference is the larger latency")
    func twoAirPlay() {
        let pod2 = OutputLatencyInfo(uid: "pod2", transport: .airPlay, latencyMs: 520)
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, pod2, mac], offsetsMs: [:])
        #expect(p.delayMs(for: "pod") == 0)
        #expect(p.delayMs(for: "pod2") == 0)
        #expect(p.delayMs(for: "mac") == 510)
    }

    @Test("Bluetooth with reported latency 200 gets ref minus 200")
    func bluetooth() {
        let bt = OutputLatencyInfo(uid: "bt", transport: .bluetooth, latencyMs: 200)
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, bt], offsetsMs: [:])
        #expect(p.delayMs(for: "bt") == 300)
    }

    @Test("Non-AirPlay slower than the reference gets 0, not negative")
    func slowerThanRef() {
        let slow = OutputLatencyInfo(uid: "bt", transport: .bluetooth, latencyMs: 800)
        let p = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, slow], offsetsMs: [:])
        #expect(p.delayMs(for: "bt") == 0)
        #expect(p.clampedUIDs.isEmpty)
    }

    @Test("clampOffset bounds")
    func clampOffset() {
        #expect(OutputSyncPlanner.clampOffset(-2001) == -2000)
        #expect(OutputSyncPlanner.clampOffset(-500) == -500)
        #expect(OutputSyncPlanner.clampOffset(0) == 0)
        #expect(OutputSyncPlanner.clampOffset(3000) == 3000)
        #expect(OutputSyncPlanner.clampOffset(3001) == 3000)
        #expect(OutputSyncPlanner.maxDelayMs == 4000)
    }

    @Test("Frame and millisecond conversions round to nearest")
    func conversions() {
        #expect(OutputSyncPlanner.frames(forMs: 500, sampleRate: 48000) == 24000)
        #expect(OutputSyncPlanner.frames(forMs: 490, sampleRate: 44100) == 21609)
        #expect(OutputSyncPlanner.frames(forMs: 1, sampleRate: 44100) == 44)      // 44.1 -> 44
        #expect(OutputSyncPlanner.frames(forMs: 0, sampleRate: 48000) == 0)
        #expect(OutputSyncPlanner.frames(forMs: -10, sampleRate: 48000) == 0)
        #expect(OutputSyncPlanner.frames(forMs: 100, sampleRate: 0) == 0)
        #expect(OutputSyncPlanner.milliseconds(forFrames: 24000, sampleRate: 48000) == 500)
        #expect(OutputSyncPlanner.milliseconds(forFrames: 441, sampleRate: 44100) == 10)
        #expect(OutputSyncPlanner.milliseconds(forFrames: 100, sampleRate: 0) == 0)
        #expect(OutputSyncPlanner.milliseconds(forFrames: 1, sampleRate: 48000) == 0)    // 0.02 ms
    }

    @Test("Equal inputs give equal plans")
    func stable() {
        let a = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [homePod, mac], offsetsMs: ["mac": 5])
        let b = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [mac, homePod], offsetsMs: ["mac": 5])
        #expect(a == b)
    }

    // MARK: - Measured speakers

    private let macOut = OutputLatencyInfo(uid: "mac", transport: .builtIn, latencyMs: 10)
    private let echo = OutputLatencyInfo(uid: "echo", transport: .bluetooth, latencyMs: 410)
    private let tv = OutputLatencyInfo(uid: "tv", transport: .hdmi, latencyMs: 90)
    private func pod(_ ms: Int) -> OutputLatencyInfo { OutputLatencyInfo(uid: "pod", transport: .airPlay, latencyMs: ms) }

    @Test("Mac, TV and Echo without a HomePod wait for the slowest measured speaker")
    func measuredWithoutAirPlay() {
        let plan = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [macOut, echo, tv], offsetsMs: [:], measured: ["echo", "tv"])
        #expect(plan.forTap(outputs: ["mac", "echo", "tv"], hasAirPlay: false).delayMsByUID == ["mac": 400, "echo": 0, "tv": 320])
        #expect(plan.forTap(outputs: ["mac", "tv"], hasAirPlay: false).delayMsByUID == ["mac": 80, "tv": 0])
        #expect(plan.forTap(outputs: ["mac"], hasAirPlay: false) == .inactive)
    }

    @Test("An Echo slower than the HomePod makes the HomePod wait; a faster one waits itself")
    func measuredWithAirPlay() {
        let slow = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [macOut, echo, pod(360)], offsetsMs: [:], measured: ["echo", "pod"])
        #expect(slow.delayMsByUID == ["mac": 400, "echo": 0, "pod": 50])
        let fast = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [macOut, echo, pod(500)], offsetsMs: [:], measured: ["echo", "pod"])
        #expect(fast.delayMsByUID == ["mac": 490, "echo": 90, "pod": 0])
    }

    @Test("A Bluetooth speaker that was not measured changes nothing, and an offset by hand adds to a measurement")
    func unmeasuredAndOffset() {
        let none = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [macOut, echo], offsetsMs: [:])
        #expect(none.forTap(outputs: ["mac", "echo"], hasAirPlay: false) == .inactive)
        let both = OutputSyncPlanner.plan(alignmentEnabled: true, activeOutputs: [macOut, echo], offsetsMs: ["echo": -50], measured: ["echo"])
        #expect(both.forTap(outputs: ["mac", "echo"], hasAirPlay: false).delayMsByUID == ["mac": 450, "echo": 0])
    }
}
