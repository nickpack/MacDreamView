import CaptureKit
import ColourEngine
import CoreGraphics
import Darwin
import DiagnosticSupport
import Foundation
import GoveeKit
import os
import SyncEngine

@main
struct CaptureCLI {
    enum Command {
        case list
        case permission
        case run(RunOptions)
        case sync(SyncConfiguration)
    }

    private struct UsageError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct RunOptions: Sendable {
        let displayID: CGDirectDisplayID
        let configuration: DisplayCaptureConfiguration
        let duration: Duration?
        let sampling: SamplingOptions?
    }

    struct Services: Sendable {
        typealias ConsumeFrames = @Sendable (DisplayCapture.Frames) async throws -> Void
        typealias InterruptibleOperation = @Sendable () async throws -> Void

        let displays: @MainActor @Sendable () -> [CaptureDisplay]
        let requestRecording: @MainActor @Sendable () -> Bool
        let capture: @MainActor @Sendable (CGDirectDisplayID, DisplayCaptureConfiguration, @escaping ConsumeFrames) async throws -> Void
        let sync: @Sendable (SyncConfiguration, @escaping @Sendable (SyncEvent) -> Void) async throws -> Void
        let interrupt: @Sendable (@escaping InterruptibleOperation) async throws -> Int32?

        static let live = Self(
            displays: CaptureDisplays.connected,
            requestRecording: ScreenRecordingPermission.request,
            capture: DisplayCapture.run,
            sync: { configuration, observe in
                try await ScreenLightingSync(configuration: configuration).run(observe: observe)
            },
            interrupt: withInterrupts
        )
    }

    @MainActor
    static func main() async {
        let status = await run(
            arguments: Array(CommandLine.arguments.dropFirst()), services: .live,
            output: { print($0) }, errorOutput: {
                try? FileHandle.standardError.write(contentsOf: Data(($0 + "\n").utf8))
            }
        )
        if status != 0 { exit(status) }
    }

    @MainActor
    static func run(
        arguments args: [String], services: Services,
        output: @escaping @Sendable (String) -> Void, errorOutput: (String) -> Void
    ) async -> Int32 {
        if args.isEmpty || args.contains("-h") || args.contains("--help") {
            output(help)
            return 0
        }

        do {
            switch try parse(args) {
            case .list:
                let displays = services.displays()
                for display in displays {
                    let primary = display.isPrimary ? " | primary" : ""
                    let mirror = display.isMirrored ? " | mirrored" : ""
                    let geometry = String(format: "%.0f × %.0f pt at (%.0f, %.0f)",
                                          display.bounds.width, display.bounds.height,
                                          display.bounds.origin.x, display.bounds.origin.y)
                    output("\(display.id)  \(display.name) | \(geometry)\(primary)\(mirror)")
                }
                if displays.isEmpty { output("No displays found in this graphical session.") }
            case .permission:
                guard services.requestRecording() else { throw DisplayCaptureError.permissionRequired }
                output("Screen Recording access granted.")
            case .run(let options):
                if let signal = try await services.interrupt({ try await run(options, services: services, output: output) }) {
                    output("Capture stopped.")
                    return 128 + signal
                }
            case .sync(let configuration):
                if let signal = try await services.interrupt({
                    output("Starting display \(configuration.displayID) sync to \(configuration.deviceIP) with \(configuration.segmentCount) zones. Press Ctrl-C to stop.")
                    try await services.sync(configuration) { event in reportSync(event, output: output) }
                }) {
                    output("Synchronisation stopped.")
                    return 128 + signal
                }
            }
            return 0
        } catch {
            let hint = hint(for: error).map { " \($0)" } ?? ""
            errorOutput("capture: \(error.localizedDescription)\(hint)")
            return error is UsageError ? 2 : 1
        }
    }

    private static func hint(for error: any Error) -> String? {
        switch error as? DisplayCaptureError {
        case .permissionRequired: "Run 'capture permission' to request access."
        case .displayUnavailable, .displayDisconnected: "Run 'capture list' for the current display IDs."
        default: nil
        }
    }

