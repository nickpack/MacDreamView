import Foundation

/// Replies to a direct query. A device may report its identity, its current status, or both.
public struct GoveeDeviceInfo: Sendable {
    public let device: GoveeDevice?
    public let status: GoveeStatus?
}

/// Discovers and controls Govee devices over the local network using IPv4 UDP.
///
/// Discovery and status queries listen on the same fixed reply port, so run
/// them one at a time on a host. Control commands can run without that port.
public struct GoveeClient: Sendable {
    /// Receives packet traces on the calling task. Traces can include device addresses and IDs.
    public typealias Logger = @Sendable (String) -> Void

    private static let repeatInterval = Duration.milliseconds(300)

    private let log: Logger?
    private let makeSocket: @Sendable (UInt16?) throws -> any DatagramSocket

    public init(log: Logger? = nil) {
        self.init(log: log, makeSocket: { try UDPSocket(listeningOn: $0) })
    }

    init(log: Logger? = nil, makeSocket: @escaping @Sendable (UInt16?) throws -> any DatagramSocket) {
        self.log = log
        self.makeSocket = makeSocket
    }

    /// Scans the local network, or queries one address if you pass `ip`.
    ///
    /// A multicast scan collects replies until the timeout and returns one
    /// entry per device ID. A direct scan returns after the first valid reply
    /// from that address. No reply produces an empty array.
    ///
    /// The scan is repeated early in the timeout because UDP can lose packets.
    /// A multicast scan can also ask `knownAddresses` directly, which finds
    /// lights on networks that block multicast.
    public func discover(
        ip: String? = nil, knownAddresses: [String] = [], timeout: Duration = .seconds(2)
    ) async throws -> [GoveeDevice] {
        if let ip { try Self.validate(ip) }
        try knownAddresses.forEach(Self.validate)
        let socket = try makeSocket(GoveeLAN.replyPort)
        let target = IPv4Endpoint(ip: ip ?? GoveeLAN.multicastGroup, port: GoveeLAN.scanPort)
        var devices: [String: GoveeDevice] = [:]
        let direct = ip == nil ? knownAddresses.map { IPv4Endpoint(ip: $0, port: GoveeLAN.scanPort) } : []
        let requests = ([target] + direct).map { (GoveeLAN.scanRequest, $0) }
        try await collect(socket: socket, requests: requests, timeout: timeout) { data, sender in
            if let ip, sender.ip != ip { return false }
            if let device = try? GoveeLAN.parseDiscovery(data, senderIP: sender.ip) {
                devices[device.id] = device
                return ip != nil
            }
            return false
        }
        return devices.values.sorted { $0.id < $1.id }
    }

    /// Requests identity and status separately. Throws if neither reply arrives in time.
    public func info(ip: String, timeout: Duration = .seconds(2)) async throws -> GoveeDeviceInfo {
        try Self.validate(ip)
        let socket = try makeSocket(GoveeLAN.replyPort)
        var device: GoveeDevice?
        var status: GoveeStatus?
        let requests = [
            (GoveeLAN.scanRequest, IPv4Endpoint(ip: ip, port: GoveeLAN.scanPort)),
            (GoveeLAN.statusRequest, IPv4Endpoint(ip: ip, port: GoveeLAN.commandPort))
        ]
        try await collect(socket: socket, requests: requests, timeout: timeout) { data, sender in
            guard sender.ip == ip else { return false }
            if let reply = try? GoveeLAN.parseDiscovery(data, senderIP: sender.ip) { device = reply }
            if let reply = try? GoveeLAN.parseStatus(data) { status = reply }
            return device != nil && status != nil
        }
        guard device != nil || status != nil else { throw GoveeError.noReply(ip) }
        return GoveeDeviceInfo(device: device, status: status)
    }

    /// Reads the status of several devices at once. Devices that do not reply in time are left out.
    public func statuses(ips: [String], timeout: Duration = .milliseconds(900)) async throws -> [String: GoveeStatus] {
        guard !ips.isEmpty else { return [:] }
        try ips.forEach(Self.validate)
        let socket = try makeSocket(GoveeLAN.replyPort)
        let requests = ips.map { (GoveeLAN.statusRequest, IPv4Endpoint(ip: $0, port: GoveeLAN.commandPort)) }
        var statuses: [String: GoveeStatus] = [:]
        try await collect(socket: socket, requests: requests, timeout: timeout) { data, sender in
            if ips.contains(sender.ip), let status = try? GoveeLAN.parseStatus(data) { statuses[sender.ip] = status }
            return statuses.count == Set(ips).count
        }
        return statuses
    }

    /// Puts back the power state and whole-device colour from an earlier status reply.
    ///
    /// Call this after streaming has been released. Brightness is left alone because
    /// streaming does not change it. A LAN status cannot describe a scene. Those can
    /// report black, in which case the colour is left to the device.
    public func restore(ip: String, status: GoveeStatus) async throws {
        let message: Data
        if !status.isOn {
            message = GoveeLAN.power(false)
        } else if status.colourTemperatureKelvin > 0 {
            message = GoveeLAN.white(kelvin: status.colourTemperatureKelvin)
        } else if status.colour != .black {
            message = GoveeLAN.colour(status.colour)
        } else {
            return
        }
        try await sendAfterStream(message, ip: ip)
    }

