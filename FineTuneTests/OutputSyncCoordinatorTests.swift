// FineTuneTests/OutputSyncCoordinatorTests.swift
//
// Planning, flattening, debouncing and coalescing of the AirPlay sync coordinator (no hardware).

import Testing
@testable import FineTune

@MainActor
@Suite("OutputSyncCoordinator")
struct OutputSyncCoordinatorTests {

    private static let infos: [String: OutputLatencyInfo] = [
        "speakers": OutputLatencyInfo(uid: "speakers", transport: .builtIn, latencyMs: 10),
        "homepod": OutputLatencyInfo(uid: "homepod", transport: .airPlay, latencyMs: 500),
        "usb": OutputLatencyInfo(uid: "usb", transport: .usb, latencyMs: 20),
    ]

    /// Polls until `condition` holds (up to 5 s) so the tests stay stable when the main actor is busy.
    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func makeCoordinator(
        debounce: Duration = .milliseconds(20),
        expand: @escaping OutputSyncCoordinator.Expander = { _ in nil }
    ) -> OutputSyncCoordinator {
        OutputSyncCoordinator(latencyProvider: { Self.infos[$0] }, expand: expand, debounce: debounce)
    }

    @Test("Aggregates are flattened through expand and de-duplicated")
    func flattensAndDedupes() {
        let c = makeCoordinator(expand: { $0 == "multi" ? ["speakers", "homepod"] : nil })
        let plan = c.computePlan(routedUIDs: ["multi", "speakers"], alignmentEnabled: true, offsetsMs: [:])
        #expect(plan.isActive)
        #expect(plan.delayMsByUID.count == 2)
        #expect(plan.delayMs(for: "speakers") == 490)
        #expect(plan.delayMs(for: "homepod") == 0)
    }

    @Test("A missing device (provider returns nil) is dropped")
    func missingDeviceDropped() {
        let c = makeCoordinator()
        let plan = c.computePlan(routedUIDs: ["homepod", "ghost"], alignmentEnabled: true, offsetsMs: [:])
        #expect(plan.delayMsByUID["ghost"] == nil)
        #expect(plan.isActive)
    }

    @Test("No AirPlay output: inactive")
    func noAirPlayInactive() {
        let c = makeCoordinator()
        let plan = c.computePlan(routedUIDs: ["speakers", "usb"], alignmentEnabled: true, offsetsMs: ["speakers": 100])
        #expect(!plan.isActive && plan.delayMs(for: "speakers") == 0)
    }

    @Test("Alignment disabled: inactive even with AirPlay in use")
    func disabledInactive() {
        let c = makeCoordinator()
        let plan = c.computePlan(routedUIDs: ["speakers", "homepod"], alignmentEnabled: false, offsetsMs: [:])
        #expect(plan == .inactive)
    }

    @Test("Offsets are added to the computed delay")
    func offsetsApplied() {
        let c = makeCoordinator()
        let plan = c.computePlan(routedUIDs: ["speakers", "homepod"], alignmentEnabled: true, offsetsMs: ["speakers": 250])
        #expect(plan.delayMs(for: "speakers") == 740)
    }

    @Test("Ten rapid requests coalesce into one apply")
    func debounceCoalesces() async throws {
        let c = makeCoordinator()
        var applied: [OutputSyncPlan] = []
        for _ in 0..<10 {
            c.scheduleRefresh({ (routed: ["speakers", "homepod"], enabled: true, offsets: [:]) },
                              apply: { applied.append($0) })
        }
        try await waitUntil { applied.count >= 1 }
        try await Task.sleep(for: .milliseconds(150))  // grace: a wrongly split run would add a second apply
        #expect(applied.count == 1)
        #expect(c.currentPlan.isActive)
    }

    @Test("An identical plan does not call apply again")
    func identicalPlanSkipsApply() async throws {
        let c = makeCoordinator()
        var count = 0
        for _ in 0..<2 {
            c.scheduleRefresh({ (routed: ["speakers", "homepod"], enabled: true, offsets: [:]) },
                              apply: { _ in count += 1 })
            try await waitUntil { count >= 1 }
            try await Task.sleep(for: .milliseconds(150))
        }
        #expect(count == 1)
    }

    @Test("An inactive first plan never calls apply")
    func inactiveFirstPlanNoApply() async throws {
        let c = makeCoordinator()
        var count = 0
        c.scheduleRefresh({ (routed: ["speakers"], enabled: true, offsets: [:]) }, apply: { _ in count += 1 })
        try await Task.sleep(for: .milliseconds(120))
        #expect(count == 0)
    }

    @Test("A request during a run causes exactly one follow-up run")
    func requestDuringRunRunsOnceMore() async throws {
        let c = makeCoordinator(debounce: .milliseconds(5))
        var applied: [OutputSyncPlan] = []
        var inputCalls = 0
        var offset = 0
        let inputs: OutputSyncCoordinator.Inputs = {
            inputCalls += 1
            return (routed: ["speakers", "homepod"], enabled: true, offsets: ["speakers": offset])
        }
        let apply: OutputSyncCoordinator.Apply = { plan in
            applied.append(plan)
            if applied.count == 1 {
                // While the first apply is in flight: change inputs and request twice.
                offset = 100
                c.scheduleRefresh(inputs, apply: { applied.append($0) })
                c.scheduleRefresh(inputs, apply: { applied.append($0) })
                try? await Task.sleep(for: .milliseconds(30))
            }
        }
        c.scheduleRefresh(inputs, apply: apply)
        try await waitUntil { applied.count >= 2 }
        try await Task.sleep(for: .milliseconds(150))  // grace: no third run may appear
        #expect(applied.count == 2)
        #expect(applied.last?.delayMs(for: "speakers") == 590)
        #expect(inputCalls == 2)
    }
}
