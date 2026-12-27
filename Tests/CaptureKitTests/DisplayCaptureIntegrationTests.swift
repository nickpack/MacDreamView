import Foundation
import Testing
import CaptureKit

@MainActor
struct DisplayCaptureIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACDREAMVIEW_TEST_DISPLAY_ID"] != nil,
                   "Set MACDREAMVIEW_TEST_DISPLAY_ID to opt into live screen capture"))
    func capturesFramesFromExplicitDisplay() async throws {
        let value = try #require(ProcessInfo.processInfo.environment["MACDREAMVIEW_TEST_DISPLAY_ID"])
        let id = try #require(UInt32(value), "Use a display ID from capture list")
        try #require(ScreenRecordingPermission.isGranted, "Grant Screen Recording access before running this test")
        try #require(CaptureDisplays.connected().contains { $0.id == id })
        let configuration = try DisplayCaptureConfiguration(framesPerSecond: 15, maxDimension: 640)
        try await withThrowingTaskGroup(of: Void.self) { group in
            defer { group.cancelAll() }
            group.addTask {
                try await DisplayCapture.run(displayID: id, configuration: configuration) { frames in
                    for try await frame in frames {
                        #expect(frame.displayID == id)
                        #expect((1...640).contains(frame.width))
                        #expect((1...640).contains(frame.height))
                        return
                    }
                    Issue.record("ScreenCaptureKit ended before delivering a complete frame")
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(8))
                Issue.record("Timed out waiting for a complete frame. Move a window on the selected display during the test.")
            }
            _ = try await group.next()
        }
    }
}
