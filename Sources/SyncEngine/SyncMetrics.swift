import ColourEngine
import GoveeKit

/// Counters and timings for one configured output. Send counts measure local
/// UDP submissions and include colours sent again during refresh or recovery.
public struct SyncMetrics: Sendable {
    public internal(set) var sampledFrames = 0
    /// Samples replaced before the sender could take them.
    public internal(set) var supersededSamples = 0
    public internal(set) var sentFrames = 0
    public internal(set) var replayedFrames = 0
    public internal(set) var peakCallbackToSendSeconds: Double?
    private var measuredLatencyFrames = 0
    private var latencySeconds = 0.0
    private var gpuFrames = 0
    private var gpuSeconds = 0.0

    /// Mean time from capture delivery to local UDP submission for fresh samples.
    public var meanCallbackToSendSeconds: Double? {
        measuredLatencyFrames > 0 ? latencySeconds / Double(measuredLatencyFrames) : nil
    }

    /// Mean GPU time for samples with usable Metal timestamps.
    public var meanGPUSeconds: Double? {
        gpuFrames > 0 ? gpuSeconds / Double(gpuFrames) : nil
    }

    mutating func recordSample(gpu: Double?) {
        sampledFrames += 1
        if let gpu {
            gpuFrames += 1
            gpuSeconds += gpu
        }
    }

    mutating func recordSend(age: Duration?) {
        sentFrames += 1
        guard let age else {
            replayedFrames += 1
            return
        }
        let elapsed = age.components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        measuredLatencyFrames += 1
        latencySeconds += seconds
        peakCallbackToSendSeconds = max(peakCallbackToSendSeconds ?? 0, seconds)
    }
}

struct PendingColourFrame: Sendable {
    let colours: [RGB]
    let receivedAt: ContinuousClock.Instant
}

/// Holds one pending sample and keeps the last colours available for a replay.
struct LatestColours {
    private(set) var latest: PendingColourFrame?
    private(set) var metrics = SyncMetrics()
    private(set) var isClosed = false
    private var isPending = false

    @discardableResult
    mutating func publish(_ frame: PendingColourFrame, gpu: Double?) -> Bool {
        guard !isClosed else { return false }
        if isPending { metrics.supersededSamples += 1 }
        latest = frame
        isPending = true
        metrics.recordSample(gpu: gpu)
        return true
    }

    mutating func close() {
        isClosed = true
        latest = nil
        isPending = false
    }

    mutating func take(replay: Bool) -> (frame: PendingColourFrame, fresh: Bool)? {
        guard let latest, isPending || replay else { return nil }
        let fresh = isPending
        isPending = false
        return (latest, fresh)
    }

    mutating func recordSend(age: Duration?) {
        metrics.recordSend(age: age)
    }
}
