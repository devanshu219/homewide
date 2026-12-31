// FineTuneTests/OutputSyncLayoutTests.swift
import Testing
import AudioToolbox
@testable import FineTune

@Suite("OutputSyncLayout")
struct OutputSyncLayoutTests {

    // MARK: makeRoutes

    @Test("Stacked: stream 0 -> sub-device 0, the rest silent")
    func stacked() {
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [1, 1], perSubDevicePreferredStereo: [(2, 3), (0, 1)],
                                            aggregateOutputStreamCount: 2, isStacked: true)
        #expect(r.isDegraded == false)
        #expect(r.routes == [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1),
                             OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1)])
    }

    @Test("Non-stacked [1,1] uses each device's preferred pair")
    func nonStackedOneOne() {
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [1, 1], perSubDevicePreferredStereo: [(2, 3), (0, 1)],
                                            aggregateOutputStreamCount: 2, isStacked: false)
        #expect(r.isDegraded == false)
        #expect(r.routes == [OutputStreamRoute(subDeviceIndex: 0, left: 2, right: 3),
                             OutputStreamRoute(subDeviceIndex: 1, left: 0, right: 1)])
    }

    @Test("Non-stacked [2,1]: multi-stream device feeds first stream on (0,1), second is silent")
    func nonStackedTwoOne() {
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [2, 1], perSubDevicePreferredStereo: [(2, 3), (4, 5)],
                                            aggregateOutputStreamCount: 3, isStacked: false)
        #expect(r.isDegraded == false)
        #expect(r.routes == [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1),
                             OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1),
                             OutputStreamRoute(subDeviceIndex: 1, left: 4, right: 5)])
    }

    @Test("Mismatched stream sum is degraded and every stream gets sub-device 0")
    func degraded() {
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [1, 1], perSubDevicePreferredStereo: [(0, 1), (0, 1)],
                                            aggregateOutputStreamCount: 3, isStacked: false)
        #expect(r.isDegraded)
        #expect(r.routes.count == 3)
        #expect(r.routes.allSatisfy { $0 == OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1) })
    }

    @Test("Zero-stream aggregate gives no routes")
    func zeroStreams() {
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [], perSubDevicePreferredStereo: [],
                                            aggregateOutputStreamCount: 0, isStacked: true)
        #expect(r.routes.isEmpty)
    }

    // MARK: fanOut helpers

    private nonisolated final class Buffers: @unchecked Sendable {
        let list: UnsafeMutableAudioBufferListPointer
        let storage: [UnsafeMutablePointer<Float>]
        let channels: [Int]
        let frames: Int
        init(channels: [Int], frames: Int) {
            self.channels = channels
            self.frames = frames
            list = AudioBufferList.allocate(maximumBuffers: channels.count)
            var s: [UnsafeMutablePointer<Float>] = []
            for (i, c) in channels.enumerated() {
                let p = UnsafeMutablePointer<Float>.allocate(capacity: frames * c)
                p.initialize(repeating: 99, count: frames * c)   // garbage that must be overwritten/zeroed
                s.append(p)
                list[i] = AudioBuffer(mNumberChannels: UInt32(c), mDataByteSize: UInt32(frames * c * 4), mData: UnsafeMutableRawPointer(p))
            }
            storage = s
        }
        func sample(_ buf: Int, frame: Int, channel: Int) -> Float { storage[buf][frame * channels[buf] + channel] }
        deinit {
            storage.forEach { $0.deallocate() }
            list.unsafeMutablePointer.deallocate()
        }
    }

    private func fillScratch(_ layout: OutputSyncLayout, frames: Int, value: (Int) -> (Float, Float)) {
        for f in 0..<frames {
            let (l, r) = value(f)
            layout.scratch[f * 2] = l
            layout.scratch[f * 2 + 1] = r
        }
    }

    @Test("fanOut: the volume of one output leaves the others alone, and a change is ramped")
    func fanOutGain() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1),
                      OutputStreamRoute(subDeviceIndex: 1, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["mac", "tv"], routes: routes, sampleRate: 1000, channels: 2, isDegraded: false)
        layout.apply(OutputSyncPlan(isActive: true, delayMsByUID: ["mac": 0, "tv": 0], clampedUIDs: [], gains: ["tv": 0.5]))
        let frames = 10
        let bufs = Buffers(channels: [2, 2], frames: frames)
        func render() {
            #expect(layout.prepareScratch(frames: frames))
            fillScratch(layout, frames: frames) { _ in (1, 1) }
            layout.fanOut(frames: frames, to: bufs.list)
        }
        render()
        #expect(bufs.sample(0, frame: 0, channel: 0) == 1 && bufs.sample(1, frame: 0, channel: 1) == 0.5)
        layout.setGain(0, for: "tv")
        render()
        #expect(bufs.sample(1, frame: 0, channel: 0) > 0.4 && abs(bufs.sample(1, frame: frames - 1, channel: 0)) < 0.0001)
        render()
        #expect(bufs.sample(0, frame: 5, channel: 0) == 1 && bufs.sample(1, frame: 5, channel: 0) == 0)
    }

    @Test("fanOut: each stream gets its own delay")
    func fanOutDelays() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1),
                      OutputStreamRoute(subDeviceIndex: 1, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["mac", "pod"], routes: routes, sampleRate: 1000, channels: 2, isDegraded: false)
        // 1 kHz layout rate -> 1 ms = 1 frame.
        layout.apply(OutputSyncPlan(isActive: true, delayMsByUID: ["mac": 5, "pod": 0], clampedUIDs: []))
        #expect(layout.requestedDelayMs(forSubDevice: 0) == 5)
        #expect(layout.requestedDelayMs(forSubDevice: 1) == 0)
        #expect(layout.requestedDelayMs(forSubDevice: 9) == 0)

        let frames = 32
        let bufs = Buffers(channels: [2, 2], frames: frames)
        #expect(layout.prepareScratch(frames: frames))
        fillScratch(layout, frames: frames) { f in (f == 0 ? 1 : 0, f == 0 ? -1 : 0) }
        layout.fanOut(frames: frames, to: bufs.list)
        for f in 0..<frames {
            #expect(bufs.sample(0, frame: f, channel: 0) == (f == 5 ? 1 : 0))
            #expect(bufs.sample(0, frame: f, channel: 1) == (f == 5 ? -1 : 0))
            #expect(bufs.sample(1, frame: f, channel: 0) == (f == 0 ? 1 : 0))
            #expect(bufs.sample(1, frame: f, channel: 1) == (f == 0 ? -1 : 0))
        }
    }

    @Test("fanOut: stereo lands on the preferred pair of a 4-channel stream, other channels are zero")
    func fanOutPreferredPair() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 2, right: 3)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["multi"], routes: routes, sampleRate: 48000, channels: 2, isDegraded: false)
        let frames = 16
        let bufs = Buffers(channels: [4], frames: frames)
        _ = layout.prepareScratch(frames: frames)
        fillScratch(layout, frames: frames) { _ in (0.25, -0.5) }
        layout.fanOut(frames: frames, to: bufs.list)
        for f in 0..<frames {
            #expect(bufs.sample(0, frame: f, channel: 0) == 0)
            #expect(bufs.sample(0, frame: f, channel: 1) == 0)
            #expect(bufs.sample(0, frame: f, channel: 2) == 0.25)
            #expect(bufs.sample(0, frame: f, channel: 3) == -0.5)
        }
    }

    @Test("fanOut: silent routes and surplus streams are zeroed")
    func fanOutSilent() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1),
                      OutputStreamRoute(subDeviceIndex: -1, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["a"], routes: routes, sampleRate: 48000, channels: 2, isDegraded: false)
        let frames = 8
        let bufs = Buffers(channels: [2, 2, 2], frames: frames)   // third stream has no route
        _ = layout.prepareScratch(frames: frames)
        fillScratch(layout, frames: frames) { _ in (1, 1) }
        layout.fanOut(frames: frames, to: bufs.list)
        for f in 0..<frames {
            #expect(bufs.sample(0, frame: f, channel: 0) == 1)
            for b in 1...2 { for c in 0..<2 { #expect(bufs.sample(b, frame: f, channel: c) == 0) } }
        }
    }

    @Test("fanOut: frames beyond `frames` are zeroed")
    func fanOutTail() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["a"], routes: routes, sampleRate: 48000, channels: 2, isDegraded: false)
        let bufs = Buffers(channels: [2], frames: 16)
        _ = layout.prepareScratch(frames: 10)
        fillScratch(layout, frames: 10) { _ in (1, 1) }
        layout.fanOut(frames: 10, to: bufs.list)
        for f in 0..<10 { #expect(bufs.sample(0, frame: f, channel: 0) == 1) }
        for f in 10..<16 { #expect(bufs.sample(0, frame: f, channel: 0) == 0 && bufs.sample(0, frame: f, channel: 1) == 0) }
    }

    @Test("fanOut: mono stream receives the average of L and R")
    func fanOutMono() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["a"], routes: routes, sampleRate: 48000, channels: 2, isDegraded: false)
        let bufs = Buffers(channels: [1], frames: 4)
        _ = layout.prepareScratch(frames: 4)
        fillScratch(layout, frames: 4) { _ in (1, 0) }
        layout.fanOut(frames: 4, to: bufs.list)
        for f in 0..<4 { #expect(bufs.sample(0, frame: f, channel: 0) == 0.5) }
    }

    @Test("fanOut over capacity zeroes every output buffer")
    func fanOutOverCapacity() {
        let routes = [OutputStreamRoute(subDeviceIndex: 0, left: 0, right: 1)]
        let layout = OutputSyncLayout(subDeviceUIDs: ["a"], routes: routes, sampleRate: 48000, channels: 2, isDegraded: false)
        let bufs = Buffers(channels: [2], frames: 8)
        layout.fanOut(frames: OutputSyncLayout.scratchCapacityFrames + 1, to: bufs.list)
        for f in 0..<8 { #expect(bufs.sample(0, frame: f, channel: 0) == 0) }
    }

    @Test("prepareScratch bounds and byte size")
    func prepareScratch() {
        let layout = OutputSyncLayout(subDeviceUIDs: ["a"], routes: [], sampleRate: 48000, channels: 2, isDegraded: false)
        #expect(layout.prepareScratch(frames: 512))
        #expect(layout.scratchList[0].mDataByteSize == 512 * 2 * 4)
        #expect(layout.scratchList[0].mNumberChannels == 2)
        #expect(layout.prepareScratch(frames: OutputSyncLayout.scratchCapacityFrames))
        #expect(layout.prepareScratch(frames: OutputSyncLayout.scratchCapacityFrames + 1) == false)
        #expect(layout.prepareScratch(frames: -1) == false)
    }

    @Test("apply converts ms using the layout rate; inactive plan resets to zero")
    func applyUsesLayoutRate() {
        let layout = OutputSyncLayout(subDeviceUIDs: ["pod", "mac"], routes: [], sampleRate: 44100, channels: 2, isDegraded: false)
        layout.apply(OutputSyncPlan(isActive: true, delayMsByUID: ["mac": 490], clampedUIDs: []))
        #expect(layout.requestedDelayMs(forSubDevice: 1) == 490)
        let line = layout.lineTable[1].takeUnretainedValue()
        #expect(line.requestedDelayFrames == 21609)
        layout.apply(.inactive)
        #expect(line.requestedDelayFrames == 0)
        #expect(layout.requestedDelayMs(forSubDevice: 1) == 0)
    }

    @Test("Stream owners override list order")
    func ownersOverrideOrder() {
        // Aggregate streams arrive HomePod-first even though sub-device 0 is the Mac.
        let r = OutputSyncLayout.makeRoutes(perSubDeviceOutputStreams: [1, 1], perSubDevicePreferredStereo: [(2, 3), (0, 1)],
                                            aggregateOutputStreamCount: 2, isStacked: false, aggregateStreamOwners: [1, 0])
        #expect(r.isDegraded == false)
        #expect(r.routes.map(\.subDeviceIndex) == [1, 0])
        #expect(r.routes[1].left == 2 && r.routes[1].right == 3)
    }
}
