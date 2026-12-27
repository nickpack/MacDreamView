import Foundation

public enum ColourEngineError: LocalizedError, Sendable {
    case invalidRegion
    case invalidRegionCount
    case invalidEdgeDepth
    case invalidAdjustment(String)
    case metalUnavailable
    case setup(String)
    case invalidSurface
    case busy
    case processing(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRegion: "A sampling region needs increasing, finite coordinates between 0 and 1."
        case .invalidRegionCount: "A sampling layout needs 1–255 regions."
        case .invalidEdgeDepth: "Edge depth must be greater than zero and at most 0.5."
        case .invalidAdjustment(let message): message
        case .metalUnavailable: "No Metal device is available."
        case .setup(let message): "Metal sampler setup failed: \(message)"
        case .invalidSurface: "Expected a nonempty BGRA8 capture surface usable as a Metal texture."
        case .busy: "The sampler already has a frame in flight."
        case .processing(let message): "Metal sampling failed: \(message)"
        }
    }
}

/// A rectangle in normalized screen coordinates, with the origin at the top left.
public struct SamplingRegion: Hashable, Sendable {
    public let name: String
    public let left: Double
    public let top: Double
    public let right: Double
    public let bottom: Double

    /// Creates a region with edges between zero and one and a positive width and height.
    public init(name: String, left: Double, top: Double, right: Double, bottom: Double) throws {
        guard (0...1).contains(left), (0...1).contains(right), (0...1).contains(top), (0...1).contains(bottom),
              left < right, top < bottom else { throw ColourEngineError.invalidRegion }
        self.name = name
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    /// Places the region inside the picture, leaving out any black bars around it.
    func pixelBounds(width: Int, height: Int, insets: ContentInsets = .none) -> SIMD4<UInt32> {
        func horizontal(_ position: Double) -> Int {
            Int((insets.left + position * (1 - insets.left - insets.right)) * Double(width))
        }
        func vertical(_ position: Double) -> Int {
            Int((insets.top + position * (1 - insets.top - insets.bottom)) * Double(height))
        }
        // Rounding can collapse a narrow region on a small capture. Keep at least one pixel.
        let x = min(width - 1, horizontal(left))
        let y = min(height - 1, vertical(top))
        let endX = max(x + 1, horizontal(right))
        let endY = max(y + 1, vertical(bottom))
        return SIMD4(UInt32(x), UInt32(y), UInt32(endX), UInt32(endY))
    }
}

/// The ordered regions a sampler reads. This order describes the screen geometry.
public struct SamplingLayout: Hashable, Sendable {
    public let regions: [SamplingRegion]

    public init(regions: [SamplingRegion]) throws {
        guard (1...255).contains(regions.count) else { throw ColourEngineError.invalidRegionCount }
        self.regions = regions
    }

    /// The H6056's original layout, with three zones per bar by default.
    public static func h6056(depth: Double = 0.12, zonesPerBar: Int = 3) throws -> Self {
        try pairedBars(depth: depth, zonesPerBar: zonesPerBar)
    }

    /// Logical screen zones in top-to-bottom order on the left, then on the right.
    /// Depth is the fraction of screen width covered from each edge.
    public static func pairedBars(depth: Double, zonesPerBar: Int) throws -> Self {
        guard depth > 0, depth <= 0.5 else { throw ColourEngineError.invalidEdgeDepth }
        guard (1...127).contains(zonesPerBar) else { throw ColourEngineError.invalidRegionCount }
        let rows = zonesPerBar == 3 ? ["top", "middle", "bottom"] : (1...zonesPerBar).map(String.init)
        var regions: [SamplingRegion] = []
        for (side, left, right) in [("left", 0.0, depth), ("right", 1 - depth, 1.0)] {
            for (index, row) in rows.enumerated() {
                try regions.append(SamplingRegion(name: "\(side)-\(row)", left: left,
                                                  top: Double(index) / Double(zonesPerBar), right: right,
                                                  bottom: Double(index + 1) / Double(zonesPerBar)))
            }
        }
        return try Self(regions: regions)
    }
}
