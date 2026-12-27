import CaptureKit
import ColourEngine
import CoreMedia
import Darwin
import Foundation
import GoveeKit
import os

/// Progress and local transmission metrics from a device's sync run.
public enum SyncEvent: Sendable {
    case retry(attempt: Int, delaySeconds: Int, reason: String)
    /// Sends have been accepted for a few seconds after one or more retries.
    case recovered
    case streamRefreshed(elapsed: Duration)
    case metrics(SyncMetrics, elapsed: Duration, final: Bool)
}

struct SamplingSettings: Hashable, Sendable {
    let layout: SamplingLayout
    let adjustments: ColourAdjustments
    let ignoresBlackBars: Bool
}

/// Uses one display capture for all selected devices. Devices with the same
/// sampling settings share one sampler, with independent pacing and retries.
public struct ScreenLightingSync: Sendable {
    private struct Output: Sendable {
        let configuration: SyncConfiguration
        let state = OSAllocatedUnfairLock(initialState: LatestColours())
        // The stream wakes the sender. The newest colours live in state.
        let updates: AsyncStream<Void>
        let wake: AsyncStream<Void>.Continuation

        init(_ configuration: SyncConfiguration) {
            self.configuration = configuration
            (updates, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        }
    }

    typealias SamplePublisher = @Sendable (SamplingSettings, ColourSample, ContinuousClock.Instant) throws -> Void
    typealias ActiveSampling = @Sendable (SamplingSettings) -> Bool

    enum Completion: Sendable {
        case captureOrTimer
        case output((any Error)?)
    }

    struct Timing: Sendable {
        var refreshInterval: Duration = .seconds(30)
        var reportInterval: Duration = .seconds(5)
        var retryDelays = [1, 2, 4]
        /// How often to keep trying once the quick retries are used up.
        var slowRetryDelay = 30
        /// Sends to a missing device succeed until macOS gives up looking for it, so a
        /// session has to last this long before it counts as recovered.
        var stableAfter: Duration = .seconds(5)
    }

    private let captureConfiguration: SyncConfiguration
    private let configurations: [SyncConfiguration]
    private let client: GoveeClient
    private let keepsRetrying: Bool
    private let clock = ContinuousClock()

    public init(configuration: SyncConfiguration, client: GoveeClient = .init()) {
        captureConfiguration = configuration
        configurations = [configuration]
        self.client = client
        keepsRetrying = false
    }

    /// Creates a sync group whose devices share the same display, capture settings, and duration.
    /// Each device must have a distinct IP address.
    ///
    /// With `keepsRetrying`, a device that loses its connection is retried every
    /// 30 seconds after the first few attempts instead of being dropped.
    public init(configurations: [SyncConfiguration], client: GoveeClient = .init(), keepsRetrying: Bool = false) throws {
        guard let first = configurations.first else { throw SyncError.noDevices }
        var addresses: Set<String> = []
        for configuration in configurations {
            guard configuration.displayID == first.displayID, configuration.capture == first.capture,
                  configuration.duration == first.duration else { throw SyncError.captureConfigurationMismatch }
            guard addresses.insert(configuration.deviceIP).inserted else {
                throw SyncError.duplicateDeviceAddress(configuration.deviceIP)
            }
        }
        captureConfiguration = first
        self.configurations = configurations
        self.client = client
        self.keepsRetrying = keepsRetrying
    }

    /// Runs sync without including device addresses in the observation callback.
    public func run(observe: @escaping @Sendable (SyncEvent) -> Void = { _ in }) async throws {
        try await runGroup(observe: { _, event in observe(event) })
    }

