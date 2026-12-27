import Darwin
import Foundation

/// Device metadata from a LAN scan reply. Some firmware omits version fields.
public struct GoveeDevice: Equatable, Sendable {
    public let ip: String
    public let id: String
    public let sku: String
    public let bleHardware: String?
    public let bleFirmware: String?
    public let wifiHardware: String?
    public let wifiFirmware: String?

    /// Looks up a suggested profile in the local SKU table.
    public var candidateProfile: GoveeCapabilityProfile? { .candidate(forSKU: sku) }
}

/// The state reported in a `devStatus` reply, with brightness as a percentage.
public struct GoveeStatus: Decodable, Equatable, Sendable {
    public let isOn: Bool
    public let brightness: Int
    public let colour: RGB
    public let colourTemperatureKelvin: Int

    private enum CodingKeys: String, CodingKey {
        case onOff, brightness, color, colorTemInKelvin
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        // Firmware has returned both booleans and integers for onOff.
        if let flag = try? fields.decode(Bool.self, forKey: .onOff) {
            isOn = flag
        } else if try fields.decodeNil(forKey: .onOff) {
            isOn = false
        } else {
            isOn = try fields.decode(Int.self, forKey: .onOff) != 0
        }
        brightness = try fields.decode(Int.self, forKey: .brightness)
        colour = try fields.decode(RGB.self, forKey: .color)
        colourTemperatureKelvin = try fields.decode(Int.self, forKey: .colorTemInKelvin)
    }
}

/// Wire addresses and JSON messages for the Govee LAN protocol.
public enum GoveeLAN {
    public static let multicastGroup = "239.255.255.250"
    public static let scanPort: UInt16 = 4001
    public static let replyPort: UInt16 = 4002
    public static let commandPort: UInt16 = 4003

    public static let scanRequest = Data(#"{"msg":{"cmd":"scan","data":{"account_topic":"reserve"}}}"#.utf8)
    public static let statusRequest = Data(#"{"msg":{"cmd":"devStatus","data":{}}}"#.utf8)

    public static func power(_ on: Bool) -> Data {
        Data("""
            {"msg":{"cmd":"turn","data":{"value":\(on ? 1 : 0)}}}
            """.utf8)
    }

    /// Encodes a whole-device RGB command with the white colour temperature cleared.
    public static func colour(_ colour: RGB) -> Data {
        Data("""
            {"msg":{"cmd":"colorwc","data":{"color":{"r":\(colour.r),"g":\(colour.g),"b":\(colour.b)},"colorTemInKelvin":0}}}
            """.utf8)
    }

    /// Encodes a whole-device white command at the given colour temperature.
    static func white(kelvin: Int) -> Data {
        Data("""
            {"msg":{"cmd":"colorwc","data":{"color":{"r":0,"g":0,"b":0},"colorTemInKelvin":\(kelvin)}}}
            """.utf8)
    }

    /// Wraps a binary streaming packet as Base64 in the LAN message.
    public static func razer(_ binary: Data) -> Data {
        Data("""
            {"msg":{"cmd":"razer","data":{"pt":"\(binary.base64EncodedString())"}}}
            """.utf8)
    }

    /// Unwraps the binary payload. Use `RazerPacket.decode` to validate the packet itself.
    public static func razerPayload(from data: Data) throws -> Data {
        let message = try JSONDecoder().decode(Envelope<Payload>.self, from: data).msg
        guard message.cmd == "razer", let encoded = message.data.pt,
              let bytes = Data(base64Encoded: encoded) else { throw RazerPacket.PacketError.envelope }
        return bytes
    }

    /// Reads scan metadata, falling back to the UDP sender when the advertised address is unusable.
    public static func parseDiscovery(_ data: Data, senderIP: String) throws -> GoveeDevice {
        let message = try JSONDecoder().decode(Envelope<ScanData>.self, from: data).msg
        let fields = message.data
        guard message.cmd == "scan", !fields.device.isEmpty, !fields.sku.isEmpty else {
            throw GoveeError.invalidReply("scan")
        }
        let ip = fields.ip.flatMap { isUnicastIPv4($0) ? $0 : nil } ?? senderIP
        guard isUnicastIPv4(ip) else { throw GoveeError.invalidReply("scan IPv4 address") }
        return GoveeDevice(ip: ip, id: fields.device, sku: fields.sku,
                           bleHardware: fields.bleVersionHard, bleFirmware: fields.bleVersionSoft,
                           wifiHardware: fields.wifiVersionHard, wifiFirmware: fields.wifiVersionSoft)
    }

    /// Reads a status reply and checks the command in its envelope.
    public static func parseStatus(_ data: Data) throws -> GoveeStatus {
        let message = try JSONDecoder().decode(Envelope<GoveeStatus>.self, from: data).msg
        guard message.cmd == "devStatus" else { throw GoveeError.invalidReply("devStatus") }
        return message.data
    }

    /// Checks whether the text is a numeric IPv4 address in the unicast range.
    public static func isUnicastIPv4(_ text: String) -> Bool {
        guard !text.utf8.contains(0) else { return false }
        var address = in_addr()
        guard inet_pton(AF_INET, text, &address) == 1 else { return false }
        let firstOctet = UInt32(bigEndian: address.s_addr) >> 24
        return (1..<224).contains(firstOctet)
    }

    private struct Envelope<Body: Decodable>: Decodable {
        struct Message: Decodable {
            let cmd: String
            let data: Body
        }
        let msg: Message
    }

    private struct ScanData: Decodable {
        let ip: String?
        let device: String
        let sku: String
        let bleVersionHard: String?
        let bleVersionSoft: String?
        let wifiVersionHard: String?
        let wifiVersionSoft: String?
    }

    private struct Payload: Decodable {
        let pt: String?
    }
}

public enum GoveeError: LocalizedError, Sendable {
    case invalidAddress(String)
    case invalidTimeout
    case invalidReply(String)
    case noReply(String)
    case socket(operation: String, code: Int32)
    case sessionBusy
    case sessionInactive
    case wrongSegmentCount(expected: Int, actual: Int)
    case cleanup(operation: String, release: String)

    public var errorDescription: String? {
        switch self {
        case .invalidAddress(let ip): "Expected a unicast IPv4 address, got '\(ip)'."
        case .invalidTimeout: "Timeouts and keepalive intervals must be positive."
        case .invalidReply(let command): "Invalid \(command) reply."
        case .noReply(let ip): "No scan or status reply from \(ip) on UDP port \(GoveeLAN.replyPort)."
        case .socket(let operation, let code): "\(operation) failed (errno \(code)): \(String(cString: strerror(code)))."
        case .sessionBusy: "This streaming session already has a caller."
        case .sessionInactive: "This streaming session is inactive."
        case .wrongSegmentCount(let expected, let actual): "Expected \(expected) segment colours, got \(actual)."
        case .cleanup(let operation, let release): "Streaming failed (\(operation)) and the release packet could not be sent (\(release))."
        }
    }
}
