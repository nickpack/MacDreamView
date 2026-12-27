import Foundation

/// Runs a stream to one device. Keep all frame sends within the operation passed to `run`.
public actor GoveeStreamingSession {
    private enum State {
        case idle, starting, active, releasing
    }

    private let profile: GoveeCapabilityProfile
    private let keepalive: Duration?
    private let startupDelay: Duration
    private let releaseAttempts: Int
    private let send: @Sendable (Data) throws -> Void
    private let clock = ContinuousClock()
    private var state = State.idle
    private var lastEnable: ContinuousClock.Instant?

    init(
        profile: GoveeCapabilityProfile,
        keepalive: Duration?,
        startupDelay: Duration = .milliseconds(100),
        releaseAttempts: Int = 1,
        send: @escaping @Sendable (Data) throws -> Void
    ) {
        self.profile = profile
        self.keepalive = keepalive
        self.startupDelay = startupDelay
        self.releaseAttempts = releaseAttempts
        self.send = send
    }

    /// Powers on the device, enables streaming, and runs the supplied operation.
    ///
    /// Once enable is attempted, the session tries to send a disable packet on
    /// return, error, or cancellation. A second operation on this session fails
    /// while the first is starting or active.
    public func run(
        _ operation: @Sendable (GoveeStreamingSession) async throws -> Void
    ) async throws {
        guard state == .idle else { throw GoveeError.sessionBusy }
        try Task.checkCancellation()
        state = .starting
        defer {
            state = .idle
            lastEnable = nil
        }

        try send(GoveeLAN.power(true))
        // Give the device time to handle power-on before asking it to stream.
        try await clock.sleep(for: startupDelay)
        try Task.checkCancellation()

        // Attempt release even if the initial enable or a subsequent frame send throws.
        do {
            try enableStreaming()
            state = .active
            try await operation(self)
        } catch let operationError {
            do {
                try await releaseStreaming()
            } catch {
                throw GoveeError.cleanup(operation: operationError.localizedDescription,
                                         release: error.localizedDescription)
            }
            throw operationError
        }
        try await releaseStreaming()
    }

    /// Sends one frame in packet order. The profile determines how many colours are required.
    ///
    /// A refresh sends another enable packet just before the frame. It leaves
    /// the device's power state alone.
    public func sendColours(_ colours: [RGB], refreshStreamingMode: Bool = false) throws {
        try Task.checkCancellation()
        guard state == .active else { throw GoveeError.sessionInactive }
        guard colours.count == profile.segmentCount else {
            throw GoveeError.wrongSegmentCount(expected: profile.segmentCount, actual: colours.count)
        }
        if refreshStreamingMode {
            try enableStreaming()
        } else if let keepalive, let lastEnable, lastEnable.duration(to: clock.now) >= keepalive {
            try enableStreaming()
        }
        let frame = try RazerPacket.colours(colours, mode: profile.mode).encode(format: profile.format)
        try send(GoveeLAN.razer(frame))
    }

    private func enableStreaming() throws {
        try send(GoveeLAN.razer(RazerPacket.streaming(true).encode()))
        lastEnable = clock.now
    }

    /// UDP can lose a packet, which would leave the device waiting for a stream. Sends
    /// the release a few times and fails only if none of them could be submitted.
    private func releaseStreaming() async throws {
        state = .releasing
        let packet = try GoveeLAN.razer(RazerPacket.streaming(false).encode())
        var failure: (any Error)?
        var submitted = false
        for attempt in 0..<max(1, releaseAttempts) {
            if attempt > 0 { await pauseIgnoringCancellation(for: .milliseconds(25)) }
            do {
                try send(packet)
                submitted = true
            } catch {
                failure = failure ?? error
            }
        }
        if !submitted, let failure { throw failure }
    }
}

/// Cleanup usually runs in a cancelled task, where an ordinary sleep returns at once.
func pauseIgnoringCancellation(for duration: Duration) async {
    await Task.detached { try? await Task.sleep(for: duration) }.value
}