    /// Reports events and terminal device failures by IP. Callbacks can arrive
    /// from different tasks.
    ///
    /// A failed device can drop out while the others keep running. When the
    /// group stops, each active sender finishes its stream-release attempt.
    public func runGroup(
        observe: @escaping @Sendable (String, SyncEvent) -> Void = { _, _ in },
        onDeviceFailure: @escaping @Sendable (String, String) -> Void = { _, _ in }
    ) async throws {
        // Devices can share sampled colours even when their packet orders differ.
        let settings = Set(configurations.map(Self.samplingSettings(for:)))
        let samplers = try settings.map { setting in
            (setting, try MetalColourSampler(layout: setting.layout, adjustments: setting.adjustments,
                                             ignoresBlackBars: setting.ignoresBlackBars))
        }

        try await DisplayCapture.run(displayID: captureConfiguration.displayID, configuration: captureConfiguration.capture) { frames in
            try await coordinate(observe: observe, onDeviceFailure: onDeviceFailure) { publish, isActive in
                try await Self.driveSampling(frames: frames) { frame in
                    defer { withExtendedLifetime(frame) {} }
                    var settled = true
                    for (setting, sampler) in samplers where isActive(setting) {
                        let sample = try await sampler.sample(surface: frame.surface,
                                                              timestamp: frame.presentationTime.seconds)
                        try publish(setting, sample, frame.receivedAt)
                        if await !sampler.isSettled { settled = false }
                    }
                    return settled
                } settle: { elapsed in
                    var settled = true
                    for (setting, sampler) in samplers where isActive(setting) {
                        guard let sample = await sampler.settle(elapsed: elapsed) else { continue }
                        try publish(setting, sample, .now)
                        if await !sampler.isSettled { settled = false }
                    }
                    return settled
                }
            }
        }
    }

