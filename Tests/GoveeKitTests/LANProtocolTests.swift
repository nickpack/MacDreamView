import Foundation
import Testing
@testable import GoveeKit

struct LANProtocolTests {
    @Test func discoveryMetadata() throws {
        // Field names and versions adapted from the public H6076 sample in govee2mqtt #24.
        let packet = Data("""
            {"msg":{"cmd":"scan","data":{"ip":"192.0.2.8","device":"example","sku":"H6076",
              "bleVersionHard":"3.01.01","bleVersionSoft":"1.04.06","wifiVersionHard":"1.00.10","wifiVersionSoft":"1.02.11"}}}
            """.utf8)
        let device = try GoveeLAN.parseDiscovery(packet, senderIP: "192.0.2.9")
        #expect(device.ip == "192.0.2.8")
        #expect(device.id == "example")
        #expect(device.sku == "H6076")
        #expect(device.bleHardware == "3.01.01")
        #expect(device.bleFirmware == "1.04.06")
        #expect(device.wifiHardware == "1.00.10")
        #expect(device.wifiFirmware == "1.02.11")
        #expect(device.candidateProfile == nil)
    }

    @Test(arguments: ["", #""ip":"0.0.0.0","#, #""ip":"invalid","#])
    func discoveryFallsBackToSender(_ ipField: String) throws {
        let packet = Data("""
            {"msg":{"cmd":"scan","data":{\(ipField)"device":"example","sku":"H6056"}}}
            """.utf8)
        let device = try GoveeLAN.parseDiscovery(packet, senderIP: "192.0.2.9")
        #expect(device.ip == "192.0.2.9")
        #expect(device.candidateProfile == .h6056)
        #expect(device.wifiFirmware == nil)
    }

    @Test func malformedDiscovery() {
        let wrongCommand = Data(#"{"msg":{"cmd":"turn","data":{"device":"d","sku":"H6056"}}}"#.utf8)
        let invalidID = Data(#"{"msg":{"cmd":"scan","data":{"device":"","sku":"H6056"}}}"#.utf8)
        let missingSKU = Data(#"{"msg":{"cmd":"scan","data":{"device":"d"}}}"#.utf8)
        for packet in [wrongCommand, invalidID, missingSKU, Data([0xFF])] {
            #expect(throws: (any Error).self) { try GoveeLAN.parseDiscovery(packet, senderIP: "192.0.2.9") }
        }
    }

    @Test(arguments: ["1", "0", "true", "false", "null"])
    func parsesStatus(_ value: String) throws {
        let packet = Data("""
            {"msg":{"cmd":"devStatus","data":{"onOff":\(value),"brightness":60,
              "color":{"r":255,"g":1,"b":2},"colorTemInKelvin":0}}}
            """.utf8)
        let status = try GoveeLAN.parseStatus(packet)
        #expect(status.isOn == (value == "1" || value == "true"))
        #expect(status.brightness == 60)
        #expect(status.colour == RGB(255, 1, 2))
        #expect(status.colourTemperatureKelvin == 0)
    }

    @Test func requestFixtures() {
        #expect(String(decoding: GoveeLAN.scanRequest, as: UTF8.self) ==
                #"{"msg":{"cmd":"scan","data":{"account_topic":"reserve"}}}"#)
        #expect(String(decoding: GoveeLAN.statusRequest, as: UTF8.self) ==
                #"{"msg":{"cmd":"devStatus","data":{}}}"#)
        #expect(String(decoding: GoveeLAN.power(false), as: UTF8.self) ==
                #"{"msg":{"cmd":"turn","data":{"value":0}}}"#)
        #expect(String(decoding: GoveeLAN.colour(RGB(255, 0, 0)), as: UTF8.self) ==
                #"{"msg":{"cmd":"colorwc","data":{"color":{"r":255,"g":0,"b":0},"colorTemInKelvin":0}}}"#)
    }
}
