/// How a device's segments are arranged around the display.
public enum DreamViewTopology: Hashable, Sendable {
    /// Two bars with the same number of zones on the left and right edges.
    case bars
    /// A clockwise perimeter with the given count on each horizontal edge.
    /// The remaining zones are split evenly between the two vertical edges.
    case perimeter(horizontalZones: Int)
}

/// One supported configuration for a model, including its wire format and screen geometry.
public struct DreamViewVariant: Hashable, Sendable {
    public let segmentCount: Int
    public let topology: DreamViewTopology
    public let format: RazerFrameFormat
    public let mode: RazerColourMode

    public init(
        segmentCount: Int, topology: DreamViewTopology,
        format: RazerFrameFormat = .dreamview, mode: RazerColourMode = .discrete
    ) {
        self.segmentCount = segmentCount
        self.topology = topology
        self.format = format
        self.mode = mode
    }

    public func capability() throws -> GoveeCapabilityProfile {
        try GoveeCapabilityProfile(segmentCount: segmentCount, format: format, mode: mode)
    }
}

/// A catalog entry keyed by the SKU that LAN discovery reports.
public struct DreamViewModel: RawRepresentable, Codable, CaseIterable, Hashable, Sendable {
    public let rawValue: String
    public let name: String
    public let isPreview: Bool
    public let primaryVariant: DreamViewVariant
    public let compatibilityVariant: DreamViewVariant?

    public static let h6056 = Self(
        "H6056", name: "Flow Plus Light Bars", isPreview: false,
        primary: .init(segmentCount: 12, topology: .bars),
        compatibility: .init(segmentCount: 6, topology: .bars)
    )
    public static let h6046 = Self(
        "H6046", name: "RGBIC TV Light Bars",
        primary: .init(segmentCount: 20, topology: .bars)
    )
    public static let h6047 = Self(
        "H6047", name: "RGBIC Gaming Light Bars",
        primary: .init(segmentCount: 20, topology: .bars)
    )
    public static let h6609 = Self(
        "H6609", name: "Gaming Light Strip G1",
        primary: .init(segmentCount: 10, topology: .perimeter(horizontalZones: 4))
    )

    /// Register new entries here so discovery, the menu, and the sync CLI can find them.
    public static let allCases: [Self] = [.h6056, .h6046, .h6047, .h6609]

    public init?(rawValue: String) {
        guard let model = Self.allCases.first(where: { $0.rawValue == rawValue }) else { return nil }
        self = model
    }

    private init(
        _ sku: String, name: String, isPreview: Bool = true,
        primary: DreamViewVariant, compatibility: DreamViewVariant? = nil
    ) {
        rawValue = sku
        self.name = name
        self.isPreview = isPreview
        primaryVariant = primary
        compatibilityVariant = compatibility
    }

    /// The model's options in order of preference, with the app's default first.
    public var variants: [DreamViewVariant] {
        if let compatibilityVariant { return [primaryVariant, compatibilityVariant] }
        return [primaryVariant]
    }

    public var segmentCount: Int { primaryVariant.segmentCount }

    /// The variant used by the diagnostic CLI when no segment count is given.
    public var diagnosticVariant: DreamViewVariant { compatibilityVariant ?? primaryVariant }

    /// Uses the model's full segment count unless its compatibility variant is requested.
    public func capability(legacyH6056: Bool = false) throws -> GoveeCapabilityProfile {
        try (legacyH6056 ? diagnosticVariant : primaryVariant).capability()
    }

    /// Saves just the SKU so older app preferences and catalog updates can share the same format.
    public func encode(to encoder: any Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(rawValue)
    }

    public init(from decoder: any Decoder) throws {
        let value = try decoder.singleValueContainer()
        let sku = try value.decode(String.self)
        guard let model = Self(rawValue: sku) else {
            throw DecodingError.dataCorruptedError(in: value, debugDescription: "Unknown DreamView model \(sku).")
        }
        self = model
    }
}
