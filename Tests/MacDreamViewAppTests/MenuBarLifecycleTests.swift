import Foundation
import GoveeKit
import os
import SyncEngine
import Testing
@testable import CaptureKit
@testable import MacDreamViewApp

@MainActor
struct MenuBarLifecycleTests {
    private let display = CaptureDisplay(id: 5, persistentID: "display-a", name: "Studio Display",
                                         bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                         isPrimary: false, isMirrored: false)

    @Test func persistsUniqueMonitorAndUsesSessionIDForAmbiguousMonitors() throws {
        let other = CaptureDisplay(id: 6, persistentID: "display-a", name: display.name, bounds: display.bounds,
                                   isPrimary: true, isMirrored: false)
        let unique = MonitorChoice(display, among: [display])
        let decoded = try JSONDecoder().decode(MonitorChoice.self, from: JSONEncoder().encode(unique))
        #expect(decoded.resolve(in: [other])?.id == 6)
        #expect(decoded.resolve(in: [display, other]) == nil)
        #expect(unique.resolve(in: [display, other])?.id == 5)
        let ambiguous = MonitorChoice(display, among: [display, other])
        #expect(ambiguous.persistentID == nil)
        #expect(ambiguous.resolve(in: [display, other])?.id == 5)
        #expect(ambiguous.resolve(in: [other]) == nil)
    }

    @Test func startsOnlyAfterPermissionAndJoinsBeforeChangingSelection() async throws {
        let (key, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let recorder = SyncRecorder()
        var recordingGranted = false
        var requests = 0
        let model = MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { [display] in [display] }, isRecordingGranted: { recordingGranted },
            requestRecording: {
                requests += 1
                if requests > 1 { recordingGranted = true }
                return recordingGranted
            }, discover: { _ in [] }, sync: recorder.run
        ))
        model.refreshDisplays()
        model.select(display)
        model.add(DeviceChoice(ip: "192.0.2.44", model: .h6056))
        #expect(model.selectedDisplay?.id == 5)
        #expect(model.permissionNeeded)
        #expect(!model.syncing)
        #expect(requests == 1)
        model.requestPermission()
        try await eventually { recorder.events.contains(.start(["192.0.2.44"])) }
        #expect(!model.permissionNeeded)
        #expect(model.syncing)

