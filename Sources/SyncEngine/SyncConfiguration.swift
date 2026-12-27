import CaptureKit
import ColourEngine
import CoreGraphics
import Foundation
import GoveeKit

public enum SyncError: LocalizedError, Sendable {
    case invalidMapping
    case zoneCountMismatch
    case invalidFrameRate
    case invalidDuration
    case invalidDisplay
    case invalidAddress
    case noDevices
    case duplicateDeviceAddress(String)
    case captureConfigurationMismatch

    public var errorDescription: String? {
        switch self {
        case .invalidMapping: "The packet mapping must list each logical zone exactly once, using one-based indices."
        case .zoneCountMismatch: "The sampling layout, mapping, and device profile must have the same zone count."
        case .invalidFrameRate: "Send FPS must be between 1 and 60."
        case .invalidDuration: "Sync duration must be positive."
        case .invalidDisplay: "Select an explicit display ID from 'capture list'."
        case .invalidAddress: "Select a device by its unicast IPv4 address."
        case .noDevices: "Select at least one device."
        case .duplicateDeviceAddress(let ip): "Device \(ip) is selected more than once."
        case .captureConfigurationMismatch: "Devices in a sync group must share the display, capture settings, and run duration."
        }
    }
}

/// Reorders a sampled frame to match the positions expected by a light.
public struct SegmentMapping: Sendable {
    /// The one-based logical zone for each packet position, in packet order.
    public let packetOrder: [Int]

    public init(packetOrder: [Int]) throws {
        guard RazerPacket.segmentCounts.contains(packetOrder.count),
              packetOrder.sorted().elementsEqual(1...packetOrder.count) else {
            throw SyncError.invalidMapping
        }
        self.packetOrder = packetOrder
    }

    /// The six-zone H6056 order, starting at the bottom of the left bar.
    public static let h6056Reference = Self(verifiedOrder: [3, 2, 1, 6, 5, 4])
    /// The same physical order with six zones per bar.
    public static let h6056Native = Self(verifiedOrder: [6, 5, 4, 3, 2, 1, 12, 11, 10, 9, 8, 7])

    private init(verifiedOrder: [Int]) {
        packetOrder = verifiedOrder
    }

    func packetColours(_ colours: [SampledRGB]) throws -> [RGB] {
        guard colours.count == packetOrder.count else { throw SyncError.zoneCountMismatch }
        return packetOrder.map { index in
            let colour = colours[index - 1]
            return RGB(colour.r, colour.g, colour.b)
        }
    }
}

/// Connects a display and its sampling layout to one device's streaming profile.
public struct SyncConfiguration: Sendable {
    public let displayID: CGDirectDisplayID
    public let deviceIP: String
    public var segmentCount: Int { profile.segmentCount }
    let capture: DisplayCaptureConfiguration
    let layout: SamplingLayout
    let adjustments: ColourAdjustments
    let ignoresBlackBars: Bool
    let profile: GoveeCapabilityProfile
    let mapping: SegmentMapping
    let sendInterval: Duration
    let duration: Duration?

    public static let supportedSendFPS = 1...60

    /// The layout, mapping, and profile must describe the same number of zones.
    /// Pass `nil` for duration to run until cancelled or capture ends.
    public init(
        displayID: CGDirectDisplayID,
        deviceIP: String,
        capture: DisplayCaptureConfiguration,
        layout: SamplingLayout,
        adjustments: ColourAdjustments,
        ignoresBlackBars: Bool = false,
        profile: GoveeCapabilityProfile,
        mapping: SegmentMapping,
        sendFPS: Int = 30,
        duration: Duration? = nil
    ) throws {
        guard displayID != 0 else { throw SyncError.invalidDisplay }
        guard GoveeLAN.isUnicastIPv4(deviceIP) else { throw SyncError.invalidAddress }
        guard Self.supportedSendFPS.contains(sendFPS) else { throw SyncError.invalidFrameRate }
        if let duration, duration <= .zero { throw SyncError.invalidDuration }
        guard profile.segmentCount == layout.regions.count, profile.segmentCount == mapping.packetOrder.count else {
            throw SyncError.zoneCountMismatch
        }

        self.displayID = displayID
        self.deviceIP = deviceIP
        self.capture = capture
        self.layout = layout
        self.adjustments = adjustments
        self.ignoresBlackBars = ignoresBlackBars
        self.profile = profile
        self.mapping = mapping
        sendInterval = .seconds(1.0 / Double(sendFPS))
        self.duration = duration
    }
}