    static func parse(_ args: [String]) throws -> Command {
        guard let command = args.first else { throw UsageError(message: "Expected a command.") }
        switch command {
        case "list", "permission":
            guard args.count == 1 else { throw UsageError(message: "'\(args[0])' takes no options.") }
            return args[0] == "list" ? .list : .permission
        case "run", "sync":
            let isSync = args[0] == "sync"
            var values: [String: String] = [:]
            var tokens = args.dropFirst().makeIterator()
            var sample = false
            var supported = ["--display", "--fps", "--max-dimension", "--seconds"]
            if isSync { supported += ["--ip", "--model", "--send-fps", "--segments", "--map"] }
            let sampling = SamplingOptions.flags
            while let option = tokens.next() {
                if option == "--sample", !isSync {
                    guard !sample else { throw UsageError(message: "Duplicate option --sample.") }
                    sample = true
                    continue
                }
                guard supported.contains(option) || sampling.contains(option) else {
                    throw UsageError(message: "Unknown option '\(option)'.")
                }
                guard values[option] == nil else { throw UsageError(message: "Duplicate option \(option).") }
                guard let value = tokens.next(), !value.hasPrefix("--") else {
                    throw UsageError(message: "Expected a value for \(option).")
                }
                values[option] = value
            }
            guard let text = values["--display"], let id = CGDirectDisplayID(text), id != 0 else {
                throw UsageError(message: "--display requires an ID from 'capture list'.")
            }
            guard let fps = Int(values["--fps"] ?? "30"), DisplayCaptureConfiguration.supportedFPS.contains(fps) else {
                throw UsageError(message: "--fps requires an integer from 1 through 60.")
            }
            guard let dimension = Int(values["--max-dimension"] ?? "1920"),
                  DisplayCaptureConfiguration.supportedMaxDimension.contains(dimension) else {
                throw UsageError(message: "--max-dimension requires an integer from 320 through 8192.")
            }
            let duration = try values["--seconds"].map { value in
                guard let seconds = Double(value), (0.1...86_400).contains(seconds) else {
                    throw UsageError(message: "--seconds requires a number from 0.1 through 86400.")
                }
                return Duration.seconds(seconds)
            }
            let configuration = try DisplayCaptureConfiguration(framesPerSecond: fps, maxDimension: dimension)
            if isSync {
                guard let ip = values["--ip"] else {
                    throw UsageError(message: "Sync requires --ip with the device's IPv4 address.")
                }
                guard let sendFPS = Int(values["--send-fps"] ?? "30"), SyncConfiguration.supportedSendFPS.contains(sendFPS) else {
                    throw UsageError(message: "--send-fps requires an integer from 1 through 60.")
                }
                guard let model = DreamViewModel(rawValue: (values["--model"] ?? DreamViewModel.h6056.rawValue).uppercased()) else {
                    let names = DreamViewModel.allCases.map(\.rawValue).joined(separator: ", ")
                    throw UsageError(message: "Choose a supported --model (\(names)).")
                }
                let segments = values["--segments"] ?? String(model.diagnosticVariant.segmentCount)
                guard let count = Int(segments), let variant = model.variants.first(where: { $0.segmentCount == count }) else {
                    let accepted = model.variants.map(\.segmentCount).sorted().map(String.init).joined(separator: " or ")
                    throw UsageError(message: "\(model.rawValue) requires --segments \(accepted).")
                }
                let mapping = try values["--map"].map { raw in
                    let fields = raw.split(separator: ",", omittingEmptySubsequences: false)
                    let order = fields.compactMap { Int($0) }
                    guard order.count == fields.count, order.count == count else {
                        throw UsageError(message: "--map requires \(count) comma-separated logical zone indices.")
                    }
                    return try SegmentMapping(packetOrder: order)
                } ?? variant.mapping()
                let sampling = try SamplingOptions(values: values, variant: variant)
                return try .sync(SyncConfiguration(displayID: id, deviceIP: ip, capture: configuration,
                                                   layout: sampling.layout, adjustments: sampling.adjustments,
                                                   profile: variant.capability(),
                                                   mapping: mapping, sendFPS: sendFPS, duration: duration))
            }
            if !sample, values.keys.contains(where: sampling.contains) {
                throw UsageError(message: "Sampling options require --sample.")
            }
            return try .run(RunOptions(displayID: id, configuration: configuration, duration: duration,
                                       sampling: sample ? SamplingOptions(values: values) : nil))
        default:
            throw UsageError(message: "Unknown command '\(args[0])'. Run 'capture --help' for usage.")
        }
    }

