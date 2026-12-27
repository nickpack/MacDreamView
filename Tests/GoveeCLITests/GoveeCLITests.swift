import Darwin
import Foundation
import os
import Testing
@testable import GoveeCLI
@testable import GoveeKit

struct GoveeCLITests {
    private let ip = "192.0.2.44"

    @Test func entryPointReportsHelpUsageAndTransportFailures() async {
        let output = Lines()
        let errors = Lines()
        let help = await GoveeCLI.run(arguments: ["--help"], makeClient: { _ in
            Issue.record("Help attempted to create a client")
            return GoveeClient()
        }, output: output.append, errorOutput: errors.append)
        #expect(help == 0)
        #expect(output.values.first?.contains("Usage: govee") == true)
        let missingIP = await GoveeCLI.run(arguments: ["stop"], makeClient: { _ in
            Issue.record("Invalid arguments attempted to create a client")
            return GoveeClient()
        }, output: output.append, errorOutput: errors.append)
        #expect(missingIP == 2)
        #expect(errors.values.last == "govee: --ip is required.")
        let socket = RecordedSocket()
        let stopped = await GoveeCLI.run(arguments: ["-v", "stop", "--ip", ip], makeClient: { verbose in
            #expect(verbose)
            return GoveeClient(makeSocket: { _ in socket })
        }, output: output.append, errorOutput: errors.append)
        #expect(stopped == 0)
        #expect(output.values.last == "Sent stream disable to \(ip).")
        let failed = await GoveeCLI.run(arguments: ["stop", "--ip", ip], makeClient: { _ in
            GoveeClient(makeSocket: { _ in throw GoveeError.socket(operation: "Create UDP socket", code: 13) })
        }, output: output.append, errorOutput: errors.append)
        #expect(failed == 1)
        #expect(errors.values.last?.contains("Create UDP socket failed") == true)

        let signalled = OSAllocatedUnfairLock(initialState: false)
        let streamingSocket = RecordedSocket(onSend: { packet in
            guard let binary = try? GoveeLAN.razerPayload(from: packet),
                  case .colours = try? RazerPacket.decode(binary, format: .dreamview) else { return }
            let first = signalled.withLock { sent in
                guard !sent else { return false }
                sent = true
                return true
            }
            if first { #expect(kill(getpid(), SIGINT) == 0) }
        })
        let interrupted = await GoveeCLI.run(
            arguments: ["rainbow", "--ip", ip, "--count", "2", "--seconds", "2"],
            makeClient: { _ in GoveeClient(makeSocket: { _ in streamingSocket }) },
            output: output.append, errorOutput: errors.append
        )
        #expect(interrupted == 128 + SIGINT)
        #expect(errors.values.last == "Interrupted. Stream cleanup finished.")
        let release = try? GoveeLAN.razer(RazerPacket.streaming(false).encode())
        #expect(streamingSocket.sent.withLock { $0.last?.0 } == release)
    }

    @Test(arguments: [
        [], ["bad"], ["-v"], ["info"], ["info", "--ip", "invalid"],
        ["power", "--ip", "192.0.2.44"], ["discover", "on"],
        ["power", "--ip", "192.0.2.44", "on", "off"], ["stop", "--timeout", "1"],
        ["discover", "--ip", "--timeout", "1"], ["discover", "--timeout", "NaN"],
        ["discover", "--timeout", "0"], ["discover", "--timeout", "1", "--timeout", "2"],
        ["colour", "--ip", "192.0.2.44", "--rgb", "FF00"],
        ["colour", "--ip", "192.0.2.44", "--rgb", "00Q000"],
        ["rainbow", "--ip", "192.0.2.44", "--format", "bad"],
        ["rainbow", "--ip", "192.0.2.44", "--mode", "bad"],
        ["rainbow", "--ip", "192.0.2.44", "--fps", "61"],
        ["rainbow", "--ip", "192.0.2.44", "--count", "0"],
        ["rainbow", "--ip", "192.0.2.44", "--seconds", "inf"]
    ])
    func rejectsInvalidArguments(_ arguments: [String]) {
        #expect(throws: (any Error).self) { try Options(arguments: arguments) }
    }

    @Test func optionsSupportLegacyFormatsAndVerbose() throws {
        let legacy = try Options(arguments: ["-v", "segments", "--ip", ip, "--format", "legacy-0e"])
        #expect(legacy.verbose)
        #expect(legacy.profile?.mode == .stretch)
        #expect(legacy.fps == 30)
        #expect(legacy.seconds == nil)
        let discrete = try Options(arguments: ["segments", "--ip", ip, "--format", "legacy-fa", "--mode", "discrete", "--verbose"])
        #expect(discrete.profile?.format == .legacyFA)
        #expect(discrete.profile?.mode == .discrete)
        let stretch = try Options(arguments: ["segments", "--ip", ip, "--mode", "stretch"])
        #expect(stretch.profile?.mode == .stretch)
    }

    @Test func controlsSendToDeviceCommandPort() async throws {
        let socket = RecordedSocket()
        let output = Lines()
        let client = GoveeClient(makeSocket: { port in
            #expect(port == nil)
            return socket
        })
        for arguments in [["power", "--ip", ip, "on"], ["power", "--ip", ip, "off"],
                          ["colour", "--ip", ip, "--rgb", "aBc123"], ["stop", "--ip", ip]] {
            try await GoveeCLI.execute(Options(arguments: arguments), client: client, output: output.append)
        }
        let packets = socket.sent.withLock { $0 }
        #expect(packets.map { $0.1 } == Array(repeating: IPv4Endpoint(ip: ip, port: 4003), count: 4))
        let disable = try GoveeLAN.razer(RazerPacket.streaming(false).encode())

        #expect(packets.map { $0.0 } == [
            GoveeLAN.power(true), GoveeLAN.power(false), GoveeLAN.colour(RGB(0xAB, 0xC1, 0x23)),
            disable
        ])
        #expect(output.values == ["Sent power on to \(ip).", "Sent power off to \(ip).",
                                  "Sent whole-device colour to \(ip).", "Sent stream disable to \(ip)."])
    }

    @Test(arguments: ["segments", "identify", "rainbow"])
    func streamingPatternsReleaseMode(_ command: String) async throws {
        let socket = RecordedSocket()
        let output = Lines()
        let trace = Lines()
        let client = GoveeClient(log: trace.append, makeSocket: { _ in socket })
        let count = command == "segments" ? 6 : 2
        let options = try Options(arguments: [command, "--ip", ip, "--count", String(count), "--seconds", "0.1", "--fps", "60"])
        try await GoveeCLI.execute(options, client: client, output: output.append)
        let packets = socket.sent.withLock { $0.map(\.0) }
        #expect(packets.first == GoveeLAN.power(true))
        let decoded = try packets.dropFirst().map {
            try RazerPacket.decode(GoveeLAN.razerPayload(from: $0), format: .dreamview)
        }
        #expect(decoded.first == .streaming(true))
        #expect(decoded.last == .streaming(false))
        let frames = decoded.compactMap { packet -> [RGB]? in
            if case .colours(let colours, _) = packet { return colours }
            return nil
        }
        let first = try #require(frames.first)
        #expect(output.values.last == "Sent stream disable to \(ip).")
        #expect(trace.values.contains { $0.contains("B1 enable") })
        #expect(trace.values.contains { $0.contains("B1 disable") })
        #expect(trace.values.contains { $0.contains("XOR valid | B0") })
        switch command {
        case "segments":
            #expect(first == [RGB(255, 0, 0), RGB(255, 255, 0), RGB(0, 255, 0), RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255)])
            #expect(frames.allSatisfy { $0 == first })
        case "identify":
            let white = RGB(255, 255, 255)
            #expect(first == [white, .black])
            #expect(frames.last == [.black, white])
            #expect(output.values.prefix(2) == ["Segment 1/2 is white.", "Segment 2/2 is white."])
        default:
            #expect(first.count == 2)
            #expect(output.values.contains { $0.hasPrefix("Sent ") && $0.contains("frames/s") })
        }
    }

    @Test(arguments: [true, false])
    func infoReportsBothKindsOfPartialReply(_ metadata: Bool) async throws {
        let output = Lines()
        let data = Data((metadata
                         ? #"{"msg":{"cmd":"scan","data":{"device":"test","sku":"H6056","wifiVersionHard":"1","wifiVersionSoft":"2","bleVersionHard":"3","bleVersionSoft":"4"}}}"#
                         : #"{"msg":{"cmd":"devStatus","data":{"onOff":0,"brightness":60,"color":{"r":255,"g":1,"b":2},"colorTemInKelvin":0}}}"#).utf8)
        let socket = RecordedSocket(replies: [(data, IPv4Endpoint(ip: ip, port: 4003))])
        let client = GoveeClient(makeSocket: { _ in socket })
        try await GoveeCLI.execute(Options(arguments: ["info", "--ip", ip, "--timeout", "0.1"]), client: client, output: output.append)
        if metadata {
            #expect(output.values == ["\(ip)  H6056  test", "  Wi-Fi hardware 1", "  Wi-Fi firmware 2",
                                      "  BLE hardware 3", "  BLE firmware 4", "No devStatus reply for \(ip)."])
        } else {
            #expect(output.values == ["No scan metadata for \(ip).", "Power off, brightness 60%, RGB FF0102, white 0 K"])
        }
    }

    @Test(arguments: [true, false])
    func discoveryReportsResultsOrEmptyResponse(_ hasReply: Bool) async throws {
        let output = Lines()
        let packet = Data(#"{"msg":{"cmd":"scan","data":{"device":"test","sku":"H6056"}}}"#.utf8)
        let replies = hasReply ? [(packet, IPv4Endpoint(ip: ip, port: 4001))] : []
        let socket = RecordedSocket(replies: replies)
        let client = GoveeClient(makeSocket: { _ in socket })
        try await GoveeCLI.execute(Options(arguments: ["discover", "--ip", ip, "--timeout", "0.1"]), client: client, output: output.append)
        #expect(output.values == (hasReply ? ["\(ip)  H6056  test"] : ["No Govee scan replies received."]))
    }
}

private final class RecordedSocket: DatagramSocket {
    let sent = OSAllocatedUnfairLock(initialState: [(Data, IPv4Endpoint)]())
    private let replies: OSAllocatedUnfairLock<[(Data, IPv4Endpoint)]>
    private let onSend: @Sendable (Data) -> Void

    init(replies: [(Data, IPv4Endpoint)] = [], onSend: @escaping @Sendable (Data) -> Void = { _ in }) {
        self.replies = OSAllocatedUnfairLock(initialState: replies)
        self.onSend = onSend
    }

    func send(_ data: Data, to endpoint: IPv4Endpoint) throws {
        sent.withLock { $0.append((data, endpoint)) }
        onSend(data)
    }

    func receive(into buffer: inout [UInt8]) throws -> (data: Data, sender: IPv4Endpoint)? {
        replies.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    }
}

private final class Lines: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [String]())
    var values: [String] { storage.withLock { $0 } }

    func append(_ line: String) { storage.withLock { $0.append(line) } }
}
