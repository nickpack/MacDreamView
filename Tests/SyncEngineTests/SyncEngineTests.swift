import Darwin
import GoveeKit
import Testing
@testable import ColourEngine
@testable import SyncEngine

struct SyncEngineTests {
    @Test func referenceMappingDrivesEachBarBottomToTop() throws {
        let logical = (1...6).map { SampledRGB(r: UInt8($0), g: 0, b: 0) }
        let packet = try SegmentMapping.h6056Reference.packetColours(logical)
        #expect(packet.map(\.r) == [3, 2, 1, 6, 5, 4])
    }

    @Test func nativeMappingEncodesTwelveDiscreteColoursBottomToTop() throws {
        let profile = GoveeCapabilityProfile.h6056Native
        let logical = (1...12).map { SampledRGB(r: UInt8($0), g: 0, b: 0) }
        let colours = try SegmentMapping.h6056Native.packetColours(logical)
        #expect(colours.map(\.r) == [6, 5, 4, 3, 2, 1, 12, 11, 10, 9, 8, 7])
        #expect(colours.count == profile.segmentCount)
        let bytes = try RazerPacket.colours(colours, mode: profile.mode).encode(format: profile.format)
        #expect(Array(bytes.prefix(6)) == [0xBB, 0, 38, 0xB0, 0, 12])
        #expect(try RazerPacket.decode(bytes, format: profile.format) == .colours(colours, mode: .discrete))
    }

    @Test func mappingRejectsMissingRepeatedAndOutOfRangeZones() throws {
        #expect(throws: SyncError.self) { try SegmentMapping(packetOrder: [1, 1]) }
        #expect(throws: SyncError.self) { try SegmentMapping(packetOrder: [0, 1]) }
        #expect(throws: SyncError.self) { try SegmentMapping(packetOrder: [1, 3]) }
        #expect(throws: SyncError.self) { try SegmentMapping(packetOrder: []) }
        #expect(throws: SyncError.self) { try SegmentMapping.h6056Reference.packetColours([]) }
        let rotation = try SegmentMapping(packetOrder: [2, 3, 1])
        let logical = (1...3).map { SampledRGB(r: UInt8($0), g: 0, b: 0) }
        #expect(try rotation.packetColours(logical).map(\.r) == [2, 3, 1])
    }

    @Test func slowSenderReceivesOnlyLatestAndCanReplayStaticColour() {
        let start = ContinuousClock.now
        var state = LatestColours()
        let red = PendingColourFrame(colours: [RGB(255, 0, 0)], receivedAt: start)
        let blue = PendingColourFrame(colours: [RGB(0, 0, 255)], receivedAt: start + .milliseconds(10))
        #expect(state.take(replay: true) == nil)
        state.publish(red, gpu: 0.001)
        state.publish(blue, gpu: 0.003)

        let next = state.take(replay: false)
        #expect(next?.frame.colours == blue.colours)
        #expect(next?.fresh == true)
        state.recordSend(age: .milliseconds(5))
        #expect(state.take(replay: false) == nil)

        let replay = state.take(replay: true)
        #expect(replay?.frame.colours == blue.colours)
        #expect(replay?.fresh == false)
        state.recordSend(age: nil)
        #expect(state.metrics.supersededSamples == 1)
        #expect(state.metrics.sampledFrames == 2)
        #expect(state.metrics.sentFrames == 2)
        #expect(state.metrics.replayedFrames == 1)
        #expect(state.metrics.meanCallbackToSendSeconds == 0.005)
        #expect(state.metrics.peakCallbackToSendSeconds == 0.005)
        #expect(state.metrics.meanGPUSeconds == 0.002)
    }

    @Test func retriesTransientUDPFailuresOnly() {
        #expect(ScreenLightingSync.canRetry(GoveeError.socket(operation: "send", code: ENETUNREACH)))
        #expect(ScreenLightingSync.canRetry(GoveeError.cleanup(operation: "send", release: "release")))
        #expect(!ScreenLightingSync.canRetry(GoveeError.socket(operation: "send", code: EPERM)))
        #expect(!ScreenLightingSync.canRetry(GoveeError.invalidAddress("invalid")))
        #expect(!ScreenLightingSync.canRetry(CancellationError()))
    }
}