    /// Samples each frame, then keeps the smoothing moving if the screen goes still.
    ///
    /// Both closures return true once the colours have settled. They run one at a
    /// time, so an older colour can never be published after a newer one.
    static func driveSampling<Frame: Sendable>(
        frames: AsyncThrowingStream<Frame, any Error>,
        settleInterval: Duration = .milliseconds(33),
        sample: (Frame) async throws -> Bool,
        settle: (Double) async throws -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let pending = OSAllocatedUnfairLock<Frame?>(initialState: nil)
        let (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (deadlines, schedule) = AsyncStream<ContinuousClock.Instant>.makeStream(bufferingPolicy: .bufferingNewest(1))

        try await withThrowingTaskGroup(of: Void.self) { group in
            defer {
                schedule.finish()
                group.cancelAll()
            }
            group.addTask {
                defer { wake.finish() }
                for try await frame in frames {
                    pending.withLock { $0 = frame }
                    wake.yield(())
                }
            }
            group.addTask {
                for await deadline in deadlines {
                    try await clock.sleep(until: deadline)
                    wake.yield(())
                }
            }

            var updatedAt = clock.now
            var settleAt: ContinuousClock.Instant?
            for await _ in wakes {
                try Task.checkCancellation()
                let frame = pending.withLock { frame in
                    defer { frame = nil }
                    return frame
                }
                let now = clock.now
                let settled: Bool
                if let frame {
                    settled = try await sample(frame)
                    // Leave room for the next frame, so moving content never needs a settling step.
                    settleAt = settled ? nil : now + settleInterval * 2
                } else if let due = settleAt, now >= due {
                    let elapsed = updatedAt.duration(to: now).components
                    settled = try await settle(Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
                    settleAt = settled ? nil : now + settleInterval
                } else {
                    // An old deadline that a newer frame has replaced.
                    continue
                }
                updatedAt = now
                if let settleAt { schedule.yield(settleAt) }
            }
            // The wake stream only ends with the frames or on cancellation. Report a capture error.
            try Task.checkCancellation()
            try await group.next()
        }
    }

    static func samplingSettings(for configuration: SyncConfiguration) -> SamplingSettings {
        SamplingSettings(layout: configuration.layout, adjustments: configuration.adjustments,
                         ignoresBlackBars: configuration.ignoresBlackBars)
    }

    /// Runs the per-device senders alongside a source of sampled colours.
    /// Keeping capture outside this loop also lets tests drive it with known samples.
    func coordinate(
        observe: @escaping @Sendable (String, SyncEvent) -> Void,
        onDeviceFailure: @escaping @Sendable (String, String) -> Void,
        timing: Timing = .init(),
        produceSamples: @escaping @Sendable (SamplePublisher, ActiveSampling) async throws -> Void
    ) async throws {
        let outputs = configurations.map(Output.init)
        let outputsBySettings = Dictionary(grouping: outputs) { Self.samplingSettings(for: $0.configuration) }
        let started = clock.now
        defer {
            let elapsed = started.duration(to: clock.now)
            for output in outputs {
                output.wake.finish()
                observe(output.configuration.deviceIP,
                        .metrics(output.state.withLock { $0.metrics }, elapsed: elapsed, final: true))
            }
        }

        try await withThrowingTaskGroup(of: Completion.self) { group in
            group.addTask {
                try await produceSamples({ settings, sample, receivedAt in
                    for output in outputsBySettings[settings, default: []] {
                        let colours = try output.configuration.mapping.packetColours(sample.colours)
                        let pending = PendingColourFrame(colours: colours, receivedAt: receivedAt)
                        if output.state.withLock({ $0.publish(pending, gpu: sample.gpuSeconds) }) {
                            output.wake.yield(())
                        }
                    }
                }, { settings in
                    outputsBySettings[settings, default: []].contains { output in
                        output.state.withLock { !$0.isClosed }
                    }
                })
                try Task.checkCancellation()
                return .captureOrTimer
            }
            for output in outputs {
                group.addTask {
                    defer { output.state.withLock { $0.close() } }
                    do {
                        // Wait for the first complete frame before activating the lights.
                        for await _ in output.updates {
                            if output.state.withLock({ $0.latest != nil }) { break }
                        }
                        try Task.checkCancellation()
                        try await sendWithRecovery(output: output, started: started, timing: timing) { event in
                            observe(output.configuration.deviceIP, event)
                        }
                        return .output(nil)
                    } catch is CancellationError {
                        return .output(nil)
                    } catch {
                        onDeviceFailure(output.configuration.deviceIP, error.localizedDescription)
                        return .output(error)
                    }
                }
            }
            group.addTask {
                let reportInterval = timing.reportInterval
                var reportAt = started + reportInterval
                let stopAt = captureConfiguration.duration.map { started + $0 }
                while true {
                    try await clock.sleep(until: min(stopAt ?? reportAt, reportAt))
                    let now = clock.now
                    if let stopAt, now >= stopAt { return .captureOrTimer }
                    for output in outputs {
                        observe(output.configuration.deviceIP, .metrics(output.state.withLock { $0.metrics },
                                elapsed: started.duration(to: now), final: false))
                    }
                    reportAt = now + reportInterval
                }
            }
            try await Self.finishWhenCaptureStopsOrOutputsEnd(&group, outputCount: outputs.count)
        }
    }

    static func finishWhenCaptureStopsOrOutputsEnd(
        _ group: inout ThrowingTaskGroup<Completion, any Error>, outputCount: Int
    ) async throws {
        var remaining = outputCount
        var failure: (any Error)?
        var lastOutputFailure: (any Error)?
        wait: while let result = await group.nextResult() {
            switch result {
            case .success(.captureOrTimer):
                break wait
            case .failure(let error):
                failure = error
                break wait
            case .success(.output(let error)):
                lastOutputFailure = error ?? lastOutputFailure
                remaining -= 1
                if remaining == 0 {
                    failure = lastOutputFailure
                    break wait
                }
            }
        }
        group.cancelAll()
        // Wait for each sender's disable attempt, including errors raised during cleanup.
        while let result = await group.nextResult() {
            let error: (any Error)?
            switch result {
            case .failure(let problem), .success(.output(.some(let problem))): error = problem
            default: error = nil
            }
            if let error, !(error is CancellationError), failure == nil || failure is CancellationError {
                failure = error
            }
        }
        if let failure { throw failure }
        try Task.checkCancellation()
    }

    private func sendWithRecovery(
        output: Output,
        started: ContinuousClock.Instant,
        timing: Timing,
        observe: @escaping @Sendable (SyncEvent) -> Void
    ) async throws {
        let configuration = output.configuration
        var failures = 0
        while true {
            try Task.checkCancellation()
            let sessionStarted = clock.now
            let retrying = failures > 0
            do {
                let session = try client.streamingSession(ip: configuration.deviceIP,
                                                          profile: configuration.profile, keepalive: nil)
                try await session.run { session in
                    try await sendFrames(session: session, output: output, timing: timing, onStable: {
                        if retrying { observe(.recovered) }
                    }, onRefresh: { sentAt in
                        observe(.streamRefreshed(elapsed: started.duration(to: sentAt)))
                    })
                }
                return
            } catch {
                guard !Task.isCancelled, Self.canRetry(error) else { throw error }
                if sessionStarted.duration(to: clock.now) >= timing.stableAfter { failures = 0 }
                guard failures < timing.retryDelays.count || keepsRetrying else { throw error }
                let delay = failures < timing.retryDelays.count ? timing.retryDelays[failures] : timing.slowRetryDelay
                failures += 1
                observe(.retry(attempt: failures, delaySeconds: delay, reason: error.localizedDescription))
                try await clock.sleep(for: .seconds(delay))
            }
        }
    }

    private func sendFrames(
        session: GoveeStreamingSession,
        output: Output,
        timing: Timing,
        onStable: @Sendable () -> Void,
        onRefresh: @Sendable (ContinuousClock.Instant) -> Void
    ) async throws {
        let (deadlines, scheduleRefresh) = AsyncStream<ContinuousClock.Instant>.makeStream(bufferingPolicy: .bufferingNewest(1))
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                // A static display may produce no new samples before the next refresh.
                for await deadline in deadlines {
                    try await clock.sleep(until: deadline)
                    output.wake.yield(())
                }
            }
            defer {
                scheduleRefresh.finish()
                group.cancelAll()
            }
            try await sendUpdates(session: session, output: output, timing: timing,
                                  scheduleRefresh: scheduleRefresh, onStable: onStable, onRefresh: onRefresh)
        }
    }

