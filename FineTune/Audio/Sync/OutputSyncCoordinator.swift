// FineTune/Audio/Sync/OutputSyncCoordinator.swift
import Foundation

/// Computes the process-wide AirPlay alignment plan and applies it with debouncing and coalescing.
///
/// Loop safety: plans are compared by value and `apply` runs only when the plan changed; at most one
/// run is in flight, and requests that arrive during a run schedule exactly one follow-up run.
@MainActor
final class OutputSyncCoordinator {
    /// Reads transport + latency for a hardware UID; nil if the device is gone.
    typealias LatencyProvider = (String) -> OutputLatencyInfo?
    /// Expands a user aggregate UID to its hardware sub-device UIDs (nil for non-aggregates).
    typealias Expander = (String) -> [String]?
    typealias Inputs = @MainActor () -> (routed: Set<String>, enabled: Bool, offsets: [String: Int])
    typealias Apply = @MainActor (OutputSyncPlan) async -> Void

    private let latencyProvider: LatencyProvider
    private let expand: Expander
    private let debounce: Duration

    private(set) var currentPlan: OutputSyncPlan = .inactive

    /// Real minus reported latency per output, measured or set by ear for this connection.
    var latencyCorrectionMs: [String: Int] = [:]

    /// Gain per output that has no volume control of its own.
    var softwareGains: [String: Float] = [:]

    private var debounceTask: Task<Void, Never>?
    private var isRunning = false
    private var rerunQueued = false
    private var latestInputs: Inputs?
    private var latestApply: Apply?

    init(latencyProvider: @escaping LatencyProvider,
         expand: @escaping Expander,
         debounce: Duration = .milliseconds(150)) {
        self.latencyProvider = latencyProvider
        self.expand = expand
        self.debounce = debounce
    }

    /// Flattens `routedUIDs` via `expand`, de-duplicates, reads latency for each, and plans.
    func computePlan(routedUIDs: Set<String>, alignmentEnabled: Bool, offsetsMs: [String: Int]) -> OutputSyncPlan {
        var flat = Set<String>()
        for uid in routedUIDs {
            if let subs = expand(uid), !subs.isEmpty {
                flat.formUnion(subs)
            } else {
                flat.insert(uid)
            }
        }

        // Sorted so the result is deterministic regardless of Set ordering.
        let infos = flat.sorted().compactMap { uid -> OutputLatencyInfo? in
            guard let info = latencyProvider(uid) else { return nil }
            guard let extra = latencyCorrectionMs[uid] else { return info }
            return OutputLatencyInfo(uid: uid, transport: info.transport, latencyMs: max(0, info.latencyMs + extra))
        }
        return OutputSyncPlanner.plan(alignmentEnabled: alignmentEnabled, activeOutputs: infos, offsetsMs: offsetsMs, gains: softwareGains,
                                       measured: Set(latencyCorrectionMs.keys))
    }

    /// Debounced, coalescing trigger. `apply` is called only when the plan changed.
    func scheduleRefresh(_ inputs: @escaping Inputs, apply: @escaping Apply) {
        latestInputs = inputs
        latestApply = apply

        if isRunning {
            rerunQueued = true
            return
        }

        debounceTask?.cancel()
        let delay = debounce
        debounceTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            await self.run()
        }
    }

    /// Cancels any pending refresh (engine teardown).
    func cancel() {
        debounceTask?.cancel()
        debounceTask = nil
        rerunQueued = false
    }

    private func run() async {
        guard !isRunning else { rerunQueued = true; return }
        isRunning = true
        defer { isRunning = false }

        repeat {
            rerunQueued = false
            guard let inputs = latestInputs, let apply = latestApply else { return }
            let snapshot = inputs()
            let plan = computePlan(routedUIDs: snapshot.routed, alignmentEnabled: snapshot.enabled, offsetsMs: snapshot.offsets)
            if plan != currentPlan {
                currentPlan = plan
                await apply(plan)
            }
        } while rerunQueued && !Task.isCancelled
    }
}
