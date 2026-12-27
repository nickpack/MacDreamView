import CoreGraphics
import CoreMedia
import CoreVideo
import IOSurface
import ScreenCaptureKit

/// A complete ScreenCaptureKit frame with a surface that can go straight to Metal.
///
/// Treat the surface as read-only and keep the frame alive until any GPU work
/// using it has completed. The frame retains the pixel buffer that owns the surface.
public struct CapturedFrame: @unchecked Sendable {
    public let displayID: CGDirectDisplayID
    public let presentationTime: CMTime
    /// Monotonic time at delivery, used to measure how long downstream work takes.
    public let receivedAt: ContinuousClock.Instant
    public let width: Int
    public let height: Int
    public let surface: IOSurface

    // Retain the producer's pixel buffer so the surface cannot be recycled while in use.
    private let pixelBuffer: CVPixelBuffer

    init?(displayID: CGDirectDisplayID, sample: CMSampleBuffer) {
        let receivedAt = ContinuousClock.now
        guard let pixelBuffer = Self.completePixelBuffer(from: sample),
              let surface = CVPixelBufferGetIOSurface(pixelBuffer)?.takeUnretainedValue() else { return nil }

        self.displayID = displayID
        presentationTime = sample.presentationTimeStamp
        self.receivedAt = receivedAt
        width = CVPixelBufferGetWidth(pixelBuffer)
        height = CVPixelBufferGetHeight(pixelBuffer)
        self.surface = surface
        self.pixelBuffer = pixelBuffer
    }

    static func completePixelBuffer(from sample: CMSampleBuffer) -> CVPixelBuffer? {
        guard sample.isValid, CMSampleBufferDataIsReady(sample),
              let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
                  as? [[SCStreamFrameInfo: Any]],
              let status = attachments.first?[.status] as? Int,
              status == SCFrameStatus.complete.rawValue else { return nil }
        return sample.imageBuffer
    }
}
