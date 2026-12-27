import Darwin
import Foundation

struct IPv4Endpoint: Equatable, Sendable {
    let ip: String
    let port: UInt16

    func address() throws -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        guard inet_pton(AF_INET, ip, &address.sin_addr) == 1 else { throw GoveeError.invalidAddress(ip) }
        return address
    }
}

protocol DatagramSocket: Sendable {
    func send(_ data: Data, to endpoint: IPv4Endpoint) throws
    func receive(into buffer: inout [UInt8]) throws -> (data: Data, sender: IPv4Endpoint)?
}

/// Owns one nonblocking UDP socket. A listener binds to all local IPv4 interfaces
/// so replies can arrive on either Wi-Fi or Ethernet.
final class UDPSocket: DatagramSocket {
    private let descriptor: Int32

    init(listeningOn port: UInt16? = nil) throws {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { throw GoveeError.socket(operation: "Create UDP socket", code: errno) }
        do {
            if let port {
                var address = try IPv4Endpoint(ip: "0.0.0.0", port: port).address()
                let result = withUnsafePointer(to: &address) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                guard result == 0 else { throw GoveeError.socket(operation: "Bind UDP port \(port)", code: errno) }
            }
        } catch {
            Darwin.close(fd)
            throw error
        }
        descriptor = fd
    }

    deinit { Darwin.close(descriptor) }

    func send(_ data: Data, to endpoint: IPv4Endpoint) throws {
        var address = try endpoint.address()
        let count = data.withUnsafeBytes { buffer in
            withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(descriptor, buffer.baseAddress, buffer.count, MSG_DONTWAIT,
                           $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        if count < 0 {
            throw GoveeError.socket(operation: "Send UDP to \(endpoint.ip):\(endpoint.port)", code: errno)
        }
    }

    /// Reads into the caller's scratch buffer. The returned data owns its bytes
    /// so the next receive can reuse the buffer.
    func receive(into buffer: inout [UInt8]) throws -> (data: Data, sender: IPv4Endpoint)? {
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let count = buffer.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(descriptor, bytes.baseAddress, bytes.count, MSG_DONTWAIT, $0, &size)
                }
            }
        }
        if count < 0 {
            let code = errno
            if code == EAGAIN || code == EWOULDBLOCK || code == EINTR { return nil }
            throw GoveeError.socket(operation: "Receive UDP", code: code)
        }

        var ipBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        let result = inet_ntop(AF_INET, &address.sin_addr, &ipBuffer, socklen_t(INET_ADDRSTRLEN))
        guard result != nil else { throw GoveeError.socket(operation: "Read UDP sender IP", code: errno) }
        let ip = String(decoding: ipBuffer.prefix(while: { $0 != 0 }).map(UInt8.init(bitPattern:)), as: UTF8.self)
        return (Data(buffer.prefix(count)), IPv4Endpoint(ip: ip, port: UInt16(bigEndian: address.sin_port)))
    }
}
