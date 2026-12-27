import CaptureKit
import ColourEngine
import GoveeKit
import os
import Testing
@testable import SyncEngine

struct GroupedSyncTests {
    @Test func keepsOneSourceAndRejectsDuplicateEndpoints() throws {
        let first = try configuration(ip: "192.0.2.1")
        let second = try configuration(ip: "192.0.2.2")
        let otherDisplay = try configuration(ip: "192.0.2.3", display: 2)
        let otherRate = try configuration(ip: "192.0.2.4", fps: 20)
        _ = try ScreenLightingSync(configurations: [first, second])
        #expect(throws: SyncError.self) { try ScreenLightingSync(configurations: []) }
        #expect(throws: SyncError.self) { try ScreenLightingSync(configurations: [first, first]) }
        #expect(throws: SyncError.self) { try ScreenLightingSync(configurations: [first, otherDisplay]) }
        #expect(throws: SyncError.self) { try ScreenLightingSync(configurations: [first, otherRate]) }
        #expect(ScreenLightingSync.samplingSettings(for: first) == ScreenLightingSync.samplingSettings(for: second))
        let strip = try configuration(ip: "192.0.2.3", model: .h6609)
        #expect(ScreenLightingSync.samplingSettings(for: first) != ScreenLightingSync.samplingSettings(for: strip))
    }

    @Test func oneFailedOutputDoesNotEndTheOtherOutput() async throws {
        let (ready, started) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let released = OSAllocatedUnfairLock(initialState: false)
        defer { started.finish() }

        try await withThrowingTaskGroup(of: ScreenLightingSync.Completion.self) { group in
            group.addTask { .output(SyncError.invalidAddress) }
            group.addTask {
                defer { released.withLock { $0 = true } }
                started.yield(())
                do { try await Task.sleep(for: .seconds(30)) } catch is CancellationError {}
                return .output(nil)
            }
            group.addTask {
                for await _ in ready { break }
                try await Task.sleep(for: .milliseconds(20))
                return .captureOrTimer
            }
            try await ScreenLightingSync.finishWhenCaptureStopsOrOutputsEnd(&group, outputCount: 2)
            // The healthy output is joined and allowed to clean up when the capture ends.
            #expect(released.withLock { $0 })
        }
    }

    @Test func closedOutputIgnoresNewFrames() {
        var state = LatestColours()
        state.close()
        let frame = PendingColourFrame(colours: [.black], receivedAt: .now)
        let published = state.publish(frame, gpu: nil)
        #expect(!published)
        #expect(state.latest == nil)
        #expect(state.metrics.sampledFrames == 0)
    }

    private func configuration(ip: String, display: UInt32 = 1, fps: Int = 30,
                               model: DreamViewModel = .h6056) throws -> SyncConfiguration {
        try SyncConfiguration(displayID: display, deviceIP: ip, capture: .init(framesPerSecond: fps),
                              layout: model.samplingLayout(), adjustments: .init(),
                              profile: model.capability(), mapping: model.mapping())
    }
}
