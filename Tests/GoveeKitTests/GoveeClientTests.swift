import Darwin
import Foundation
import os
import Testing
@testable import GoveeKit

struct GoveeClientTests {
    private let ip = "192.0.2.8"
    private let otherIP = "192.0.2.9"

    @Test func discoversByMulticastAndDeduplicatesByDeviceID() async throws {
        let replies = [scan("b", from: otherIP), scan("a", from: ip), scan("b", from: ip),
                       (Data([0xFF]), IPv4Endpoint(ip: ip, port: 4001))]
        let socket = ReplySocket(replies)
        let client = GoveeClient(makeSocket: { port in
            #expect(port == 4002)
            return socket
        })
        let devices = try await client.discover(timeout: .milliseconds(150))
        #expect(devices.map(\.id) == ["a", "b"])
        #expect(devices.map(\.ip) == [ip, ip])
        let sent = socket.sent.withLock { $0 }
        #expect(sent.count == 1)
        #expect(sent.first?.0 == GoveeLAN.scanRequest)
        #expect(sent.first?.1 == IPv4Endpoint(ip: "239.255.255.250", port: 4001))
    }

    @Test func directDiscoveryFiltersOtherSendersAndReturnsFirstMatchingReply() async throws {
        let replies = [scan("wrong", from: otherIP), scan("right", from: ip), scan("late", from: ip)]
        let socket = ReplySocket(replies)
        let client = GoveeClient(makeSocket: { _ in socket })
        let devices = try await client.discover(ip: ip)
        #expect(devices.map(\.id) == ["right"])
        #expect(socket.remaining == 1)
        #expect(socket.sent.withLock { $0.first?.1 } == IPv4Endpoint(ip: ip, port: 4001))
    }

