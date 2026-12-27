import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation
import os
import ScreenCaptureKit

/// Limits the capture cadence and the size of the frames handed to consumers.
public struct DisplayCaptureConfiguration: Equatable, Sendable {
    public static let supportedFPS = 1...60
    public static let supportedMaxDimension = 320...8192

    /// The maximum requested frame rate. An idle screen may deliver fewer frames.
    public let framesPerSecond: Int
    /// The longest output edge in pixels. Smaller source frames keep their original size.
    public let maxDimension: Int

    public init(framesPerSecond: Int = 30, maxDimension: Int = 1920) throws {
        guard Self.supportedFPS.contains(framesPerSecond) else { throw DisplayCaptureError.invalidFrameRate }
        guard Self.supportedMaxDimension.contains(maxDimension) else { throw DisplayCaptureError.invalidDimension }
        self.framesPerSecond = framesPerSecond
        self.maxDimension = maxDimension
    }

    func outputSize(width: CGFloat, height: CGFloat) -> (width: Int, height: Int) {
        let scale = min(1, CGFloat(maxDimension) / max(width, height))
        return (max(1, Int((width * scale).rounded())), max(1, Int((height * scale).rounded())))
    }
}

public enum DisplayCaptureError: LocalizedError, Sendable {
    case permissionRequired
    case displayUnavailable(CGDirectDisplayID)
    case displayDisconnected(CGDirectDisplayID)
    case invalidFrameRate
    case invalidDimension
    case invalidDisplaySize(CGDirectDisplayID)
    case cleanup(capture: String, stop: String)

    public var errorDescription: String? {
        switch self {
        case .permissionRequired:
            "Screen Recording access is required. Allow it in System Settings > Privacy & Security, then quit and reopen the app that is capturing."
        case .displayUnavailable(let id):
            "Display \(id) is unavailable for capture. Select an active display."
        case .displayDisconnected(let id):
            "Display \(id) disconnected. Reconnect it or select another display."
        case .invalidFrameRate:
            "Capture FPS must be in \(DisplayCaptureConfiguration.supportedFPS)."
        case .invalidDimension:
            "Capture maximum dimension must be in \(DisplayCaptureConfiguration.supportedMaxDimension) pixels."
        case .invalidDisplaySize(let id):
            "ScreenCaptureKit reported invalid geometry for display \(id)."
        case .cleanup(let capture, let stop):
            "Capture ended (\(capture)) and stopping the stream failed (\(stop))."
        }
    }
}

/// Owns the ScreenCaptureKit stream for the duration of a consumer operation.
public enum DisplayCapture {
    public typealias Frames = AsyncThrowingStream<CapturedFrame, any Error>

    /// Whether capture ended because someone chose to stop sharing the screen in macOS.
    public static func wasStoppedByUser(_ error: any Error) -> Bool {
        (error as? SCStreamError)?.code == .userStopped
    }

    /// Captures the requested display as SDR sRGB BGRA frames. Screen Recording
    /// permission must already be granted.
    ///
    /// A slow consumer sees the newest unread complete frame. The stream stops
    /// when the consumer returns, the display disconnects, or the task is cancelled.
    @MainActor
    public static func run(
        displayID: CGDirectDisplayID,
        configuration: DisplayCaptureConfiguration,
        consume: @escaping @Sendable (Frames) async throws -> Void
    ) async throws {
        try Task.checkCancellation()
        guard ScreenRecordingPermission.isGranted else { throw DisplayCaptureError.permissionRequired }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            throw DisplayCaptureError.displayUnavailable(displayID)
        }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let width = filter.contentRect.width * CGFloat(filter.pointPixelScale)
        let height = filter.contentRect.height * CGFloat(filter.pointPixelScale)
        guard width.isFinite, height.isFinite, width > 0, height > 0 else {
            throw DisplayCaptureError.invalidDisplaySize(displayID)
        }

        let size = configuration.outputSize(width: width, height: height)
        let settings = SCStreamConfiguration()
        settings.width = size.width
        settings.height = size.height
        settings.minimumFrameInterval = CMTime(value: 1, timescale: Int32(configuration.framesPerSecond))
        settings.queueDepth = 3
        settings.pixelFormat = kCVPixelFormatType_32BGRA
        settings.colorSpaceName = CGColorSpace.sRGB
        settings.showsCursor = false
        settings.capturesAudio = false

        let (frames, continuation) = Frames.makeStream(bufferingPolicy: .bufferingNewest(1))
        let output = DisplayStreamOutput(displayID: displayID, frames: continuation)
        let stream = SCStream(filter: filter, configuration: settings, delegate: output)
        try stream.addStreamOutput(output, type: .screen,
                                   sampleHandlerQueue: DispatchQueue(label: "MacDreamView.ScreenFrames", qos: .userInitiated))
        defer {
            continuation.finish()
            try? stream.removeStreamOutput(output, type: .screen)
        }
        try Task.checkCancellation()
        try await stream.startCapture()

        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { try await consume(frames) }
                group.addTask { try await Self.watchConnection(displayID) }
                // If the display disappears first, still wait for the consumer
                // to release its resources and report any cleanup error.
                let first = await group.nextResult()
                group.cancelAll()
                var failure: (any Error)?
                if case .failure(let error) = first { failure = error }
                while let result = await group.nextResult() {
                    if case .failure(let error) = result, !(error is CancellationError),
                       failure == nil || failure is CancellationError { failure = error }
                }
                if let failure { throw failure }
            }
            try Task.checkCancellation()
        } catch let captureError {
            do {
                try await stop(stream, output: output)
            } catch {
                throw DisplayCaptureError.cleanup(capture: captureError.localizedDescription, stop: error.localizedDescription)
            }
            if CGDisplayIsOnline(displayID) == 0 { throw DisplayCaptureError.displayDisconnected(displayID) }
            throw captureError
        }
        try await stop(stream, output: output)
    }

    private static func watchConnection(_ id: CGDirectDisplayID) async throws {
        let clock = ContinuousClock()
        while true {
            try Task.checkCancellation()
            guard CGDisplayIsOnline(id) != 0 else { throw DisplayCaptureError.displayDisconnected(id) }
            try await clock.sleep(until: clock.now + .milliseconds(500), tolerance: .milliseconds(100))
        }
    }

    @MainActor
    private static func stop(_ stream: SCStream, output: DisplayStreamOutput) async throws {
        do {
            try await stream.stopCapture()
        } catch {
            // A delegate-reported stop has already ended the stream.
            if !output.didStop { throw error }
        }
    }
}

private final class DisplayStreamOutput: NSObject, SCStreamOutput, SCStreamDelegate, Sendable {
    private let displayID: CGDirectDisplayID
    private let frames: DisplayCapture.Frames.Continuation
    private let stopped = OSAllocatedUnfairLock(initialState: false)

    init(displayID: CGDirectDisplayID, frames: DisplayCapture.Frames.Continuation) {
        self.displayID = displayID
        self.frames = frames
    }

    var didStop: Bool { stopped.withLock { $0 } }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let frame = CapturedFrame(displayID: displayID, sample: sampleBuffer) else { return }
        frames.yield(frame)
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        stopped.withLock { $0 = true }
        frames.finish(throwing: error)
    }
}
