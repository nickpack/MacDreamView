import Foundation
import GoveeKit
import os
import SyncEngine
import Testing
@testable import CaptureKit
@testable import MacDreamViewApp

/// Records what the app asks the lights and capture to do.
private final class Recorder: Sendable {
    private let storage = OSAllocatedUnfairLock(initialState: [String]())
    var events: [String] { storage.withLock { $0 } }
    func add(_ event: String) { storage.withLock { $0.append(event) } }
    func count(_ event: String) -> Int { events.filter { $0 == event }.count }
}

@MainActor
struct RecoveryTests {
    private struct Failure: Error {}
    private let ip = "192.0.2.44"
    private let display = CaptureDisplay(id: 5, persistentID: "display-a", name: "Studio Display",
                                         bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                                         isPrimary: false, isMirrored: false)

    @Test func restartsCaptureAfterATemporaryFailure() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder, onStart: {
                if recorder.count("start") < 3 { throw Failure() }
            })
            start(model)
            try await eventually { recorder.count("start") == 3 && model.syncing }
            #expect(model.syncIssue == nil)
            await model.beginTermination()?.value
        }
    }

    @Test func leavesABadConfigurationForTheUserToRetry() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder, onStart: { throw SyncError.invalidAddress })
            start(model)
            try await eventually { model.syncIssue != nil }
            try await Task.sleep(for: .milliseconds(100))
            #expect(recorder.count("start") == 1)
        }
    }

    @Test func rescansUntilASavedLightIsFound() async throws {
        try await withDefaults { defaults in
            defaults.set(Data(#"[{"id":"light","ip":"192.0.2.43","isManual":false,"model":"H6056"}]"#.utf8),
                         forKey: "selectedDevices")
            let recorder = Recorder()
            let light = try GoveeLAN.parseDiscovery(
                Data(#"{"msg":{"cmd":"scan","data":{"device":"light","sku":"H6056"}}}"#.utf8), senderIP: ip)
            let model = makeModel(defaults, recorder, discover: { addresses in
                recorder.add("scan \(addresses.joined())")
                return recorder.count("scan 192.0.2.43") < 3 ? [] : [light]
            })
            model.refreshDisplays()
            model.select(display)
            model.discover()
            try await eventually { recorder.count("start") == 1 }
            #expect(recorder.count("scan 192.0.2.43") == 3)
            #expect(model.selectedDevices.first?.ip == ip)
            await model.beginTermination()?.value
        }
    }

    @Test func turnsLightsOffWhileTheDisplaySleepsAndStartsAgainAfterEveryReasonEnds() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder)
            start(model)
            try await eventually { recorder.count("start") == 1 }
            model.suspend(.displaySleep)
            model.suspend(.screenLock)
            try await eventually { !model.syncing }
            #expect(recorder.events == ["status", "start", "stop", "off"])
            model.resume(.displaySleep)
            #expect(!model.syncing)
            model.resume(.screenLock)
            try await eventually { recorder.count("start") == 2 }
            // The state from before the first run is still the one to restore.
            await model.beginTermination()?.value
            #expect(recorder.events == ["status", "start", "stop", "off", "start", "stop", "restore"])
        }
    }

    @Test func pausingRestoresLightsAndKeepsTheSelection() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder)
            start(model)
            try await eventually { recorder.count("start") == 1 }
            model.setPaused(true)
            try await eventually { !model.syncing }
            #expect(recorder.events == ["status", "start", "stop", "restore"])
            #expect(model.selectedDevices.count == 1)
            #expect(MenuBarModel(defaults: defaults).isPaused)
            model.setPaused(false)
            try await eventually { recorder.count("start") == 2 }
            await model.beginTermination()?.value
        }
    }

    @Test func changingASettingRestartsWithoutRestoringLights() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder)
            start(model)
            try await eventually { recorder.count("start") == 1 }
            var settings = model.settings
            settings.brightnessPercent = 50
            model.setSettings(settings)
            try await eventually { recorder.count("start") == 2 }
            #expect(recorder.events == ["status", "start", "stop", "start"])
            #expect(MenuBarModel(defaults: defaults).settings == settings)
            model.setRestoresLights(false)
            await model.beginTermination()?.value
            #expect(recorder.count("restore") == 0)
        }
    }

    @Test func quittingDuringDiscoveryFinishes() async throws {
        try await withDefaults { defaults in
            let recorder = Recorder()
            let model = makeModel(defaults, recorder, discover: { _ in
                try await Task.sleep(for: .seconds(30))
                return []
            })
            model.discover()
            start(model)
            try await Task.sleep(for: .milliseconds(20))
            await model.beginTermination()?.value
            #expect(recorder.events.isEmpty)
        }
    }

    @Test func ignoresUnknownStoredSettings() throws {
        let stored = Data(#"{"brightnessPercent":7,"saturationPercent":150}"#.utf8)
        let settings = try JSONDecoder().decode(LightingSettings.self, from: stored)
        #expect(settings.brightnessPercent == 100)
        #expect(settings.saturationPercent == 150)
        #expect(settings.ignoresBlackBars)
    }

    private func start(_ model: MenuBarModel) {
        model.refreshDisplays()
        model.select(display)
        model.add(DeviceChoice(ip: ip, model: .h6056))
    }

    private func makeModel(
        _ defaults: UserDefaults, _ recorder: Recorder,
        discover: @escaping @Sendable ([String]) async throws -> [GoveeDevice] = { _ in [] },
        onStart: @escaping @Sendable () throws -> Void = {}
    ) -> MenuBarModel {
        let status = try? GoveeLAN.parseStatus(Data("""
            {"msg":{"cmd":"devStatus","data":{"onOff":1,"brightness":60,"color":{"r":9,"g":0,"b":0},"colorTemInKelvin":0}}}
            """.utf8))
        return MenuBarModel(defaults: defaults, services: .init(
            connectedDisplays: { [display] in [display] }, isRecordingGranted: { true }, requestRecording: { true },
            discover: discover,
            sync: { _, _ in
                recorder.add("start")
                try onStart()
                defer { recorder.add("stop") }
                try await Task.sleep(for: .seconds(30))
            },
            statuses: { ips in
                recorder.add("status")
                return Dictionary(uniqueKeysWithValues: ips.compactMap { ip in status.map { (ip, $0) } })
            },
            restore: { _, _ in recorder.add("restore") },
            powerOff: { _ in recorder.add("off") }
        ), timing: .init(captureRetries: [.milliseconds(10)], rescans: [.milliseconds(10)]))
    }

    private func withDefaults(_ body: @MainActor (UserDefaults) async throws -> Void) async throws {
        let key = "org.macdreamview.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        try await body(defaults)
    }

    private func eventually(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !predicate() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(predicate())
    }
}