    /// Turns a device off once it has had time to leave streaming mode.
    public func powerOffAfterStream(ip: String) async throws {
        try await sendAfterStream(GoveeLAN.power(false), ip: ip)
    }

    /// Finishes even in a cancelled task, since this is part of cleaning up.
    private func sendAfterStream(_ message: Data, ip: String) async throws {
        let send = try commandSender(ip: ip)
        // Some devices ignore commands for a moment after streaming is released.
        await pauseIgnoringCancellation(for: .milliseconds(200))
        try send(message)
        await pauseIgnoringCancellation(for: .milliseconds(50))
        try send(message)
    }

    /// Sends a power command. A successful send confirms local UDP submission.
    public func power(ip: String, on: Bool) throws {
        try commandSender(ip: ip)(GoveeLAN.power(on))
    }

    /// Sends a single RGB colour for the whole device.
    public func colour(ip: String, colour: RGB) throws {
        try commandSender(ip: ip)(GoveeLAN.colour(colour))
    }

    /// Sends a stream-disable packet directly, for example after a previous sender was interrupted.
    public func stop(ip: String) throws {
        try commandSender(ip: ip)(GoveeLAN.razer(RazerPacket.streaming(false).encode()))
    }

    /// Prepares a session for one IP address. The session powers on the device when run.
    ///
    /// The keepalive can refresh streaming mode when another frame is sent.
    /// Pass `nil` if the caller schedules refreshes, including while the screen is static.
    public func streamingSession(
        ip: String,
        profile: GoveeCapabilityProfile,
        keepalive: Duration? = .seconds(30)
    ) throws -> GoveeStreamingSession {
        if let keepalive, keepalive <= .zero { throw GoveeError.invalidTimeout }
        return try GoveeStreamingSession(profile: profile, keepalive: keepalive, releaseAttempts: 3,
                                         send: commandSender(ip: ip))
    }

    private static func validate(_ ip: String) throws {
        guard GoveeLAN.isUnicastIPv4(ip) else { throw GoveeError.invalidAddress(ip) }
    }

    private func commandSender(ip: String) throws -> @Sendable (Data) throws -> Void {
        try Self.validate(ip)
        let socket = try makeSocket(nil)
        let target = IPv4Endpoint(ip: ip, port: GoveeLAN.commandPort)
        return { data in
            try socket.send(data, to: target)
            trace("TX", endpoint: target, data: data)
        }
    }

    private func collect(
        socket: any DatagramSocket,
        requests: [(Data, IPv4Endpoint)],
        timeout: Duration,
        consume: (Data, IPv4Endpoint) -> Bool
    ) async throws {
        guard timeout > .zero else { throw GoveeError.invalidTimeout }
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        var buffer = [UInt8](repeating: 0, count: 65_507)
        var repeats = 2
        var repeatAt = clock.now + Self.repeatInterval

        func sendRequests() throws {
            // One unreachable address should not hide replies from the others.
            var failure: (any Error)?
            var submitted = false
            for (data, target) in requests {
                try Task.checkCancellation()
                do {
                    try socket.send(data, to: target)
                    submitted = true
                    trace("TX", endpoint: target, data: data)
                } catch {
                    failure = failure ?? error
                }
            }
            if !submitted, let failure { throw failure }
        }

        try sendRequests()
        while clock.now < deadline {
            try Task.checkCancellation()
            if repeats > 0, clock.now >= repeatAt {
                repeats -= 1
                repeatAt = clock.now + Self.repeatInterval
                try sendRequests()
            }
            if let packet = try socket.receive(into: &buffer) {
                trace("RX", endpoint: packet.sender, data: packet.data)
                if consume(packet.data, packet.sender) { return }
            } else {
                try await clock.sleep(until: min(deadline, clock.now + .milliseconds(20)))
            }
        }
    }

    private func trace(_ direction: String, endpoint: IPv4Endpoint, data: Data) {
        guard let log else { return }
        log("\(direction) \(endpoint.ip):\(endpoint.port) \(String(decoding: data, as: UTF8.self))")
        if let binary = try? GoveeLAN.razerPayload(from: data) {
            let hex = binary.map { String(format: "%02X", $0) }.joined(separator: " ")
            let valid = RazerPacket.checksum(binary) == 0 && !binary.isEmpty
            let formats = RazerFrameFormat.allCases.lazy.compactMap { try? RazerPacket.decode(binary, format: $0) }
            let summary: String
            switch formats.first {
            case .streaming(let enabled):
                summary = enabled ? "B1 enable" : "B1 disable"
            case .colours(let colours, let mode):
                let values = colours.map { String(format: "%02X%02X%02X", $0.r, $0.g, $0.b) }
                summary = "B0 \(mode), \(colours.count) segments [\(values.joined(separator: ", "))]"
            case nil:
                summary = "unrecognised packet"
            }
            log("  \(hex) | XOR \(valid ? "valid" : "invalid") | \(summary)")
        }
    }
}