    @Test func infoCombinesRepliesAndTracesUnexpectedBinary() async throws {
        let status = Data(#"{"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":60,"color":{"r":241,"g":2,"b":7},"colorTemInKelvin":3000}}}"#.utf8)
        let replies = [(status, IPv4Endpoint(ip: otherIP, port: 4003)),
                       (GoveeLAN.razer(Data([0xFF])), IPv4Endpoint(ip: ip, port: 4003)),
                       (status, IPv4Endpoint(ip: ip, port: 4003)), scan("right", from: ip), scan("late", from: ip)]
        let socket = ReplySocket(replies)
        let trace = OSAllocatedUnfairLock(initialState: [String]())
        let client = GoveeClient(log: { line in trace.withLock { $0.append(line) } }, makeSocket: { port in
            #expect(port == 4002)
            return socket
        })
        let info = try await client.info(ip: ip)
        #expect(info.device?.id == "right")
        #expect(info.status?.isOn == true)
        #expect(info.status?.colour == RGB(241, 2, 7))
        #expect(socket.remaining == 1)
        #expect(socket.sent.withLock { $0.map(\.0) } == [GoveeLAN.scanRequest, GoveeLAN.statusRequest])
        #expect(socket.sent.withLock { $0.map { $0.1.port } } == [4001, 4003])
        #expect(trace.withLock { $0.contains("  FF | XOR invalid | unrecognised packet") })
        #expect(trace.withLock { $0.contains { $0.hasPrefix("RX 192.0.2.9:4003") } })
    }

    @Test func repeatsTheScanAndAsksKnownAddressesDirectly() async throws {
        let socket = ReplySocket([], unreachableIP: ip)
        let client = GoveeClient(makeSocket: { _ in socket })
        let devices = try await client.discover(knownAddresses: [ip, otherIP], timeout: .milliseconds(800))
        #expect(devices.isEmpty)
        let addresses = socket.sent.withLock { $0.map(\.1.ip) }
        #expect(addresses == Array(repeating: ["239.255.255.250", otherIP], count: 3).flatMap { $0 })
    }

    @Test func readsSeveralStatusesAndRestoresThem() async throws {
        func reply(_ on: Int, _ red: Int, _ kelvin: Int, from ip: String) -> (Data, IPv4Endpoint) {
            (Data("""
                {"msg":{"cmd":"devStatus","data":{"onOff":\(on),"brightness":60,"color":{"r":\(red),"g":0,"b":0},"colorTemInKelvin":\(kelvin)}}}
                """.utf8), IPv4Endpoint(ip: ip, port: 4003))
        }
        let socket = ReplySocket([reply(1, 9, 0, from: ip), reply(0, 9, 0, from: otherIP)])
        let client = GoveeClient(makeSocket: { _ in socket })
        let statuses = try await client.statuses(ips: [ip, otherIP])
        #expect(statuses[ip]?.isOn == true)
        #expect(statuses[otherIP]?.isOn == false)

        func restored(_ status: GoveeStatus) async throws -> Data? {
            let socket = ReplySocket([])
            try await GoveeClient(makeSocket: { _ in socket }).restore(ip: ip, status: status)
            return socket.sent.withLock { $0.last?.0 }
        }
        #expect(try await restored(#require(statuses[ip])) == GoveeLAN.colour(RGB(9, 0, 0)))
        #expect(try await restored(#require(statuses[otherIP])) == GoveeLAN.power(false))
        #expect(try await restored(GoveeLAN.parseStatus(reply(1, 0, 3000, from: ip).0)) == GoveeLAN.white(kelvin: 3000))
        #expect(try await restored(GoveeLAN.parseStatus(reply(1, 0, 0, from: ip).0)) == nil)
    }

    @Test func reportsInvalidInputAndMissingReplies() async throws {
        let socket = ReplySocket([])
        let client = GoveeClient(makeSocket: { _ in socket })
        await #expect(throws: GoveeError.self) { try await client.discover(ip: "invalid") }
        await #expect(throws: GoveeError.self) { try await client.discover(timeout: .zero) }
        #expect(throws: GoveeError.self) { try client.streamingSession(ip: ip, profile: .h6056, keepalive: .zero) }
        #expect(socket.sent.withLock { $0.isEmpty })
        let error = await #expect(throws: GoveeError.self) { try await client.info(ip: ip, timeout: .milliseconds(10)) }
        #expect(error?.localizedDescription.contains("UDP port 4002") == true)
    }

    @Test func validatesIPv4AndEncodesSocketAddress() throws {
        #expect(GoveeLAN.isUnicastIPv4(ip))
        for invalid in ["0.1.2.3", "224.0.0.1", "255.255.255.255", "::1", "10.0.0.1\0ignored"] {
            #expect(!GoveeLAN.isUnicastIPv4(invalid))
        }
        let address = try IPv4Endpoint(ip: ip, port: 4003).address()
        #expect(address.sin_family == sa_family_t(AF_INET))
        #expect(UInt16(bigEndian: address.sin_port) == 4003)
        #expect(UInt32(bigEndian: address.sin_addr.s_addr) == 0xC0000208)
        #expect(throws: GoveeError.self) { try IPv4Endpoint(ip: "invalid", port: 4003).address() }
    }

    private func scan(_ id: String, from ip: String) -> (Data, IPv4Endpoint) {
        let packet = Data("""
            {"msg":{"cmd":"scan","data":{"device":"\(id)","sku":"H6056"}}}
            """.utf8)
        return (packet, IPv4Endpoint(ip: ip, port: 4001))
    }
}

private final class ReplySocket: DatagramSocket {
    let sent = OSAllocatedUnfairLock(initialState: [(Data, IPv4Endpoint)]())
    private let replies: OSAllocatedUnfairLock<[(Data, IPv4Endpoint)]>
    var remaining: Int { replies.withLock { $0.count } }

    private let unreachableIP: String?

    init(_ replies: [(Data, IPv4Endpoint)], unreachableIP: String? = nil) {
        self.unreachableIP = unreachableIP
        self.replies = OSAllocatedUnfairLock(initialState: replies)
    }

    func send(_ data: Data, to endpoint: IPv4Endpoint) throws {
        if endpoint.ip == unreachableIP { throw GoveeError.socket(operation: "Send", code: EHOSTUNREACH) }
        sent.withLock { $0.append((data, endpoint)) }
    }

    func receive(into buffer: inout [UInt8]) throws -> (data: Data, sender: IPv4Endpoint)? {
        replies.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    }
}