    private static func run(_ options: RunOptions, services: Services, output: @escaping @Sendable (String) -> Void) async throws {
        let sampler = try options.sampling.map {
            try MetalColourSampler(layout: $0.layout, adjustments: $0.adjustments)
        }
        let names = options.sampling?.layout.regions.map(\.name) ?? []
        try await services.capture(options.displayID, options.configuration) { frames in
            output("Capturing display \(options.displayID) at up to \(options.configuration.framesPerSecond) FPS. Press Ctrl-C to stop.")

            // Report on a timer so a static screen can still produce a zero-frame summary.
            let statistics = OSAllocatedUnfairLock(initialState: CaptureStatistics())
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    for try await frame in frames {
                        let result: ColourSample?
                        if let sampler {
                            defer { withExtendedLifetime(frame) {} }
                            result = try await sampler.sample(surface: frame.surface, timestamp: frame.presentationTime.seconds)
                        } else {
                            result = nil
                        }
                        let isFirst = statistics.withLock { $0.record(result) }
                        if isFirst {
                            output("Display \(frame.displayID): \(frame.width) × \(frame.height) BGRA.")
                        }
                    }
                    try Task.checkCancellation()
                }
                group.addTask {
                    try await report(statistics: statistics, names: names, duration: options.duration, output: output)
                }
                try await group.next()
                group.cancelAll()
            }
        }
    }

    static func report(
        statistics: OSAllocatedUnfairLock<CaptureStatistics>, names: [String], duration: Duration?,
        output: @Sendable (String) -> Void
    ) async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let deadline = duration.map { start + $0 }
        var previous = start
        var previousCount = 0

        while true {
            let next = previous + .seconds(1)
            try await clock.sleep(until: min(next, deadline ?? next))
            let now = clock.now
            let snapshot = statistics.withLock { $0.finishInterval() }
            let delta = snapshot.total - previousCount
            let interval = seconds(previous.duration(to: now))
            output(String(format: "%.1f FPS (%lld complete frames in %.2f s)", Double(delta) / interval, Int64(delta), interval))
            if let sampling = snapshot.sampling {
                output(sampling.description(names: names))
            }
            if let deadline, now >= deadline {
                let elapsed = seconds(start.duration(to: now))
                output(String(format: "Captured %lld complete frames in %.2f s.", Int64(snapshot.total), elapsed))
                if snapshot.total == 0 { output("No complete frames received. Move a window on the selected display and retry.") }
                return
            }
            previous = now
            previousCount = snapshot.total
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }

    private static func reportSync(_ event: SyncEvent, output: (String) -> Void) {
        switch event {
        case .retry(let attempt, let delay, let reason):
            output("UDP send failed. Retry \(attempt) in \(delay) s. \(reason)")
        case .recovered:
            output("UDP sends resumed.")
        case .streamRefreshed(let elapsed):
            output(String(format: "Sync %.1f s: refreshed stream mode and sent latest colours.", seconds(elapsed)))
        case .metrics(let metrics, let elapsed, let final):
            let time = seconds(elapsed)
            let samples = metrics.sampledFrames
            let sent = metrics.sentFrames
            let rate = Double(sent) / max(time, 0.001)
            let label = final ? "Sync summary" : "Sync"
            output(String(format: "%@ %.1f s: %lld sampled, %lld sent (%.1f/s), %lld replaced, %lld replays.",
                         label, time, Int64(samples), Int64(sent), rate,
                         Int64(metrics.supersededSamples), Int64(metrics.replayedFrames)))
            if let mean = metrics.meanCallbackToSendSeconds, let peak = metrics.peakCallbackToSendSeconds {
                output(String(format: "  Callback to UDP: %.2f ms mean, %.2f ms max.", mean * 1000, peak * 1000))
            }
            if let gpu = metrics.meanGPUSeconds {
                output(String(format: "  Metal command: %.3f ms mean GPU.", gpu * 1000))
            }
        }
    }

    private static let help = """
        Usage: capture <command> [options]

          list                            List displays and their current IDs.
          permission                      Check or request Screen Recording permission.
          run --display ID [options]      Capture an explicitly selected display.
          sync --display ID --ip IPv4     Drive a DreamView device from a selected display.

        Capture options (run and sync):
          --fps N                         Target frame rate (default 30, range 1–60).
          --max-dimension PIXELS          Limit the longest edge (default 1920).
          --seconds N                     Diagnostic duration (default until interrupted).
          --sample                        Print six edge colours and Metal processing times (run only).

        Sampling options (sync, or run with --sample):
          --edge-depth N                  Fraction of width per edge (default 0.12, max 0.5).
          --smoothing N                   Smoothing time in seconds (default 0.1, 0 disables).
          --brightness N                  Linear brightness multiplier (default 1, range 0–2).
          --saturation N                  Saturation multiplier (default 1, range 0–2).
          --gamma N                       sRGB output exponent (default 1, range 0.1–5).
          --black-level N                 Black cutoff after adjustment (default 0, range 0–1).

        Sync options:
          --send-fps N                    Maximum UDP frame rate (default 30, range 1–60).
          --model SKU                     \(DreamViewModel.allCases.map(\.rawValue).joined(separator: ", ")). Default H6056.
          --segments N                    Choose a supported count for the model (H6056 defaults to 6).
          --map A,B,…                     Logical zone indices in packet order, one per segment.
        """
}
