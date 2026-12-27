import Foundation
import simd

/// An adjusted 8-bit colour for one sampling region.
public struct SampledRGB: Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8
}

/// Brightness and saturation apply in linear light. Gamma and the black cutoff
/// apply to the encoded output.
public struct ColourAdjustments: Hashable, Sendable {
    public let brightness: Float
    public let saturation: Float
    public let gamma: Float
    public let blackLevel: Float
    /// The smoothing time constant in seconds. Zero disables smoothing.
    public let smoothingSeconds: Double

    public init(
        brightness: Float = 1, saturation: Float = 1, gamma: Float = 1,
        blackLevel: Float = 0, smoothingSeconds: Double = 0.1
    ) throws {
        guard (0...2).contains(brightness), (0...2).contains(saturation) else {
            throw ColourEngineError.invalidAdjustment("Brightness and saturation must be between 0 and 2.")
        }
        guard (0.1...5).contains(gamma), (0...1).contains(blackLevel) else {
            throw ColourEngineError.invalidAdjustment("Gamma must be between 0.1 and 5, and black level between 0 and 1.")
        }
        guard (0...5).contains(smoothingSeconds) else {
            throw ColourEngineError.invalidAdjustment("Smoothing time must be between 0 and 5 seconds.")
        }
        self.brightness = brightness
        self.saturation = saturation
        self.gamma = gamma
        self.blackLevel = blackLevel
        self.smoothingSeconds = smoothingSeconds
    }
}

struct ColourProcessor {
    let adjustments: ColourAdjustments
    /// Close enough to the target to be the same 8-bit colour, even in the darkest shades.
    private static let settledDistance: Float = 1e-4

    private var current: [SIMD3<Float>] = []
    private var targets: [SIMD3<Float>] = []
    private var lastFrame: Double?
    /// How far the smoothing has progressed. Settling can move this past the last frame.
    private var smoothedTo = 0.0

    init(adjustments: ColourAdjustments) {
        self.adjustments = adjustments
    }

    /// False while smoothing still has to catch up with the last frame.
    var isSettled: Bool { current == targets }

    mutating func reset() {
        lastFrame = nil
        current.removeAll(keepingCapacity: true)
        targets.removeAll(keepingCapacity: true)
    }

    mutating func process(_ linear: UnsafeBufferPointer<SIMD4<Float>>, timestamp: Double) -> [SampledRGB] {
        targets = linear.map(adjust)
        // Use presentation time so the decay stays consistent when frames are dropped.
        if adjustments.smoothingSeconds > 0, current.count == targets.count, timestamp.isFinite,
           let lastFrame, timestamp >= lastFrame {
            blend(elapsed: max(0, timestamp - smoothedTo))
            smoothedTo = max(smoothedTo, timestamp)
        } else {
            current = targets
            smoothedTo = timestamp
        }
        lastFrame = timestamp.isFinite ? timestamp : nil
        return output()
    }

    /// Continues smoothing towards the last frame. A static screen sends no new frames,
    /// so without this the lights would stop part of the way to the final colour.
    /// Returns nil once there is nothing left to do.
    mutating func settle(elapsed: Double) -> [SampledRGB]? {
        guard !isSettled, elapsed > 0 else { return nil }
        blend(elapsed: elapsed)
        smoothedTo += elapsed
        if zip(current, targets).allSatisfy({ abs($0 - $1).max() < Self.settledDistance }) { current = targets }
        return output()
    }

    private mutating func blend(elapsed: Double) {
        let alpha = Float(-expm1(-elapsed / adjustments.smoothingSeconds))
        for index in current.indices {
            current[index] += (targets[index] - current[index]) * alpha
        }
    }

    private func adjust(_ value: SIMD4<Float>) -> SIMD3<Float> {
        let colour = SIMD3(value.x, value.y, value.z)
        let luminance = 0.2126 * colour.x + 0.7152 * colour.y + 0.0722 * colour.z
        let grey = SIMD3(repeating: luminance)
        let adjusted = (grey + (colour - grey) * adjustments.saturation) * adjustments.brightness
        return SIMD3(clamp(adjusted.x), clamp(adjusted.y), clamp(adjusted.z))
    }

    private func output() -> [SampledRGB] {
        current.map { colour in
            let r = encode(colour.x)
            let g = encode(colour.y)
            let b = encode(colour.z)
            if max(r, g, b) <= adjustments.blackLevel { return SampledRGB(r: 0, g: 0, b: 0) }
            return SampledRGB(r: byte(r), g: byte(g), b: byte(b))
        }
    }

    private func encode(_ value: Float) -> Float {
        let linear = clamp(value)
        let srgb = linear <= 0.0031308 ? 12.92 * linear : 1.055 * pow(linear, 1 / 2.4) - 0.055
        return clamp(pow(srgb, adjustments.gamma))
    }

    private func clamp(_ value: Float) -> Float { min(1, max(0, value)) }

    private func byte(_ value: Float) -> UInt8 { UInt8((value * 255).rounded()) }
}
