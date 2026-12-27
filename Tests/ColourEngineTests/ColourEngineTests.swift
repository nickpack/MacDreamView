import CoreVideo
import Foundation
import IOSurface
import Metal
import Testing
@testable import ColourEngine

struct ColourEngineTests {
    @Test func locatesTheShaderInTheInstalledAppBundleAndInSwiftPM() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacDreamViewTests-\(UUID().uuidString).app", isDirectory: true)
        let contents = root.appendingPathComponent("Contents", isDirectory: true)
        let packageBundle = contents.appendingPathComponent("Resources/MacDreamView_ColourEngine.bundle", isDirectory: true)
        let shaders = packageBundle.appendingPathComponent("Contents/Resources/Shaders", isDirectory: true)
        try FileManager.default.createDirectory(at: shaders, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for directory in [contents, packageBundle.appendingPathComponent("Contents")] {
            let plist = try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": "org.macdreamview.tests.\(UUID().uuidString)"],
                format: .xml, options: 0
            )
            try plist.write(to: directory.appendingPathComponent("Info.plist"))
        }
        let installedShader = shaders.appendingPathComponent("RegionAverage.metal")
        let bundledShader = try #require(MetalColourSampler.shaderURL(in: .main))
        let source = try String(contentsOf: bundledShader, encoding: .utf8)
        #expect(source.contains("kernel void averageRegions"))
        try source.write(to: installedShader, atomically: true, encoding: .utf8)
        let app = try #require(Bundle(url: root))
        let resolved = MetalColourSampler.shaderURL(in: app)
        #expect(resolved?.resolvingSymlinksInPath() == installedShader.resolvingSymlinksInPath())
    }

    @Test func edgeZonesFollowScreenOrderAndPartitionOddHeights() throws {
        let layout = try SamplingLayout.h6056(depth: 0.2)
        #expect(layout.regions.map(\.name) == ["left-top", "left-middle", "left-bottom",
                                               "right-top", "right-middle", "right-bottom"])
        #expect(layout.regions.map { $0.pixelBounds(width: 100, height: 11) } == [
            SIMD4(0, 0, 20, 3), SIMD4(0, 3, 20, 7), SIMD4(0, 7, 20, 11),
            SIMD4(80, 0, 100, 3), SIMD4(80, 3, 100, 7), SIMD4(80, 7, 100, 11)
        ])
        #expect(layout.regions.allSatisfy { $0.pixelBounds(width: 1, height: 1) == SIMD4(0, 0, 1, 1) })
        #expect(throws: ColourEngineError.self) { try SamplingLayout.h6056(depth: .nan) }
        #expect(throws: ColourEngineError.self) { try SamplingLayout.h6056(depth: 0.51) }
        #expect(throws: ColourEngineError.self) { try SamplingLayout(regions: []) }
        #expect(throws: ColourEngineError.self) {
            try SamplingRegion(name: "invalid", left: 0.5, top: 0, right: 0.4, bottom: 1)
        }
    }

    @Test func linearSmoothingUsesElapsedPresentationTimeAndResetsOnTimelineChanges() throws {
        var processor = try ColourProcessor(adjustments: .init(smoothingSeconds: 1))
        let black = [SIMD4<Float>(0, 0, 0, 0)]
        let red = [SIMD4<Float>(1, 0, 0, 0)]
        let first = black.withUnsafeBufferPointer { processor.process($0, timestamp: 0) }
        let second = red.withUnsafeBufferPointer { processor.process($0, timestamp: log(2.0)) }
        #expect(first == [SampledRGB(r: 0, g: 0, b: 0)])
        #expect(second == [SampledRGB(r: 188, g: 0, b: 0)])

        let reset = red.withUnsafeBufferPointer { processor.process($0, timestamp: -1) }
        #expect(reset == [SampledRGB(r: 255, g: 0, b: 0)])
        let invalidTime = black.withUnsafeBufferPointer { processor.process($0, timestamp: .nan) }
        #expect(invalidTime == first)
    }

    @Test func smoothingReachesTheFinalColourWithoutNewFrames() throws {
        var processor = try ColourProcessor(adjustments: .init())
        let red = [SIMD4<Float>(1, 0, 0, 0)]
        let black = [SIMD4<Float>(0, 0, 0, 0)]
        _ = red.withUnsafeBufferPointer { processor.process($0, timestamp: 0) }
        #expect(processor.isSettled)
        let partial = black.withUnsafeBufferPointer { processor.process($0, timestamp: 1.0 / 30) }
        #expect(partial[0].r > 200)
        #expect(!processor.isSettled)
        var last = partial
        for _ in 0..<60 { last = processor.settle(elapsed: 1.0 / 30) ?? last }
        #expect(last == [SampledRGB(r: 0, g: 0, b: 0)])
        #expect(processor.isSettled)
        let finished = processor.settle(elapsed: 1)
        #expect(finished == nil)

        // Settling runs ahead of the capture clock. The next frame must still be smoothed.
        var ahead = try ColourProcessor(adjustments: .init())
        _ = red.withUnsafeBufferPointer { ahead.process($0, timestamp: 0) }
        _ = black.withUnsafeBufferPointer { ahead.process($0, timestamp: 0.03) }
        let settled = ahead.settle(elapsed: 0.05)
        let next = black.withUnsafeBufferPointer { ahead.process($0, timestamp: 0.07) }
        #expect(next == settled)
    }

    @Test func cropsSteadyMatchingBarsAndOpensUpAtOnce() {
        func lines(_ leading: Int, _ trailing: Int) -> [Float] {
            (0..<180).map { $0 < leading || $0 >= 180 - trailing ? 0.01 : 0.6 }
        }
        let full = lines(0, 0)
        var detector = LetterboxDetector()
        func insets(_ rows: [Float], _ columns: [Float], at time: Double) -> ContentInsets {
            detector.update(rows: rows, columns: columns, timestamp: time)
        }
        let cropped = ContentInsets(top: 23.5 / 180, bottom: 23.5 / 180)
        #expect(insets(lines(23, 23), full, at: 0) == .none)
        #expect(insets(lines(23, 23), full, at: 1) == .none)
        #expect(insets(lines(23, 23), full, at: 2.1) == cropped)
        // Black frames and dark scenes keep the crop. Content in a bar removes it.
        #expect(insets(lines(180, 0), lines(180, 0), at: 3) == cropped)
        #expect(insets(lines(30, 30), full, at: 4) == cropped)
        #expect(insets(full, full, at: 5) == .none)

        // One dark edge, or bars too large for any film, are not a letterbox.
        for (leading, trailing) in [(40, 0), (40, 20), (70, 70)] {
            var other = LetterboxDetector()
            _ = other.update(rows: lines(leading, trailing), columns: full, timestamp: 0)
            let result = other.update(rows: lines(leading, trailing), columns: full, timestamp: 10)
            #expect(result == .none)
        }
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
    func samplesThePictureInsideAPillarboxedFrame() async throws {
        let width = 640, height = 360, bar = 80
        let surface = try #require(IOSurfaceCreate([
            kIOSurfaceWidth: width, kIOSurfaceHeight: height, kIOSurfaceBytesPerElement: 4,
            kIOSurfacePixelFormat: Int(kCVPixelFormatType_32BGRA)
        ] as CFDictionary))
        IOSurfaceLock(surface, [], nil)
        let pixels = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
        for row in 0..<height {
            for column in 0..<width {
                let offset = row * IOSurfaceGetBytesPerRow(surface) + 4 * column
                let isPicture = (bar..<(width - bar)).contains(column)
                for (channel, value) in [0, 0, isPicture ? 255 : 0, 255].enumerated() { pixels[offset + channel] = UInt8(value) }
            }
        }
        IOSurfaceUnlock(surface, [], nil)
        let plain = try MetalColourSampler(layout: .h6056(), adjustments: .init(smoothingSeconds: 0))
        let cropping = try MetalColourSampler(layout: .h6056(), adjustments: .init(smoothingSeconds: 0), ignoresBlackBars: true)
        let black = SampledRGB(r: 0, g: 0, b: 0)
        let red = SampledRGB(r: 255, g: 0, b: 0)
        for time in [0.0, 1.0] {
            let sample = try await cropping.sample(surface: surface, timestamp: time)
            #expect(sample.colours == Array(repeating: black, count: 6))
        }
        let cropped = try await cropping.sample(surface: surface, timestamp: 2.5)
        #expect(cropped.colours == Array(repeating: red, count: 6))
        let uncropped = try await plain.sample(surface: surface, timestamp: 2.5)
        #expect(uncropped.colours == Array(repeating: black, count: 6))
    }

    @Test func nativeLayoutDividesEachEdgeIntoSixRows() throws {
        let layout = try SamplingLayout.h6056(depth: 0.125, zonesPerBar: 6)
        let bounds = layout.regions.map { $0.pixelBounds(width: 1920, height: 1080) }
        #expect(bounds.count == 12)
        for row in 0..<6 {
            let top = UInt32(row * 180)
            let bottom = top + 180
            #expect(bounds[row] == SIMD4(0, top, 240, bottom))
            #expect(bounds[row + 6] == SIMD4(1680, top, 1920, bottom))
        }
    }

    @Test func brightnessSaturationGammaAndBlackLevelAffectOutput() throws {
        let input = [SIMD4<Float>(1, 0, 0, 0)]
        var dim = try ColourProcessor(adjustments: .init(brightness: 0.5, smoothingSeconds: 0))
        var grey = try ColourProcessor(adjustments: .init(saturation: 0, smoothingSeconds: 0))
        var gamma = try ColourProcessor(adjustments: .init(brightness: 0.5, gamma: 2, smoothingSeconds: 0))
        var cutoff = try ColourProcessor(adjustments: .init(brightness: 0.5, blackLevel: 0.8, smoothingSeconds: 0))
        #expect(input.withUnsafeBufferPointer { dim.process($0, timestamp: 0) } == [SampledRGB(r: 188, g: 0, b: 0)])
        #expect(input.withUnsafeBufferPointer { grey.process($0, timestamp: 0) } == [SampledRGB(r: 127, g: 127, b: 127)])
        #expect(input.withUnsafeBufferPointer { gamma.process($0, timestamp: 0) } == [SampledRGB(r: 138, g: 0, b: 0)])
        #expect(input.withUnsafeBufferPointer { cutoff.process($0, timestamp: 0) } == [SampledRGB(r: 0, g: 0, b: 0)])
    }

    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "Requires a Metal device"))
    func metalReducesSixZonesAndAveragesInLinearLight() async throws {
        let sampler = try MetalColourSampler(layout: .h6056(depth: 0.25), adjustments: .init(smoothingSeconds: 0))
        let expected = [
            SampledRGB(r: 255, g: 0, b: 0), SampledRGB(r: 0, g: 255, b: 0), SampledRGB(r: 0, g: 0, b: 255),
            SampledRGB(r: 255, g: 255, b: 0), SampledRGB(r: 0, g: 255, b: 255), SampledRGB(r: 255, g: 0, b: 255)
        ]

        func fixture(palette: [SampledRGB], halfBlack: Bool) throws -> IOSurface {
            let properties = [
                kIOSurfaceWidth: 12, kIOSurfaceHeight: 6, kIOSurfaceBytesPerRow: 256,
                kIOSurfaceBytesPerElement: 4, kIOSurfacePixelFormat: Int(kCVPixelFormatType_32BGRA)
            ] as CFDictionary
            let surface = try #require(IOSurfaceCreate(properties))
            let lock = IOSurfaceLock(surface, [], nil)
            try #require(lock == 0)
            defer { IOSurfaceUnlock(surface, [], nil) }
            let pixels = IOSurfaceGetBaseAddress(surface).assumingMemoryBound(to: UInt8.self)
            let bytesPerRow = IOSurfaceGetBytesPerRow(surface)
            for row in 0..<6 {
                for column in 0..<12 {
                    let colour: SampledRGB
                    if (3..<9).contains(column) || (halfBlack && row % 2 != 0) {
                        colour = SampledRGB(r: 0, g: 0, b: 0)
                    } else {
                        colour = palette[row / 2 + (column < 3 ? 0 : 3)]
                    }
                    let offset = row * bytesPerRow + 4 * column
                    pixels[offset] = colour.b
                    pixels[offset + 1] = colour.g
                    pixels[offset + 2] = colour.r
                    pixels[offset + 3] = 255
                }
            }
            return surface
        }

        let stripes = try fixture(palette: expected, halfBlack: false)
        let zones = try await sampler.sample(surface: stripes, timestamp: 0)
        #expect(zones.colours == expected)
        #expect(zones.wallSeconds > 0)

        let white = SampledRGB(r: 255, g: 255, b: 255)
        let halfWhite = try fixture(palette: Array(repeating: white, count: 6), halfBlack: true)
        let blend = try await sampler.sample(surface: halfWhite, timestamp: 1)
        #expect(blend.colours == Array(repeating: SampledRGB(r: 188, g: 188, b: 188), count: 6))
    }
}