        let second = DeviceChoice(ip: "192.0.2.45", model: .h6047)
        model.add(second)
        try await eventually { recorder.events.contains(.start(["192.0.2.44", "192.0.2.45"])) }
        #expect(recorder.events == [.start(["192.0.2.44"]), .release,
                                    .start(["192.0.2.44", "192.0.2.45"])])
        #expect(model.deviceOptions.map(\.ip) == ["192.0.2.45", "192.0.2.44"])
        let cleanup = try #require(model.beginTermination())
        await cleanup.value
        #expect(recorder.events.last == .release)
        #expect(!model.syncing)
    }

    @Test func discoveryClearsPreviousErrorAndRefreshesSavedDeviceAddress() async throws {
        let (key, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        defaults.set(Data(#"[{"id":"device","ip":"192.0.2.43","isManual":false,"model":"H6056"}]"#.utf8),
                     forKey: "selectedDevices")
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let model = MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { [] }, isRecordingGranted: { false }, requestRecording: { false },
            discover: { _ in
                let count = attempts.withLock { $0 += 1; return $0 }
                guard count > 1 else { throw GoveeError.noReply("192.0.2.43") }
                return try [Self.discoveryPacket(id: "device", sku: "H6056", ip: "192.0.2.44"),
                            Self.discoveryPacket(id: "unsupported", sku: "H0000", ip: "192.0.2.45")]
            }, sync: { _, _ in Issue.record("Sync started without a monitor") }
        ))
        let saved = try #require(model.selectedDevices.first)
        #expect(!model.hasAddress(saved))
        model.discover()
        model.discover()
        try await eventually { !model.discovering }
        #expect(model.discoveryIssue?.contains("192.0.2.43") == true)
        #expect(attempts.withLock { $0 } == 1)

        model.discover()
        try await eventually { !model.discovering }
        #expect(model.discoveryIssue == nil)
        #expect(model.devices.map(\.id) == ["device"])
        let updated = try #require(model.selectedDevices.first)
        #expect(updated.ip == "192.0.2.44")
        #expect(model.hasAddress(updated))
        #expect(MenuBarModel(defaults: defaults).selectedDevices == [updated])
    }

    @Test func surfacesDeviceAndGroupFailureAndCanRetry() async throws {
        let (key, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let model = MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { [display] in [display] }, isRecordingGranted: { true },
            requestRecording: { true }, discover: { _ in [] }, sync: { configurations, failure in
                let count = attempts.withLock { $0 += 1; return $0 }
                if count == 1 {
                    failure(configurations[0].deviceIP, "Device unreachable")
                    throw SyncError.invalidAddress
                }
                try await Task.sleep(for: .seconds(30))
            }
        ))
        model.refreshDisplays()
        model.select(display)
        model.add(DeviceChoice(ip: "192.0.2.44", model: .h6056))
        try await eventually { model.syncIssue != nil && model.deviceIssues["192.0.2.44"] != nil }
        #expect(!model.syncing)
        model.retry()
        try await eventually { attempts.withLock { $0 } == 2 }
        #expect(model.syncIssue == nil)
        #expect(model.deviceIssues.isEmpty)
        #expect(model.syncing)
        let cleanup = try #require(model.beginTermination())
        await cleanup.value
    }

    @Test func releasesADeviceWhenItsSavedAddressIsReassignedAndResumesAtItsNewAddress() async throws {
        let (key, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let recorder = SyncRecorder()
        let firstIP = "192.0.2.44"
        let nextIP = "192.0.2.45"
        let scans = OSAllocatedUnfairLock(initialState: 0)
        let model = MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { [display] in [display] }, isRecordingGranted: { true },
            requestRecording: { true }, discover: { _ in
                let scan = scans.withLock {
                    $0 += 1
                    return $0
                }
                if scan == 1 {
                    return try [Self.discoveryPacket(id: "original", sku: "H6056", ip: firstIP)]
                }
                let replacement = try Self.discoveryPacket(id: "replacement", sku: "H6047", ip: firstIP)
                if scan == 2 { return [replacement] }
                return try [replacement, Self.discoveryPacket(id: "original", sku: "H6056", ip: nextIP)]
            }, sync: recorder.run
        ))
        defer { _ = model.beginTermination() }
        model.refreshDisplays()
        model.select(display)
        model.discover()
        try await eventually { !model.discovering }
        let original = try #require(model.devices.first)
        model.add(original)
        try await eventually { recorder.events.contains(.start([firstIP])) }

        model.discover()
        try await eventually { !model.discovering && !model.syncing }
        #expect(!model.hasAddress(original))
        #expect(model.selectedDevices == [original])
        #expect(Set(model.deviceOptions.map(\.id)) == ["original", "replacement"])
        #expect(recorder.events == [.start([firstIP]), .release])

        model.discover()
        try await eventually { recorder.events.contains(.start([nextIP])) }
        #expect(model.selectedDevices.first?.id == "original")
        #expect(model.selectedDevices.first?.ip == nextIP)
        let cleanup = try #require(model.beginTermination())
        await cleanup.value
    }

    @Test func restartsCaptureWhenTheSelectedMonitorReturnsWithItsUuid() async throws {
        let (key, defaults) = try isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: key) }
        let recorder = OSAllocatedUnfairLock(initialState: [UInt32]())
        let connected = ConnectedDisplays([display])
        let model = MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { connected.displays }, isRecordingGranted: { true },
            requestRecording: { true }, discover: { _ in [] }, sync: { configurations, _ in
                recorder.withLock { $0.append(contentsOf: configurations.map(\.displayID)) }
                try await Task.sleep(for: .seconds(30))
            }
        ))
        defer { _ = model.beginTermination() }
        model.refreshDisplays()
        model.select(display)
        model.add(DeviceChoice(ip: "192.0.2.44", model: .h6056))
        try await eventually { recorder.withLock { $0 } == [5] }

        connected.displays = []
        model.refreshDisplays()
        try await eventually { !model.syncing }
        #expect(model.selectedDisplay == nil)
        #expect(model.monitor?.persistentID == display.persistentID)

        connected.displays = [CaptureDisplay(id: 9, persistentID: display.persistentID, name: display.name,
                                   bounds: display.bounds, isPrimary: true, isMirrored: false)]
        model.refreshDisplays()
        try await eventually { recorder.withLock { $0 } == [5, 9] }
        #expect(model.selectedDisplay?.id == 9)
        let cleanup = try #require(model.beginTermination())
        await cleanup.value
    }

    private func isolatedDefaults() throws -> (String, UserDefaults) {
        let key = "org.macdreamview.tests.\(UUID().uuidString)"
        return (key, try #require(UserDefaults(suiteName: key)))
    }

    private func eventually(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(predicate())
    }

    private nonisolated static func discoveryPacket(id: String, sku: String, ip: String) throws -> GoveeDevice {
        let json = Data("""
            {"msg":{"cmd":"scan","data":{"device":"\(id)","sku":"\(sku)"}}}
            """.utf8)
        return try GoveeLAN.parseDiscovery(json, senderIP: ip)
    }
}

/// Lets a test connect and disconnect displays while the model is running.
@MainActor
private final class ConnectedDisplays {
    var displays: [CaptureDisplay]
    init(_ displays: [CaptureDisplay]) { self.displays = displays }
}

private final class SyncRecorder: Sendable {
    enum Event: Equatable {
        case start([String])
        case release
    }

    private let storage = OSAllocatedUnfairLock(initialState: [Event]())
    var events: [Event] { storage.withLock { $0 } }

    func run(_ configurations: [SyncConfiguration], failure: @Sendable (String, String?) -> Void) async throws {
        storage.withLock { $0.append(.start(configurations.map(\.deviceIP))) }
        defer { storage.withLock { $0.append(.release) } }
        try await Task.sleep(for: .seconds(30))
    }
}
