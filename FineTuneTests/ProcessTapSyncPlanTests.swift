// FineTuneTests/ProcessTapSyncPlanTests.swift
//
// Hardware-free tests for the AirPlay-sync decisions inside ProcessTapController.

import Testing
@testable import FineTune

@Suite("ProcessTapController — AirPlay sync decisions")
struct ProcessTapSyncPlanTests {

    private let active = OutputSyncPlan(isActive: true, delayMsByUID: ["speakers": 490, "homepod": 0], clampedUIDs: [])

    @Test("Sync aggregate keeps only the single trailing tap input")
    func syncKeepsOnlyTapInput() {
        // Non-stacked aggregate with 4 output streams: the tap is ONE trailing input.
        let flags = ProcessTapController.inputStreamUsageFlags(inputCount: 5, outputCount: 1)
        #expect(flags == [0, 0, 0, 0, 1])
    }

    @Test("Layout is needed only for an active plan")
    func layoutOnlyWhenActive() {
        #expect(ProcessTapController.needsSyncLayout(plan: .inactive) == false)
        #expect(ProcessTapController.needsSyncLayout(plan: active) == true)
    }

    @Test("Not activated: the plan is only stored")
    func storeOnlyBeforeActivation() {
        let action = ProcessTapController.syncAction(activated: false, isSwitching: false, builtActive: false, plan: active)
        #expect(action == .storeOnly)
    }

    @Test("Switching: marked pending, never rebuilt mid-switch")
    func pendingWhileSwitching() {
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: true, builtActive: false, plan: active) == .markPending)
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: true, builtActive: true, plan: .inactive) == .markPending)
    }

    @Test("isActive flip rebuilds in both directions")
    func rebuildOnFlip() {
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: false, plan: active) == .rebuild)
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: true, plan: .inactive) == .rebuild)
    }

    @Test("Same shape: only delay targets are applied")
    func applyOnlyWhenShapeMatches() {
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: true, plan: active) == .applyOnly)
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: false, plan: .inactive) == .applyOnly)
    }

    @Test("Latched fallback never rebuilds an active plan into sync shape again")
    func latchedFallbackDoesNotLoop() {
        let action = ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: false, plan: active, latched: true)
        #expect(action == .applyOnly)
    }

    @Test("Delay-only plan change keeps the fallback latch; shape change clears it")
    func delayOnlyChangeKeepsLatch() {
        let tweaked = OutputSyncPlan(isActive: true, delayMsByUID: ["speakers": 500, "homepod": 0], clampedUIDs: [])
        #expect(!ProcessTapController.syncShapeChanged(from: active, to: tweaked))
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: false, plan: tweaked, latched: true) == .applyOnly)
        let otherDevices = OutputSyncPlan(isActive: true, delayMsByUID: ["speakers": 500], clampedUIDs: [])
        #expect(ProcessTapController.syncShapeChanged(from: active, to: otherDevices))
        #expect(ProcessTapController.syncShapeChanged(from: active, to: .inactive))
    }

    @Test("Tap with no AirPlay output ignores the process-wide plan")
    func nonAirPlayTapIsNotDelayed() {
        let eff = active.forTap(outputs: ["speakers"], hasAirPlay: false)
        #expect(eff == .inactive)
        #expect(ProcessTapController.syncAction(activated: true, isSwitching: false, builtActive: false, plan: eff) == .applyOnly)
        #expect(active.forTap(outputs: ["speakers", "homepod"], hasAirPlay: true) == active)
    }

    private let slowEcho = OutputSyncPlan(isActive: false, delayMsByUID: [:], clampedUIDs: [], offsetsMs: ["echo": -400])

    @Test("A slow Bluetooth speaker is matched by delaying the others, without any AirPlay speaker")
    func bluetoothOffset() {
        let plan = slowEcho.forTap(outputs: ["speakers", "echo"], hasAirPlay: false)
        #expect(plan.isActive && plan.delayMs(for: "speakers") == 400 && plan.delayMs(for: "echo") == 0)
    }

    @Test("An app on one output is never delayed by an offset")
    func singleOutputOffset() {
        #expect(slowEcho.forTap(outputs: ["echo"], hasAirPlay: false) == .inactive)
        #expect(slowEcho.forTap(outputs: ["speakers"], hasAirPlay: false) == .inactive)
        #expect(slowEcho.forTap(outputs: ["speakers", "usb"], hasAirPlay: false) == .inactive)
    }

    @Test("An output without its own volume control keeps its volume in Multi")
    func softwareGain() {
        let plan = OutputSyncPlan(isActive: false, delayMsByUID: [:], clampedUIDs: [], gains: ["tv": 0.25])
        let both = plan.forTap(outputs: ["speakers", "tv"], hasAirPlay: false)
        #expect(both.isActive && both.gain(for: "tv") == 0.25 && both.gain(for: "speakers") == 1 && both.delayMs(for: "tv") == 0)
        #expect(plan.forTap(outputs: ["tv"], hasAirPlay: false) == .inactive, "alone, the app volume already carries it")
    }

    @Test("Sync waits for microphone access only when an output has its own input")
    func syncNeedsMicrophone() {
        #expect(ProcessTapController.syncNeedsMicrophone(plan: active, microphoneAllowed: false, inputStreams: [0, 0, 1]))
        #expect(!ProcessTapController.syncNeedsMicrophone(plan: active, microphoneAllowed: true, inputStreams: [0, 0, 1]))
        #expect(!ProcessTapController.syncNeedsMicrophone(plan: active, microphoneAllowed: false, inputStreams: [0, 0]))
        #expect(!ProcessTapController.syncNeedsMicrophone(plan: .inactive, microphoneAllowed: false, inputStreams: [1]))
    }
}
