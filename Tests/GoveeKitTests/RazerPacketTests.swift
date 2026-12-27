import Foundation
import Testing
@testable import GoveeKit

struct RazerPacketTests {
    @Test(arguments: [true, false])
    func modeFixtures(_ enable: Bool) throws {
        // On/off wire bytes published by LedFx and LeoSko/GoveeDreamView.
        let fixture = Data([0xBB, 0, 1, 0xB1, enable ? 1 : 0, enable ? 0x0A : 0x0B])
        let base64 = enable ? "uwABsQEK" : "uwABsQAL"
        let packet = RazerPacket.streaming(enable)
        #expect(try packet.encode() == fixture)
        #expect(fixture.base64EncodedString() == base64)
        #expect(try RazerPacket.decode(fixture) == packet)
        let envelope = Data("""
            {"msg":{"cmd":"razer","data":{"pt":"\(base64)"}}}
            """.utf8)
        #expect(GoveeLAN.razer(fixture) == envelope)
        #expect(try GoveeLAN.razerPayload(from: envelope) == fixture)
    }

    @Test func sixColourFixture() throws {
        // Derived from the computed-length format and discrete flag in the SignalRGB source.
        let fixture = Data([
            0xBB, 0, 0x14, 0xB0, 0, 6,
            255, 0, 0, 255, 255, 0, 0, 255, 0, 0, 255, 255, 0, 0, 255, 255, 0, 255,
            0xE6
        ])
        let colours = [RGB(255, 0, 0), RGB(255, 255, 0), RGB(0, 255, 0),
                       RGB(0, 255, 255), RGB(0, 0, 255), RGB(255, 0, 255)]
        let packet = RazerPacket.colours(colours, mode: .discrete)
        #expect(try packet.encode() == fixture)
        #expect(try RazerPacket.decode(fixture) == packet)
        #expect(fixture.base64EncodedString() == "uwAUsAAG/wAA//8AAP8AAP//AAD//wD/5g==")
        #expect(RazerPacket.checksum(fixture.dropLast()) == 0xE6)
        #expect(RazerPacket.checksum(fixture) == 0)
    }

    @Test func legacyFixtures() throws {
        let discrete = RazerPacket.colours([RGB(1, 2, 3)], mode: .discrete)
        let legacyFA = Data([0xBB, 0, 0xFA, 0xB0, 0, 1, 1, 2, 3, 0xF0])
        #expect(try discrete.encode(format: .legacyFA) == legacyFA)
        #expect(try RazerPacket.decode(legacyFA, format: .legacyFA) == discrete)
        #expect(throws: RazerPacket.PacketError.framing) { try RazerPacket.decode(legacyFA) }

        let stretch = RazerPacket.colours([RGB(1, 2, 3)], mode: .stretch)
        let legacy0E = Data([0xBB, 0, 0x0E, 0xB0, 1, 1, 1, 2, 3, 0x05])
        #expect(try stretch.encode(format: .legacy0E) == legacy0E)
        #expect(try RazerPacket.decode(legacy0E, format: .legacy0E) == stretch)
        #expect(throws: RazerPacket.PacketError.colourMode) { try discrete.encode(format: .legacy0E) }
    }

    @Test(arguments: [1, 84, 85, 255])
    func computedLengthBoundaries(_ count: Int) throws {
        let packet = RazerPacket.colours(Array(repeating: .black, count: count), mode: .discrete)
        let encoded = try packet.encode()
        #expect(Int(encoded[1]) * 256 + Int(encoded[2]) == 2 + 3 * count)
        #expect(encoded.count == 7 + 3 * count)
        #expect(try RazerPacket.decode(encoded) == packet)
    }

    @Test func rejectsInvalidPackets() throws {
        let packet = RazerPacket.colours([RGB(10, 20, 30)], mode: .discrete)
        let encoded = try packet.encode()
        var checksumMismatch = encoded
        checksumMismatch[6] ^= 1
        #expect(throws: RazerPacket.PacketError.checksum) { try RazerPacket.decode(checksumMismatch) }

        for (offset, invalidByte): (Int, UInt8) in [(0, 0), (2, 0), (3, 0), (4, 2), (5, 2)] {
            var invalid = Data(encoded.dropLast())
            invalid[offset] = invalidByte
            invalid.append(RazerPacket.checksum(invalid))
            #expect(throws: RazerPacket.PacketError.framing) { try RazerPacket.decode(invalid) }
        }
        #expect(throws: RazerPacket.PacketError.framing) { try RazerPacket.decode(Data([0xBB, 0])) }
        #expect(throws: RazerPacket.PacketError.segmentCount) { try RazerPacket.colours([], mode: .discrete).encode() }
        #expect(throws: RazerPacket.PacketError.segmentCount) {
            try RazerPacket.colours(Array(repeating: .black, count: 256), mode: .discrete).encode()
        }
        let invalidEnvelope = Data(#"{"msg":{"cmd":"razer","data":{"pt":"! invalid"}}}"#.utf8)
        #expect(throws: RazerPacket.PacketError.envelope) { try GoveeLAN.razerPayload(from: invalidEnvelope) }
    }
}
