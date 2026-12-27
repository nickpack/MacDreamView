import Darwin
import Foundation
import Testing
@testable import GoveeKit

struct UDPSocketIntegrationTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACDREAMVIEW_TEST_UDP"] == "1",
                   "Opt in where localhost UDP is available"))
    func sendsAndReceivesOnLoopback() async throws {
        let peer = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        try #require(peer >= 0)
        defer { close(peer) }

        var peerAddress = try IPv4Endpoint(ip: "127.0.0.1", port: 0).address()
        var addressSize = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &peerAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(peer, $0, addressSize) }
        }
        try #require(bound == 0)
        let named = withUnsafeMutablePointer(to: &peerAddress) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(peer, $0, &addressSize) }
        }
        try #require(named == 0)
        let endpoint = IPv4Endpoint(ip: "127.0.0.1", port: UInt16(bigEndian: peerAddress.sin_port))

        let client = try UDPSocket(listeningOn: 0)
        var reply = [UInt8](repeating: 0, count: 32)
        #expect(try client.receive(into: &reply) == nil)
        let request = Data("request".utf8)
        try client.send(request, to: endpoint)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(2)
        var buffer = [UInt8](repeating: 0, count: 32)
        var source = sockaddr_in()
        var received = -1
        while received < 0, clock.now < deadline {
            received = buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &source) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(peer, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &addressSize)
                    }
                }
            }
            if received < 0 { try await clock.sleep(for: .milliseconds(10)) }
        }
        try #require(received == request.count)
        #expect(Data(buffer.prefix(received)) == request)

        let response = Data("response".utf8)
        let submitted = response.withUnsafeBytes { bytes in
            withUnsafePointer(to: &source) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(peer, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, addressSize)
                }
            }
        }
        try #require(submitted == response.count)
        let replyDeadline = clock.now + .seconds(2)
        while clock.now < replyDeadline {
            if let result = try client.receive(into: &reply) {
                #expect(result.data == response)
                #expect(result.sender == endpoint)
                return
            }
            try await clock.sleep(for: .milliseconds(10))
        }
        Issue.record("Loopback reply did not arrive before the deadline")
    }
}
