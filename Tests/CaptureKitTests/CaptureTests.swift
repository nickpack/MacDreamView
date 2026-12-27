import CoreMedia
import CoreVideo
import Foundation
import ScreenCaptureKit
import Testing
@testable import CaptureKit

struct CaptureTests {
    @Test func captureDimensionsPreserveAspectRatioAndAvoidUpscaling() throws {
        let configuration = try DisplayCaptureConfiguration()
        let landscape = configuration.outputSize(width: 3840, height: 2160)
        let portrait = configuration.outputSize(width: 2160, height: 3840)
        let small = configuration.outputSize(width: 1280, height: 800)
        #expect(landscape.width == 1920 && landscape.height == 1080)
        #expect(portrait.width == 1080 && portrait.height == 1920)
        #expect(small.width == 1280 && small.height == 800)
    }

    @Test func rejectsFramesWithoutSurface() throws {
        try checkFrameBuffer(surfaceBacked: false)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACDREAMVIEW_TEST_IOSURFACE"] == "1",
                   "Opt in on a Mac with IOSurface access"))
    func retainsCompleteSurfaceBackedFrames() throws {
        try checkFrameBuffer(surfaceBacked: true)
    }

    private func checkFrameBuffer(surfaceBacked: Bool) throws {
        var buffer: CVPixelBuffer?
        let attributes = surfaceBacked ? [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary : nil
        let bufferResult = CVPixelBufferCreate(kCFAllocatorDefault, 64, 32, kCVPixelFormatType_32BGRA, attributes, &buffer)
        try #require(bufferResult == kCVReturnSuccess)
        let pixelBuffer = try #require(buffer)

        var format: CMVideoFormatDescription?
        let formatResult = CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescriptionOut: &format
        )
        try #require(formatResult == noErr)
        let description = try #require(format)

        let time = CMTime(value: 7, timescale: 30)
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var result: CMSampleBuffer?
        let sampleResult = CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: pixelBuffer, formatDescription: description,
            sampleTiming: &timing, sampleBufferOut: &result
        )
        try #require(sampleResult == noErr)
        let sample = try #require(result)
        #expect(CapturedFrame.completePixelBuffer(from: sample) == nil)

        let attachments = try #require(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true))
        let attachment = try #require(CFArrayGetValueAtIndex(attachments, 0))
        let metadata = Unmanaged<CFMutableDictionary>.fromOpaque(attachment).takeUnretainedValue()
        let key = SCStreamFrameInfo.status.rawValue as NSString

        func setStatus(_ status: SCFrameStatus) {
            let value = NSNumber(value: status.rawValue)
            CFDictionarySetValue(metadata, Unmanaged.passUnretained(key).toOpaque(),
                                 Unmanaged.passUnretained(value).toOpaque())
        }

        setStatus(.idle)
        #expect(CapturedFrame.completePixelBuffer(from: sample) == nil)

        setStatus(.complete)
        let complete = try #require(CapturedFrame.completePixelBuffer(from: sample))
        #expect(complete === pixelBuffer)
        let frame = CapturedFrame(displayID: 42, sample: sample)
        if surfaceBacked {
            let frame = try #require(frame)
            #expect(frame.displayID == 42)
            #expect(frame.presentationTime == time)
            #expect(frame.width == 64)
            #expect(frame.height == 32)
        } else {
            #expect(frame == nil)
        }
    }

    @Test func validatesCaptureConfiguration() {
        #expect(throws: DisplayCaptureError.self) { try DisplayCaptureConfiguration(framesPerSecond: 0) }
        #expect(throws: DisplayCaptureError.self) { try DisplayCaptureConfiguration(maxDimension: 319) }
        #expect(DisplayCaptureError.permissionRequired.localizedDescription.contains("Screen Recording"))
        #expect(DisplayCaptureError.displayUnavailable(5).localizedDescription.contains("5"))
        #expect(DisplayCaptureError.displayDisconnected(5).localizedDescription.contains("5"))
        #expect(DisplayCaptureError.invalidDisplaySize(5).localizedDescription.contains("5"))
        #expect(DisplayCaptureError.cleanup(capture: "frame", stop: "stream").localizedDescription.contains("frame"))
    }
}
