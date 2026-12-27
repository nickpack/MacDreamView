import ColourEngine
import GoveeKit

extension DreamViewModel {
    public var isStrip: Bool {
        if case .perimeter = primaryVariant.topology { return true }
        return false
    }

    /// Builds the logical screen regions for the model's selected variant.
    public func samplingLayout(depth: Double = 0.12, legacyH6056: Bool = false) throws -> SamplingLayout {
        try (legacyH6056 ? diagnosticVariant : primaryVariant).samplingLayout(depth: depth)
    }

    /// Maps logical regions to packet positions based on how the lights are mounted.
    public func mapping(
        orientation: DreamViewOrientation = .init(), legacyH6056: Bool = false
    ) throws -> SegmentMapping {
        try (legacyH6056 ? diagnosticVariant : primaryVariant).mapping(orientation: orientation)
    }
}

extension DreamViewVariant {
    /// Builds the screen regions in logical order, before applying the device's orientation.
    public func samplingLayout(depth: Double = 0.12) throws -> SamplingLayout {
        guard depth > 0, depth <= 0.5 else { throw ColourEngineError.invalidEdgeDepth }
        let half = try halfSegmentCount()
        switch topology {
        case .bars:
            return try .pairedBars(depth: depth, zonesPerBar: half)
        case .perimeter(let horizontalZones):
            return try perimeterLayout(depth: depth, horizontalZones: horizontalZones,
                                       verticalZones: half - horizontalZones)
        }
    }

    /// Converts logical screen order to packet order for the chosen mounting.
    public func mapping(orientation: DreamViewOrientation = .init()) throws -> SegmentMapping {
        let half = try halfSegmentCount()
        switch topology {
        case .bars:
            var left = Array((1...half).reversed())
            var right = Array(((half + 1)...segmentCount).reversed())
            if orientation.flipLeft { left.reverse() }
            if orientation.flipRight { right.reverse() }
            return try SegmentMapping(packetOrder: orientation.swapBars ? right + left : left + right)
        case .perimeter:
            let start = (1...segmentCount).contains(orientation.stripStart) ? orientation.stripStart - 1 : 0
            let order = (0..<segmentCount).map { offset in
                let index = orientation.reverseStrip ? start - offset : start + offset
                return (index + segmentCount) % segmentCount + 1
            }
            return try SegmentMapping(packetOrder: order)
        }
    }

    private func halfSegmentCount() throws -> Int {
        guard RazerPacket.segmentCounts.contains(segmentCount), segmentCount.isMultiple(of: 2) else {
            throw SyncError.zoneCountMismatch
        }
        let half = segmentCount / 2
        if case .perimeter(let horizontalZones) = topology, horizontalZones < 1 || horizontalZones >= half {
            throw SyncError.zoneCountMismatch
        }
        return half
    }

    private func perimeterLayout(
        depth: Double, horizontalZones: Int, verticalZones: Int
    ) throws -> SamplingLayout {
        // Walk clockwise from the top left. The horizontal rows own the corners.
        var regions: [SamplingRegion] = []
        let sideInset = min(depth, 1.0 / 3)
        let zoneHeight = (1 - 2 * sideInset) / Double(verticalZones)
        for (edge, rowTop, rowBottom, reversed) in [("top", 0.0, depth, false), ("bottom", 1 - depth, 1.0, true)] {
            for offset in 0..<horizontalZones {
                let index = reversed ? horizontalZones - 1 - offset : offset
                regions.append(try SamplingRegion(name: "\(edge)-\(index + 1)", left: Double(index) / Double(horizontalZones),
                                                  top: rowTop, right: Double(index + 1) / Double(horizontalZones), bottom: rowBottom))
            }
            let side = reversed ? "left" : "right"
            for offset in 0..<verticalZones {
                let index = reversed ? verticalZones - 1 - offset : offset
                let name = verticalZones == 1 ? side : "\(side)-\(index + 1)"
                let top = sideInset + zoneHeight * Double(index)
                let bottom = index + 1 == verticalZones ? 1 - sideInset : sideInset + zoneHeight * Double(index + 1)
                regions.append(try SamplingRegion(name: name, left: reversed ? 0 : 1 - depth, top: top,
                                                  right: reversed ? depth : 1, bottom: bottom))
            }
        }
        return try SamplingLayout(regions: regions)
    }
}

/// Mounting adjustments saved for one device.
/// Bar flips apply to the corresponding screen edge before the bars are swapped.
public struct DreamViewOrientation: Codable, Equatable, Sendable {
    public var swapBars = false
    public var flipLeft = false
    public var flipRight = false
    /// The one-based screen zone to send to the first strip position.
    public var stripStart = 1
    public var reverseStrip = false

    public init() {}
}
