@testable import CaptureCLI
@testable import CaptureKit
@testable import ColourEngine
import Darwin
import Foundation
import os
@testable import SyncEngine
import Testing

@MainActor
struct CaptureCLIExecutionTests {
    @Test func helpAndUsageErrorsHaveDifferentOutputAndStatus() async {
        let help = await invoke(["--help"])
        #expect(help.status == 0)
        #expect(help.output.first?.hasPrefix("Usage: capture") == true)
        #expect(help.errors.isEmpty)

        let invalid = await invoke(["run", "--display", "0"])
        #expect(invalid.status == 2)
        #expect(invalid.output.isEmpty)
        #expect(invalid.errors == ["capture: --display requires an ID from 'capture list'."])
    }

    @Test func listShowsDisplayGeometryAndHandlesAnEmptySession() async {
        let monitor = CaptureDisplay(id: 7, persistentID: nil, name: "Studio Display",
                                     bounds: CGRect(x: -1920, y: 24, width: 1920, height: 1080),
                                     isPrimary: true, isMirrored: true)
        let listed = await invoke(["list"], displays: { [monitor] })
        #expect(listed.status == 0)
        #expect(listed.output == ["7  Studio Display | 1920 × 1080 pt at (-1920, 24) | primary | mirrored"])
        let empty = await invoke(["list"])
        #expect(empty.status == 0)
        #expect(empty.output == ["No displays found in this graphical session."])
    }

    @Test(arguments: [false, true])
    func reportsPermissionResult(_ granted: Bool) async {
        let result = await invoke(["permission"], requestRecording: { granted })
        #expect(result.status == (granted ? 0 : 1))
        #expect(result.output == (granted ? ["Screen Recording access granted."] : []))
        #expect(result.errors.count == (granted ? 0 : 1))
        if !granted { #expect(result.errors.first?.contains("Screen Recording access is required.") == true) }
    }

    @Test func captureTimesOutCleanlyWhenTheDisplayStaysStatic() async {
        let result = await invoke(["run", "--display", "7", "--fps", "24", "--seconds", "0.1"], capture: { id, configuration, consume in
            #expect(id == 7)
            #expect(configuration.framesPerSecond == 24)
            let (frames, continuation) = DisplayCapture.Frames.makeStream()
            defer { continuation.finish() }
            try await consume(frames)
        })
        #expect(result.status == 0)
        #expect(result.errors.isEmpty)
        #expect(result.output.first?.hasPrefix("Capturing display 7 at up to 24 FPS.") == true)
        #expect(result.output.contains { $0.hasPrefix("0.0 FPS (0 complete frames") })
        #expect(result.output.contains { $0.hasPrefix("Captured 0 complete frames") })
        #expect(result.output.last?.hasPrefix("No complete frames received.") == true)
    }

    @Test func reportsCaptureFailureWithoutPrintingASuccessSummary() async {
        let result = await invoke(["run", "--display", "7"], capture: { id, _, _ in
            throw DisplayCaptureError.displayDisconnected(id)
        })
        #expect(result.status == 1)
        #expect(result.output.isEmpty)
        #expect(result.errors.first?.contains("Display 7 disconnected.") == true)
    }

    @Test func sendsSelectedProfileToTheSyncEngineAndRendersItsMetrics() async {
        let result = await invoke(["sync", "--display", "7", "--ip", "192.0.2.44", "--model", "H6609"], sync: { configuration, observe in
            #expect(configuration.displayID == 7)
            #expect(configuration.deviceIP == "192.0.2.44")
            #expect(configuration.segmentCount == 10)
            var metrics = SyncMetrics()
            observe(.metrics(metrics, elapsed: .zero, final: false))
            observe(.retry(attempt: 1, delaySeconds: 2, reason: "Network unavailable"))
            observe(.streamRefreshed(elapsed: .seconds(30)))
            metrics.recordSample(gpu: 0.0004)
            metrics.recordSend(age: .milliseconds(2))
            metrics.recordSend(age: nil)
            observe(.metrics(metrics, elapsed: .seconds(2), final: true))
        })
        #expect(result.status == 0)
        #expect(result.errors.isEmpty)
        #expect(result.output == [
            "Starting display 7 sync to 192.0.2.44 with 10 zones. Press Ctrl-C to stop.",
            "Sync 0.0 s: 0 sampled, 0 sent (0.0/s), 0 replaced, 0 replays.",
            "UDP send failed. Retry 1 in 2 s. Network unavailable",
            "Sync 30.0 s: refreshed stream mode and sent latest colours.",
            "Sync summary 2.0 s: 1 sampled, 2 sent (1.0/s), 0 replaced, 1 replays.",
            "  Callback to UDP: 2.00 ms mean, 2.00 ms max.",
            "  Metal command: 0.400 ms mean GPU."
        ])
    }

    @Test(arguments: [
        ["run", "--display", "7"], ["sync", "--display", "7", "--ip", "192.0.2.44"]
    ])
    func reportsInterruptWithSignalExitStatus(_ arguments: [String]) async {
        let result = await invoke(arguments, interrupt: { _ in SIGINT })
        #expect(result.status == 128 + SIGINT)
        #expect(result.output == (arguments.first == "run" ? ["Capture stopped."] : ["Synchronisation stopped."]))
        #expect(result.errors.isEmpty)
    }

    @Test func sampledReportShowsPaletteThenFinalCount() async throws {
        let statistics = OSAllocatedUnfairLock(initialState: CaptureStatistics())
        statistics.withLock {
            _ = $0.record(ColourSample(colours: [SampledRGB(r: 16, g: 32, b: 48)], gpuSeconds: 0.0004, wallSeconds: 0.001))
        }
        let output = Output()
        try await CaptureCLI.report(statistics: statistics, names: ["left"], duration: .milliseconds(100), output: output.append)
        #expect(output.lines.contains("  left=#102030\n  1.000 ms average wall, 0.400 ms average GPU (1 samples)"))
        #expect(output.lines.last?.hasPrefix("Captured 1 complete frames") == true)
    }

    private func invoke(
        _ arguments: [String],
        displays: @escaping @MainActor @Sendable () -> [CaptureDisplay] = { [] },
        requestRecording: @escaping @MainActor @Sendable () -> Bool = { false },
        capture: @escaping @MainActor @Sendable (UInt32, DisplayCaptureConfiguration, @escaping CaptureCLI.Services.ConsumeFrames) async throws -> Void = { _, _, _ in
            Issue.record("Unexpected capture")
        },
        sync: @escaping @Sendable (SyncConfiguration, @escaping @Sendable (SyncEvent) -> Void) async throws -> Void = { _, _ in
            Issue.record("Unexpected sync")
        },
        interrupt: @escaping @Sendable (@escaping CaptureCLI.Services.InterruptibleOperation) async throws -> Int32? = { operation in
            try await operation()
            return nil
        }
    ) async -> (status: Int32, output: [String], errors: [String]) {
        let output = Output()
        let errors = Output()
        let services = CaptureCLI.Services(
            displays: displays, requestRecording: requestRecording, capture: capture,
            sync: sync, interrupt: interrupt
        )
        let status = await CaptureCLI.run(arguments: arguments, services: services, output: output.append, errorOutput: errors.append)
        return (status, output.lines, errors.lines)
    }
}

private final class Output: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [String]())
    var lines: [String] { storage.withLock { $0 } }
    func append(_ line: String) { storage.withLock { $0.append(line) } }
}
