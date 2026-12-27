@testable import ColourEngine
import Testing
@testable import CaptureCLI
@testable import SyncEngine

struct CaptureCLITests {
    @Test func parsesDisplayAndSamplingOptions() throws {
        guard case .list = try CaptureCLI.parse(["list"]),
              case .permission = try CaptureCLI.parse(["permission"]),
              case .run(let plain) = try CaptureCLI.parse(["run", "--display", "5"]),
              case .run(let sampled) = try CaptureCLI.parse([
                "run", "--display", "7", "--fps", "25", "--max-dimension", "1280", "--seconds", "1.5",
                "--sample", "--edge-depth", "0.2", "--smoothing", "0", "--brightness", "1.5",
                "--saturation", "1.25", "--gamma", "2", "--black-level", "0.05"
              ]) else {
            Issue.record("Unexpected command")
            return
        }
        #expect(plain.displayID == 5)
        #expect(plain.configuration.framesPerSecond == 30)
        #expect(plain.duration == nil)
        #expect(plain.sampling == nil)
        #expect(sampled.displayID == 7)
        #expect(sampled.configuration.framesPerSecond == 25)
        #expect(sampled.configuration.maxDimension == 1280)
        #expect(sampled.duration == .milliseconds(1500))
        let sampling = try #require(sampled.sampling)
        #expect(sampling.layout.regions.count == 6)
        #expect(sampling.adjustments.brightness == 1.5)
        #expect(sampling.adjustments.saturation == 1.25)
        #expect(sampling.adjustments.gamma == 2)
        #expect(sampling.adjustments.blackLevel == 0.05)
        #expect(sampling.adjustments.smoothingSeconds == 0)
    }

    @Test func parsesSyncProfilesAndCustomOrder() throws {
        let base = ["sync", "--display", "5", "--ip", "192.0.2.44"]
        guard case .sync(let legacy) = try CaptureCLI.parse(base),
              case .sync(let native) = try CaptureCLI.parse(base + ["--model", "h6056", "--segments", "12", "--send-fps", "20"]),
              case .sync(let custom) = try CaptureCLI.parse(base + ["--map", "1,3,2,4,6,5"]),
              case .sync(let additional) = try CaptureCLI.parse(base + ["--model", "h6046"]) else {
            Issue.record("Expected sync commands")
            return
        }
        #expect(legacy.segmentCount == 6)
        #expect(legacy.mapping.packetOrder == [3, 2, 1, 6, 5, 4])
        #expect(native.segmentCount == 12)
        #expect(native.deviceIP == "192.0.2.44")
        #expect(native.sendInterval == .milliseconds(50))
        #expect(custom.mapping.packetOrder == [1, 3, 2, 4, 6, 5])
        #expect(additional.segmentCount > 0)
        #expect(additional.layout.regions.count == additional.segmentCount)
    }

    @Test(arguments: [
        [], ["bad"], ["list", "--display", "5"], ["run"], ["run", "--display", "0"],
        ["run", "--display", "--sample"], ["run", "--display", "5", "--display", "6"],
        ["run", "--display", "5", "--sample", "--sample"], ["run", "--display", "5", "--bad", "1"],
        ["run", "--display", "5", "--fps", "61"], ["run", "--display", "5", "--max-dimension", "12"],
        ["run", "--display", "5", "--seconds", "0"], ["run", "--display", "5", "--gamma", "1"],
        ["run", "--display", "5", "--sample", "--gamma", "NaN"],
        ["sync", "--display", "5"],
        ["sync", "--display", "5", "--ip", "invalid"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--send-fps", "0"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--model", "unknown"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--model", "H6046", "--segments", "999"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--segments", "999"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--map", "1,2,3,4,5,"],
        ["sync", "--display", "5", "--ip", "192.0.2.44", "--map", "1,2,3,4,5,5"]
    ])
    func rejectsInvalidArguments(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try CaptureCLI.parse(arguments) }
    }

    @Test func reportsLatestPaletteAndResetsIntervalTimings() throws {
        var statistics = CaptureStatistics()
        let first = statistics.record(nil)
        let second = statistics.record(ColourSample(colours: [SampledRGB(r: 0, g: 0, b: 0)], gpuSeconds: 0.0001, wallSeconds: 0.001))
        let third = statistics.record(ColourSample(colours: [SampledRGB(r: 255, g: 16, b: 1)], gpuSeconds: nil, wallSeconds: 0.003))
        #expect(first)
        #expect(!second)
        #expect(!third)
        let snapshot = statistics.finishInterval()
        #expect(snapshot.total == 3)
        let interval = try #require(snapshot.sampling)
        #expect(interval.description(names: ["edge"]) == "  edge=#FF1001\n  2.000 ms average wall, 0.100 ms average GPU (2 samples)")
        #expect(statistics.finishInterval().sampling == nil)
        _ = statistics.record(ColourSample(colours: [SampledRGB(r: 1, g: 2, b: 3)], gpuSeconds: nil, wallSeconds: 0.001))
        let next = statistics.finishInterval()
        #expect(next.total == 4)
        #expect(next.sampling?.description(names: ["edge"]).contains("GPU timing unavailable") == true)
    }
}
