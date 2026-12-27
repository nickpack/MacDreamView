import Foundation

/// An 8-bit red, green, and blue triplet for Govee LAN commands.
public struct RGB: Codable, Equatable, Sendable {
    public let r: UInt8
    public let g: UInt8
    public let b: UInt8

    public init(_ r: UInt8, _ g: UInt8, _ b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    public static let black = RGB(0, 0, 0)
}

/// Length-field conventions found in Govee colour frames.
/// The legacy formats use fixed values even when the number of colours changes.
public enum RazerFrameFormat: String, CaseIterable, Sendable {
    case dreamview
    case legacyFA = "legacy-fa"
    case legacy0E = "legacy-0e"

    fileprivate func payloadLength(for count: Int) -> UInt16 {
        switch self {
        case .dreamview: UInt16(2 + 3 * count)
        case .legacyFA: 0xFA
        case .legacy0E: 0x0E
        }
    }

    fileprivate var requiredMode: RazerColourMode? {
        self == .legacy0E ? .stretch : nil
    }
}

/// How the receiving device applies the RGB triplets in a colour frame.
public enum RazerColourMode: UInt8, Sendable {
    /// Assigns each RGB triplet to a discrete zone.
    case discrete = 0
    /// Asks the device firmware to stretch the colours across its LEDs.
    case stretch = 1
}

/// The binary payload carried inside a Govee LAN `razer` message.
public enum RazerPacket: Equatable, Sendable {
    case streaming(Bool)
    case colours([RGB], mode: RazerColourMode)

    public static let segmentCounts = 1...255

    public enum PacketError: String, LocalizedError, Sendable {
        case segmentCount = "Expected 1–255 RGB triplets."
        case framing = "Invalid Razer header, opcode, length, or payload."
        case checksum = "Invalid Razer XOR checksum."
        case colourMode = "This frame format requires stretch mode."
        case envelope = "Expected a razer JSON message containing base64 data.pt."

        public var errorDescription: String? { rawValue }
    }

    /// XORs the bytes preceding the checksum. Including the checksum in the input gives zero.
    public static func checksum(_ bytes: some Sequence<UInt8>) -> UInt8 {
        bytes.reduce(0, ^)
    }

    /// Encodes a packet with its checksum. Colours must already be in device packet order.
    public func encode(format: RazerFrameFormat = .dreamview) throws -> Data {
        var bytes: [UInt8]
        switch self {
        case .streaming(let enabled):
            bytes = [0xBB, 0, 1, 0xB1, enabled ? 1 : 0]
        case .colours(let colours, let mode):
            guard Self.segmentCounts.contains(colours.count) else { throw PacketError.segmentCount }
            if let requiredMode = format.requiredMode, mode != requiredMode {
                throw PacketError.colourMode
            }
            let length = format.payloadLength(for: colours.count)
            bytes = [0xBB, UInt8(length >> 8), UInt8(truncatingIfNeeded: length),
                     0xB0, mode.rawValue, UInt8(colours.count)]
            bytes.reserveCapacity(7 + 3 * colours.count)
            for colour in colours {
                bytes.append(colour.r)
                bytes.append(colour.g)
                bytes.append(colour.b)
            }
        }
        bytes.append(Self.checksum(bytes))
        return Data(bytes)
    }

    /// Validates a packet using the expected device format and decodes its contents.
    public static func decode(_ data: Data, format: RazerFrameFormat = .dreamview) throws -> Self {
        let bytes = Array(data)
        guard bytes.count >= 6, bytes[0] == 0xBB else { throw PacketError.framing }
        guard checksum(bytes.dropLast()) == bytes.last else { throw PacketError.checksum }
        let length = (UInt16(bytes[1]) << 8) | UInt16(bytes[2])
        switch bytes[3] {
        case 0xB1:
            guard length == 1, bytes.count == 6, bytes[4] <= 1 else { throw PacketError.framing }
            return .streaming(bytes[4] == 1)
        case 0xB0:
            guard bytes.count >= 7, let mode = RazerColourMode(rawValue: bytes[4]) else {
                throw PacketError.framing
            }
            let count = Int(bytes[5])
            guard segmentCounts.contains(count), bytes.count == 7 + 3 * count,
                  length == format.payloadLength(for: count) else { throw PacketError.framing }
            if let requiredMode = format.requiredMode, mode != requiredMode {
                throw PacketError.colourMode
            }
            let colours = stride(from: 6, to: bytes.count - 1, by: 3).map { index in
                RGB(bytes[index], bytes[index + 1], bytes[index + 2])
            }
            return .colours(colours, mode: mode)
        default:
            throw PacketError.framing
        }
    }
}

/// The segment count and wire format needed to stream to a device.
/// Screen zones and physical LED order are handled separately by SyncEngine.
public struct GoveeCapabilityProfile: Equatable, Sendable {
    public let segmentCount: Int
    public let format: RazerFrameFormat
    public let mode: RazerColourMode

    public init(segmentCount: Int, format: RazerFrameFormat = .dreamview, mode: RazerColourMode = .discrete) throws {
        guard RazerPacket.segmentCounts.contains(segmentCount) else { throw RazerPacket.PacketError.segmentCount }
        if let requiredMode = format.requiredMode, mode != requiredMode {
            throw RazerPacket.PacketError.colourMode
        }
        self.init(knownCount: segmentCount, format: format, mode: mode)
    }

    /// The six-zone H6056 profile used by the original diagnostics.
    public static var h6056: Self {
        Self(knownVariant: DreamViewModel.h6056.diagnosticVariant)
    }

    /// The twelve-zone profile verified on the reference H6056 light bars.
    public static var h6056Native: Self {
        Self(knownVariant: DreamViewModel.h6056.primaryVariant)
    }

    private init(knownVariant variant: DreamViewVariant) {
        self.init(knownCount: variant.segmentCount, format: variant.format, mode: variant.mode)
    }

    private init(knownCount: Int, format: RazerFrameFormat, mode: RazerColourMode) {
        self.segmentCount = knownCount
        self.format = format
        self.mode = mode
    }

    /// Returns the profile suggested by a SKU, using six zones for the H6056 for compatibility.
    public static func candidate(forSKU sku: String) -> Self? {
        guard let model = DreamViewModel(rawValue: sku.uppercased()) else { return nil }
        return try? model.diagnosticVariant.capability()
    }
}
