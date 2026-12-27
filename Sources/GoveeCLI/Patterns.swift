import Foundation
import GoveeKit

enum Patterns {
    static func run(
        options: Options, session: GoveeStreamingSession, count: Int, output: @Sendable (String) -> Void
    ) async throws {
        let clock = ContinuousClock()
        let interval = Duration.seconds(1.0 / Double(options.fps))

        switch options.command {
        case .segments:
            let colours = (0..<count).map { hue(Double($0) / Double(count)) }
            output("Showing \(count) colours in packet order. Press Ctrl-C to release.")
            _ = try await render(clock: clock, interval: interval, seconds: options.seconds ?? 6) { _ in
                try await session.sendColours(colours)
            }
        case .identify:
            // Light one packet position at a time so the user can record the physical order.
            var colours = [RGB](repeating: .black, count: count)
            for segment in colours.indices {
                output("Segment \(segment + 1)/\(count) is white.")
                colours[segment] = RGB(255, 255, 255)
                let frame = colours
                _ = try await render(clock: clock, interval: interval, seconds: options.seconds ?? 1) { _ in
                    try await session.sendColours(frame)
                }
                colours[segment] = .black
            }
        case .rainbow:
            output("Streaming \(count) segments at up to \(options.fps) frames/s. Press Ctrl-C to release.")
            let start = clock.now
            let frames = try await render(clock: clock, interval: interval, seconds: options.seconds) { elapsed in
                let colours = (0..<count).map { hue(Double($0) / Double(count) + elapsed / 4) }
                try await session.sendColours(colours)
            }
            let elapsed = seconds(start.duration(to: clock.now))
            output(String(format: "Sent %d frames in %.2f s (%.1f frames/s).", frames, elapsed, Double(frames) / elapsed))
        default:
            throw UsageError("Expected a streaming command.")
        }
    }

    private static func render(
        clock: ContinuousClock, interval: Duration, seconds duration: Double?,
        send: (Double) async throws -> Void
    ) async throws -> Int {
        let start = clock.now
        let deadline = duration.map { start + .seconds($0) }
        var frames = 0
        while true {
            try Task.checkCancellation()
            let tick = clock.now
            if let deadline, tick >= deadline, frames > 0 { return frames }
            try await send(seconds(start.duration(to: tick)))
            frames += 1
            // Schedule from the actual tick so a delayed send cannot cause a burst of catch-up frames.
            let next = tick + interval
            try await clock.sleep(until: min(next, deadline ?? next))
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func hue(_ value: Double) -> RGB {
        let position = (value - floor(value)) * 6
        let sector = Int(position)
        let rise = UInt8(((position - Double(sector)) * 255).rounded())
        let fall = 255 - rise
        return switch sector {
        case 0: RGB(255, rise, 0)
        case 1: RGB(fall, 255, 0)
        case 2: RGB(0, 255, rise)
        case 3: RGB(0, fall, 255)
        case 4: RGB(rise, 0, 255)
        default: RGB(255, 0, fall)
        }
    }
}
