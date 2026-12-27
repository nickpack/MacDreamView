import CoreVideo
import Foundation
import IOSurface
import Metal

/// The reduced colours and timing for one frame.
public struct ColourSample: Sendable {
    /// One colour per region, in the order the layout defines.
    public let colours: [SampledRGB]
    /// Time spent on the GPU, when Metal reports usable command timestamps.
    public let gpuSeconds: Double?
    /// Time from command preparation through GPU completion and colour adjustment.
    public let wallSeconds: Double
}

/// Averages regions on the GPU and reads back only one colour per region.
/// Reuse an instance across frames so it can keep its buffers and smoothing history.
public actor MetalColourSampler {
    private let device: any MTLDevice
    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    private let linePipeline: any MTLComputePipelineState
    private let regions: any MTLBuffer
    private let averages: any MTLBuffer
    private let lines: any MTLBuffer
    private let layout: SamplingLayout
    private var processor: ColourProcessor
    private var dimensions: SIMD2<Int>?
    /// Nil if the whole frame should always be sampled.
    private var letterbox: LetterboxDetector?
    private var insets = ContentInsets.none
    private var inFlight = false
    private static let threadsPerZone = 64
    private static let threadsPerLineGroup = 8

    /// Pass true for `ignoresBlackBars` to sample the edges of the picture instead of
    /// the edges of the screen when a film is letterboxed or pillarboxed.
    public init(layout: SamplingLayout, adjustments: ColourAdjustments, ignoresBlackBars: Bool = false) throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw ColourEngineError.metalUnavailable }
        guard let queue = device.makeCommandQueue() else { throw ColourEngineError.setup("Could not create a command queue.") }
        guard let url = Self.shaderURL(in: .main) else {
            throw ColourEngineError.setup("The RegionAverage shader resource is missing.")
        }
        let pipeline: any MTLComputePipelineState
        let linePipeline: any MTLComputePipelineState
        do {
            let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
            guard let shader = library.makeFunction(name: "averageRegions") else {
                throw ColourEngineError.setup("The averageRegions kernel is missing.")
            }
            guard let lineShader = library.makeFunction(name: "lineBrightness") else {
                throw ColourEngineError.setup("The lineBrightness kernel is missing.")
            }
            pipeline = try device.makeComputePipelineState(function: shader)
            linePipeline = try device.makeComputePipelineState(function: lineShader)
        } catch {
            throw ColourEngineError.setup(error.localizedDescription)
        }
        guard pipeline.maxTotalThreadsPerThreadgroup >= Self.threadsPerZone,
              linePipeline.maxTotalThreadsPerThreadgroup >= Self.threadsPerLineGroup,
              let lines = device.makeBuffer(length: 2 * LetterboxDetector.lineCount * MemoryLayout<Float>.stride,
                                            options: .storageModeShared),
              let regions = device.makeBuffer(length: layout.regions.count * MemoryLayout<SIMD4<UInt32>>.stride,
                                              options: .storageModeShared),
              let averages = device.makeBuffer(length: layout.regions.count * MemoryLayout<SIMD4<Float>>.stride,
                                               options: .storageModeShared) else {
            throw ColourEngineError.setup("Could not allocate the region/result buffers or configure the threadgroup.")
        }

        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.linePipeline = linePipeline
        self.regions = regions
        self.averages = averages
        self.lines = lines
        letterbox = ignoresBlackBars ? LetterboxDetector() : nil
        self.layout = layout
        processor = ColourProcessor(adjustments: adjustments)
    }

    static func shaderURL(in bundle: Bundle) -> URL? {
        // Some SwiftPM toolchains only look beside the executable or in the build directory.
        let resources = bundle.resourceURL.flatMap {
            Bundle(url: $0.appendingPathComponent("MacDreamView_ColourEngine.bundle"))
        } ?? .module
        return resources.url(forResource: "RegionAverage", withExtension: "metal", subdirectory: "Shaders")
    }

    /// Samples a BGRA8 sRGB surface at the frame's presentation time, in seconds.
    ///
    /// Keep the owning frame alive until this returns, even on cancellation.
    /// A sampler accepts one frame at a time.
    public func sample(surface: IOSurface, timestamp: Double) async throws -> ColourSample {
        try Task.checkCancellation()
        guard !inFlight else { throw ColourEngineError.busy }
        let width = IOSurfaceGetWidth(surface)
        let height = IOSurfaceGetHeight(surface)
        let format = IOSurfaceGetPixelFormat(surface)
        guard width > 0, height > 0, format == kCVPixelFormatType_32BGRA || format == 0,
              IOSurfaceGetBytesPerElement(surface) == 4 else {
            throw ColourEngineError.invalidSurface
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm,
                                                                   width: width, height: height, mipmapped: false)
        descriptor.storageMode = .shared
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
            throw ColourEngineError.invalidSurface
        }
        return try await sample(texture: texture, timestamp: timestamp)
    }

    /// False while the colours are still easing towards the last frame.
    /// Keep calling `settle` until this is true if no new frame arrives.
    public var isSettled: Bool { processor.isSettled }

    /// Continues smoothing without a new frame. Returns nil if there is nothing to update.
    public func settle(elapsed: Double) -> ColourSample? {
        guard !inFlight, let colours = processor.settle(elapsed: elapsed) else { return nil }
        return ColourSample(colours: colours, gpuSeconds: nil, wallSeconds: 0)
    }

    private func sample(texture: any MTLTexture, timestamp: Double) async throws -> ColourSample {
        try Task.checkCancellation()
        guard !inFlight else { throw ColourEngineError.busy }
        inFlight = true
        defer { inFlight = false }
        let start = ContinuousClock.now

        let size = SIMD2(texture.width, texture.height)
        if dimensions != size {
            // A resized display needs new pixel bounds and a fresh smoothing history.
            dimensions = size
            if letterbox != nil { letterbox = LetterboxDetector() }
            insets = .none
            updateBounds(size)
            processor.reset()
        }

        var gpuSeconds = try await reduce(texture)
        try Task.checkCancellation()
        if letterbox != nil {
            let count = LetterboxDetector.lineCount
            let values = UnsafeBufferPointer(start: lines.contents().bindMemory(to: Float.self, capacity: 2 * count), count: 2 * count)
            let detected = letterbox?.update(rows: values.prefix(count), columns: values.suffix(count), timestamp: timestamp) ?? .none
            if detected != insets {
                // This may be the last frame for a while, so sample it again with the new bounds.
                insets = detected
                updateBounds(size)
                let extra = try await reduce(texture)
                gpuSeconds = gpuSeconds.flatMap { first in extra.map { first + $0 } }
                try Task.checkCancellation()
            }
        }

        let result = averages.contents().bindMemory(to: SIMD4<Float>.self, capacity: layout.regions.count)
        let colours = processor.process(UnsafeBufferPointer(start: result, count: layout.regions.count), timestamp: timestamp)
        let elapsed = start.duration(to: .now).components
        let wallSeconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        return ColourSample(colours: colours, gpuSeconds: gpuSeconds, wallSeconds: wallSeconds)
    }

    private func updateBounds(_ size: SIMD2<Int>) {
        let bounds = regions.contents().bindMemory(to: SIMD4<UInt32>.self, capacity: layout.regions.count)
        for (index, region) in layout.regions.enumerated() {
            bounds[index] = region.pixelBounds(width: size.x, height: size.y, insets: insets)
        }
    }

    /// Runs the shaders and returns the GPU time, if Metal reports it.
    private func reduce(_ texture: any MTLTexture) async throws -> Double? {
        guard let command = queue.makeCommandBuffer(), let encoder = command.makeComputeCommandEncoder() else {
            throw ColourEngineError.processing("Could not create a command buffer or encoder.")
        }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(texture, index: 0)
        encoder.setBuffer(regions, offset: 0, index: 0)
        encoder.setBuffer(averages, offset: 0, index: 1)
        encoder.dispatchThreadgroups(MTLSize(width: layout.regions.count, height: 1, depth: 1),
                                     threadsPerThreadgroup: MTLSize(width: Self.threadsPerZone, height: 1, depth: 1))
        if letterbox != nil {
            encoder.setComputePipelineState(linePipeline)
            encoder.setBuffer(lines, offset: 0, index: 0)
            encoder.dispatchThreadgroups(
                MTLSize(width: 2 * LetterboxDetector.lineCount / Self.threadsPerLineGroup, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: Self.threadsPerLineGroup, height: 1, depth: 1)
            )
        }
        encoder.endEncoding()

        // Let an already committed command finish before the caller can release the frame.
        return try await withCheckedThrowingContinuation { continuation in
            command.addCompletedHandler { finished in
                guard finished.status == .completed else {
                    continuation.resume(throwing: ColourEngineError.processing(
                        finished.error?.localizedDescription ?? "The GPU command did not complete."
                    ))
                    return
                }
                let elapsed = finished.gpuEndTime - finished.gpuStartTime
                continuation.resume(returning: finished.gpuStartTime > 0 && elapsed > 0 ? elapsed : nil)
            }
            command.commit()
        }
    }
}