    private func sendUpdates(
        session: GoveeStreamingSession,
        output: Output,
        timing: Timing,
        scheduleRefresh: AsyncStream<ContinuousClock.Instant>.Continuation,
        onStable: () -> Void,
        onRefresh: @Sendable (ContinuousClock.Instant) -> Void
    ) async throws {
        let state = output.state
        var iterator = output.updates.makeAsyncIterator()
        let stableAt = clock.now + timing.stableAfter
        var deadline = clock.now + timing.refreshInterval
        scheduleRefresh.yield(deadline)
        let sendInterval = output.configuration.sendInterval
        var eligibleAt = clock.now
        var reportedStable = false
        // When a sender restarts, reuse the last colours if the screen has stayed still.
        var replay = true
        while true {
            try await clock.sleep(until: eligibleAt)
            if !replay, await iterator.next() == nil {
                try Task.checkCancellation()
                return
            }
            try Task.checkCancellation()
            let refresh = clock.now >= deadline
            let allowReplay = replay || refresh
            if let pending = state.withLock({ $0.take(replay: allowReplay) }) {
                try await session.sendColours(pending.frame.colours, refreshStreamingMode: refresh)
                let sentAt = clock.now
                if refresh {
                    deadline = sentAt + timing.refreshInterval
                    scheduleRefresh.yield(deadline)
                }
                // Replayed colours have no new capture timestamp to include in the latency figures.
                let age = pending.fresh ? pending.frame.receivedAt.duration(to: sentAt) : nil
                state.withLock { $0.recordSend(age: age) }
                eligibleAt = Self.nextSlot(after: eligibleAt, sentAt: sentAt, interval: sendInterval)
                if !reportedStable, sentAt >= stableAt {
                    reportedStable = true
                    onStable()
                }
                if refresh { onRefresh(sentAt) }
            }
            replay = false
        }
    }

    /// The earliest time for the next send.
    ///
    /// Counts from the previous slot so timer overshoot cannot add up and skip captured
    /// frames. The half interval stops a late send causing a burst.
    static func nextSlot(
        after slot: ContinuousClock.Instant, sentAt: ContinuousClock.Instant, interval: Duration
    ) -> ContinuousClock.Instant {
        max(slot + interval, sentAt + interval / 2)
    }

    static func canRetry(_ error: any Error) -> Bool {
        switch error as? GoveeError {
        case .socket(_, let code):
            [EAGAIN, EINTR, ENOBUFS, ENETDOWN, ENETUNREACH, EHOSTDOWN, EHOSTUNREACH, ECONNREFUSED, EADDRNOTAVAIL].contains(code)
        case .cleanup:
            // A transport failure can also prevent release. Retry with a new socket.
            true
        default:
            false
        }
    }
}
